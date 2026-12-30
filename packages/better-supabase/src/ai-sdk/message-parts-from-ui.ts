import type { DynamicToolUIPart, ToolUIPart, UIMessage } from "ai";

import type {
  AiMessagePart,
  AiToolApprovalPart,
  AiToolCallPart,
  AiToolResultPart,
} from "../blocks/ai-chat/message.ts";

import { isRecord } from "../core/block-helpers.ts";

/** The output a denied tool call gets in the canonical history. */
export const DENIED_TOOL_OUTPUT = "The tool call was denied.";

export type UIPart = UIMessage["parts"][number];

type ToolPart = ToolUIPart | DynamicToolUIPart;

type Metadata = Readonly<Record<string, unknown>>;

export const meta = (
  value: unknown,
): { readonly providerMetadata?: Metadata } =>
  isRecord(value) ? { providerMetadata: value } : {};

const isToolPart = (part: UIPart): part is ToolPart =>
  part.type === "dynamic-tool" || part.type.startsWith("tool-");

/** The approval fields the AI SDK 7 adds next to `id`, `approved` and `reason`. */
export function approvalExtras(approval: {
  readonly signature?: string;
  readonly isAutomatic?: boolean;
  readonly requestReason?: string;
  readonly descriptor?: unknown;
  readonly inputSchemaInput?: unknown;
}): Partial<AiToolApprovalPart> {
  return {
    ...(approval.signature === undefined
      ? {}
      : { signature: approval.signature }),
    ...(approval.isAutomatic === undefined
      ? {}
      : { isAutomatic: approval.isAutomatic }),
    ...(approval.requestReason === undefined
      ? {}
      : { requestReason: approval.requestReason }),
    ...(approval.descriptor === undefined
      ? {}
      : { descriptor: approval.descriptor }),
    ...(approval.inputSchemaInput === undefined
      ? {}
      : { inputSchemaInput: approval.inputSchemaInput }),
  };
}

function dynamicOf(part: ToolPart): { readonly dynamic?: boolean } {
  if (part.type !== "dynamic-tool") {
    return {};
  }

  return { dynamic: part.dynamic ?? true };
}

function toolParts(part: ToolPart): AiMessagePart[] {
  const toolName =
    part.type === "dynamic-tool" ? part.toolName : part.type.slice(5);

  const streaming = part.state === "input-streaming";

  const call: AiToolCallPart = {
    type: "tool-call",
    toolCallId: part.toolCallId,
    toolName,
    input: part.input ?? (streaming ? null : {}),
    ...(part.providerExecuted === undefined
      ? {}
      : { providerExecuted: part.providerExecuted }),
    ...dynamicOf(part),
    ...(part.title === undefined ? {} : { title: part.title }),
    ...(isRecord(part.toolMetadata) ? { toolMetadata: part.toolMetadata } : {}),
    ...(streaming ? { state: "streaming" as const } : {}),
    ...(part.state === "input-streaming" && part.rawInput !== undefined
      ? { rawInput: part.rawInput }
      : {}),
    ...(part.state === "input-streaming" && part.inputEncoding !== undefined
      ? { inputEncoding: part.inputEncoding }
      : {}),
    ...meta(part.callProviderMetadata),
  };

  const parts: AiMessagePart[] = [call];
  const { approval } = part;

  if (approval !== undefined) {
    let state: AiToolApprovalPart["state"] = "requested";

    if (approval.approved === true) {
      state = "approved";
    } else if (approval.approved === false) {
      state = "denied";
    }

    parts.push({
      type: "tool-approval",
      toolCallId: part.toolCallId,
      approvalId: approval.id,
      state,
      ...(approval.reason === undefined ? {} : { reason: approval.reason }),
      ...approvalExtras(approval),
    });
  }

  const result = (
    output: unknown,
    isError: boolean,
    metadata?: unknown,
    preliminary?: boolean,
  ): AiToolResultPart => ({
    type: "tool-result",
    toolCallId: part.toolCallId,
    toolName,
    output,
    ...(isError ? { isError } : {}),
    ...(preliminary === undefined ? {} : { preliminary }),
    ...meta(metadata),
  });

  switch (part.state) {
    case "output-available": {
      parts.push(
        result(
          part.output,
          false,
          part.resultProviderMetadata,
          part.preliminary,
        ),
      );
      break;
    }

    case "output-error": {
      parts.push(result(part.errorText, true, part.resultProviderMetadata));
      break;
    }

    case "output-denied": {
      parts.push(result(part.approval.reason ?? DENIED_TOOL_OUTPUT, true));
      break;
    }

    case "input-streaming":
    case "input-available":
    case "approval-requested":
    case "approval-responded": {
      break;
    }

    default: {
      const unreachable: never = part;

      return unreachable;
    }
  }

  return parts;
}

export function fromPart(part: UIPart): AiMessagePart[] {
  if (isToolPart(part)) {
    return toolParts(part);
  }

  switch (part.type) {
    case "text":
    case "reasoning": {
      return [
        {
          type: part.type,
          text: part.text,
          ...(part.state === undefined ? {} : { state: part.state }),
          ...meta(part.providerMetadata),
        },
      ];
    }

    case "file": {
      return [
        {
          type: "file",
          mediaType: part.mediaType,
          url: part.url,
          ...(part.filename === undefined ? {} : { filename: part.filename }),
          ...meta(part.providerMetadata),
        },
      ];
    }

    case "source-url": {
      return [
        {
          type: "source",
          sourceType: "url",
          id: part.sourceId,
          url: part.url,
          ...(part.title === undefined ? {} : { title: part.title }),
          ...meta(part.providerMetadata),
        },
      ];
    }

    case "source-document": {
      return [
        {
          type: "source",
          sourceType: "document",
          id: part.sourceId,
          title: part.title,
          mediaType: part.mediaType,
          ...meta(part.providerMetadata),
        },
      ];
    }

    case "step-start": {
      return [{ type: "step", boundary: "start" }];
    }

    case "custom": {
      return [
        {
          type: "data",
          name: "ui.custom",
          data: { kind: part.kind },
          ...meta(part.providerMetadata),
        },
      ];
    }

    case "reasoning-file": {
      return [
        {
          type: "data",
          name: "ui.reasoning-file",
          data: { mediaType: part.mediaType, url: part.url },
          ...meta(part.providerMetadata),
        },
      ];
    }

    case "steering-message": {
      return [
        {
          type: "data",
          name: "ui.steering-message",
          id: part.id,
          data: { parts: part.parts.flatMap(fromPart) },
        },
      ];
    }

    default: {
      if (part.type.startsWith("data-") && "data" in part) {
        return [
          {
            type: "data",
            name: part.type.slice(5),
            ...("id" in part && typeof part.id === "string"
              ? { id: part.id }
              : {}),
            data: part.data,
          },
        ];
      }

      return [];
    }
  }
}
