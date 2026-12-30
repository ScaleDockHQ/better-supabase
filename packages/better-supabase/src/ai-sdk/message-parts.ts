import type { DynamicToolUIPart, ProviderMetadata } from "ai";

import type {
  AiMessagePart,
  AiToolApprovalPart,
  AiToolCallPart,
  AiToolResultPart,
} from "../blocks/ai-chat/message.ts";
import type { UIPart } from "./message-parts-from-ui.ts";

import { isRecord } from "../core/block-helpers.ts";
import { approvalExtras } from "./message-parts-from-ui.ts";

export type { UIPart } from "./message-parts-from-ui.ts";

export { DENIED_TOOL_OUTPUT, fromPart, meta } from "./message-parts-from-ui.ts";

type ToolMetadata = NonNullable<DynamicToolUIPart["toolMetadata"]>;

export interface ToolState {
  call: AiToolCallPart;
  approval?: AiToolApprovalPart;
  result?: AiToolResultPart;
}

/** Provider metadata is an object of objects per provider; JSON values inside. */
function isProviderMetadata(value: unknown): value is ProviderMetadata {
  return isRecord(value) && Object.values(value).every(isRecord);
}

/** The approval object of a UI part, with every field the SDK knows. */
function uiApproval(approval: AiToolApprovalPart): {
  id: string;
  isAutomatic?: boolean;
  signature?: string;
  requestReason?: string;
  descriptor?: unknown;
  inputSchemaInput?: unknown;
} {
  return { id: approval.approvalId, ...approvalExtras(approval) };
}

const reasonOf = (approval: AiToolApprovalPart): { reason?: string } =>
  approval.reason === undefined ? {} : { reason: approval.reason };

function toolMetadataOf(call: AiToolCallPart): { toolMetadata?: ToolMetadata } {
  // SAFETY: a stored toolMetadata came from a JSON object of the SDK.
  return call.toolMetadata === undefined
    ? {}
    : { toolMetadata: call.toolMetadata as ToolMetadata };
}

function toToolPart({ call, approval, result }: ToolState): UIPart {
  const header = {
    toolCallId: call.toolCallId,
    ...(call.providerExecuted === undefined
      ? {}
      : { providerExecuted: call.providerExecuted }),
    ...(call.title === undefined ? {} : { title: call.title }),
    ...toolMetadataOf(call),
    ...(isProviderMetadata(call.providerMetadata)
      ? { callProviderMetadata: call.providerMetadata }
      : {}),
  };

  const base =
    call.dynamic === undefined
      ? { ...header, type: `tool-${call.toolName}` as const, input: call.input }
      : {
          ...header,
          type: "dynamic-tool" as const,
          toolName: call.toolName,
          input: call.input,
          ...(call.dynamic ? {} : { dynamic: false as const }),
        };

  if (call.state === "streaming" && result === undefined) {
    return {
      ...base,
      state: "input-streaming",
      ...(call.input === null ? { input: undefined } : {}),
      // oxlint-disable-next-line typescript/no-deprecated -- false positive: rawInput is deprecated only on the output-error part; this is the input-streaming part, where it resumes a stream (1 finding, tsgolint 7.1.2000)
      ...(call.rawInput === undefined ? {} : { rawInput: call.rawInput }),
      ...(call.inputEncoding === undefined
        ? {}
        : { inputEncoding: call.inputEncoding }),
    };
  }

  if (approval?.state === "denied") {
    return result === undefined
      ? {
          ...base,
          state: "approval-responded",
          approval: {
            ...uiApproval(approval),
            ...reasonOf(approval),
            approved: false,
          },
        }
      : {
          ...base,
          state: "output-denied",
          approval: {
            ...uiApproval(approval),
            ...reasonOf(approval),
            approved: false,
          },
        };
  }

  const approved =
    approval?.state === "approved"
      ? {
          approval: {
            ...uiApproval(approval),
            ...reasonOf(approval),
            approved: true as const,
          },
        }
      : {};

  if (result !== undefined) {
    const resultMeta = isProviderMetadata(result.providerMetadata)
      ? { resultProviderMetadata: result.providerMetadata }
      : {};

    if (result.isError === true) {
      return {
        ...base,
        ...approved,
        ...resultMeta,
        state: "output-error",
        errorText:
          typeof result.output === "string"
            ? result.output
            : JSON.stringify(result.output),
      };
    }

    return {
      ...base,
      ...approved,
      ...resultMeta,
      ...(result.preliminary === undefined
        ? {}
        : { preliminary: result.preliminary }),
      state: "output-available",
      output: result.output,
    };
  }

  if (approval?.state === "requested") {
    return {
      ...base,
      state: "approval-requested",
      approval: uiApproval(approval),
    };
  }

  if (approval?.state === "approved") {
    return {
      ...base,
      state: "approval-responded",
      approval: {
        ...uiApproval(approval),
        ...reasonOf(approval),
        approved: true,
      },
    };
  }

  return { ...base, state: "input-available" };
}

function toPart(part: AiMessagePart): UIPart | undefined {
  const providerMetadata = isProviderMetadata(part.providerMetadata)
    ? { providerMetadata: part.providerMetadata }
    : {};

  switch (part.type) {
    case "text":
    case "reasoning": {
      return {
        type: part.type,
        text: part.text,
        ...(part.state === undefined ? {} : { state: part.state }),
        ...providerMetadata,
      };
    }

    case "file": {
      return {
        type: "file",
        mediaType: part.mediaType,
        url: part.url,
        ...(part.filename === undefined ? {} : { filename: part.filename }),
        ...providerMetadata,
      };
    }

    case "source": {
      return part.sourceType === "url"
        ? {
            type: "source-url",
            sourceId: part.id,
            url: part.url ?? "",
            ...(part.title === undefined ? {} : { title: part.title }),
            ...providerMetadata,
          }
        : {
            type: "source-document",
            sourceId: part.id,
            mediaType: part.mediaType ?? "application/octet-stream",
            title: part.title ?? "",
            ...providerMetadata,
          };
    }

    case "step": {
      return part.boundary === "start" ? { type: "step-start" } : undefined;
    }

    case "data": {
      if (part.name === "ui.custom" && isRecord(part.data)) {
        const kind = part.data["kind"];

        return typeof kind === "string" && kind.includes(".")
          ? {
              type: "custom",
              // SAFETY: the check above found the provider.type dot.
              kind: kind as `${string}.${string}`,
              ...providerMetadata,
            }
          : undefined;
      }

      if (part.name === "ui.reasoning-file" && isRecord(part.data)) {
        const { mediaType, url } = part.data;

        return typeof mediaType === "string" && typeof url === "string"
          ? { type: "reasoning-file", mediaType, url, ...providerMetadata }
          : undefined;
      }

      return {
        type: `data-${part.name}`,
        ...(part.id === undefined ? {} : { id: part.id }),
        data: part.data,
      };
    }

    case "tool-call":
    case "tool-result":
    case "tool-approval": {
      return undefined;
    }

    default: {
      const unreachable: never = part;

      return unreachable;
    }
  }
}

export function renderParts(
  parts: readonly AiMessagePart[],
  tools: Map<string, ToolState>,
  into: UIPart[],
  slots: Map<string, number>,
): void {
  for (const part of parts) {
    if (
      part.type === "tool-call" ||
      part.type === "tool-result" ||
      part.type === "tool-approval"
    ) {
      let state = tools.get(part.toolCallId);

      if (part.type === "tool-call") {
        state = { ...state, call: part };
        tools.set(part.toolCallId, state);

        if (!slots.has(part.toolCallId)) {
          slots.set(part.toolCallId, into.length);
          into.push(toToolPart(state));
        }
      } else if (state !== undefined) {
        if (part.type === "tool-result") {
          state.result = part;
        } else {
          state.approval = part;
        }
      }

      const slot = slots.get(part.toolCallId);

      if (state !== undefined && slot !== undefined) {
        into[slot] = toToolPart(state);
      }

      continue;
    }

    const converted = toPart(part);

    if (converted !== undefined) {
      into.push(converted);
    }
  }
}
