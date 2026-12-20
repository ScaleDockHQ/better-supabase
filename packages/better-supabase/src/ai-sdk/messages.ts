import type {
  DynamicToolUIPart,
  ProviderMetadata,
  ToolUIPart,
  UIMessage,
} from "ai";

import { safeValidateUIMessages } from "ai";

import type {
  AiMessage,
  AiMessagePart,
  AiToolApprovalPart,
  AiToolCallPart,
  AiToolResultPart,
} from "../blocks/ai-chat/message.ts";

import { isRecord } from "../core/block-helpers.ts";
import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";

/** The `format` the chat tree stores next to an AI SDK message it keeps as is. */
export const AI_SDK_UI_FORMAT = "ai-sdk-ui";

/**
 * The `format` of a row whose own parts are the SDK's, with
 * `blocks.ai-chat.options.messages.parts: "native"`.
 */
const NATIVE_FORMATS: ReadonlySet<unknown> = new Set([
  AI_SDK_UI_FORMAT,
  "native",
]);

/** The output a denied tool call gets in the canonical history. */
export const DENIED_TOOL_OUTPUT = "The tool call was denied.";

type UIPart = UIMessage["parts"][number];

type ToolPart = ToolUIPart | DynamicToolUIPart;

type ToolMetadata = NonNullable<DynamicToolUIPart["toolMetadata"]>;

type Metadata = Readonly<Record<string, unknown>>;

/** A message as the chat tree returns it with `native: true`. */
interface StoredLike extends AiMessage {
  readonly format?: string;
  readonly native?: unknown;
}

export const meta = (
  value: unknown,
): { readonly providerMetadata?: Metadata } =>
  isRecord(value) ? { providerMetadata: value } : {};

/** Provider metadata is an object of objects per provider; JSON values inside. */
function isProviderMetadata(value: unknown): value is ProviderMetadata {
  return isRecord(value) && Object.values(value).every(isRecord);
}

const isToolPart = (part: UIPart): part is ToolPart =>
  part.type === "dynamic-tool" || part.type.startsWith("tool-");

/** Whether `value` has the shape of an AI SDK `UIMessage`. */
export function isUIMessage(value: unknown): value is UIMessage {
  return (
    isRecord(value) &&
    typeof value["id"] === "string" &&
    (value["role"] === "system" ||
      value["role"] === "user" ||
      value["role"] === "assistant") &&
    Array.isArray(value["parts"])
  );
}

/** The approval fields the AI SDK 7 adds next to `id`, `approved` and `reason`. */
function approvalExtras(approval: {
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

function fromPart(part: UIPart): AiMessagePart[] {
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

/**
 * The canonical form of an AI SDK `UIMessage`. Tool parts become a `tool-call`,
 * then a `tool-approval` and a `tool-result` as far as the call got; parts with
 * no canonical counterpart become `data` parts named `ui.<type>`.
 */
export function fromUIMessage<UI_MESSAGE extends UIMessage = UIMessage>(
  message: UI_MESSAGE,
): AiMessage {
  return {
    id: message.id,
    role: message.role,
    parts: message.parts.flatMap(fromPart),
    ...(isRecord(message.metadata) ? { metadata: message.metadata } : {}),
  };
}

interface ToolState {
  call: AiToolCallPart;
  approval?: AiToolApprovalPart;
  result?: AiToolResultPart;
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

function render(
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

function nativeOf(message: AiMessage): UIMessage | undefined {
  const stored: StoredLike = message;

  return NATIVE_FORMATS.has(stored.format) && isUIMessage(stored.native)
    ? stored.native
    : undefined;
}

/**
 * The AI SDK form of a canonical message: the stored native message when the
 * tree kept one (`format: "ai-sdk-ui"`), otherwise a conversion. A `tool`
 * message becomes an assistant message.
 */
export function toUIMessage<UI_MESSAGE extends UIMessage = UIMessage>(
  message: AiMessage,
): UI_MESSAGE {
  const native = nativeOf(message);

  if (native !== undefined) {
    // SAFETY: the app picks UI_MESSAGE to match the messages it stored; validUIMessages checks them.
    return native as UI_MESSAGE;
  }

  const parts: UIPart[] = [];
  render(message.parts, new Map(), parts, new Map());

  // SAFETY: as above; the parts follow the AI SDK's UIMessage shape.
  return {
    id: message.id,
    role: message.role === "tool" ? "assistant" : message.role,
    parts,
    ...(message.metadata === undefined ? {} : { metadata: message.metadata }),
  } as UI_MESSAGE;
}

/**
 * Converts a history. Tool results and approvals in later messages, such as the
 * `tool` messages of other SDKs, update the tool part of the assistant message
 * that made the call.
 */
export function toUIMessages<UI_MESSAGE extends UIMessage = UIMessage>(
  messages: readonly AiMessage[],
): UI_MESSAGE[] {
  const out: UIMessage[] = [];
  const tools = new Map<string, ToolState>();
  let owner: { parts: UIPart[]; slots: Map<string, number> } | undefined;

  for (const message of messages) {
    const native = nativeOf(message);

    if (native !== undefined) {
      out.push(native);
      owner = undefined;
      continue;
    }

    if (message.role === "tool" && owner !== undefined) {
      render(message.parts, tools, owner.parts, owner.slots);
      continue;
    }

    const parts: UIPart[] = [];
    const slots = new Map<string, number>();
    render(message.parts, tools, parts, slots);
    out.push({
      id: message.id,
      role: message.role === "tool" ? "assistant" : message.role,
      parts,
      ...(message.metadata === undefined ? {} : { metadata: message.metadata }),
    });
    owner = message.role === "user" ? undefined : { parts, slots };
  }

  // SAFETY: the app picks UI_MESSAGE to match its history; validUIMessages checks it.
  return out as UI_MESSAGE[];
}

/** The schemas `validUIMessages` checks a history against. */
export type UIMessageSchemas<UI_MESSAGE extends UIMessage = UIMessage> = Omit<
  Parameters<typeof safeValidateUIMessages<UI_MESSAGE>>[0],
  "messages"
>;

/**
 * Converts a history like `toUIMessages`, then checks it with the AI SDK's
 * `safeValidateUIMessages` against the tools, metadata and data part schemas
 * the app uses now. A history saved before a tool's schema changed fails as
 * `validation` (`AI_MESSAGES_INVALID`), so the app can start a new branch
 * instead of sending the model a call it can't read.
 */
export function validUIMessages<UI_MESSAGE extends UIMessage = UIMessage>(
  messages: readonly AiMessage[],
  schemas: UIMessageSchemas<UI_MESSAGE> = {},
): AsyncResult<UI_MESSAGE[]> {
  return AsyncResult.from(async () => {
    const checked = await safeValidateUIMessages<UI_MESSAGE>({
      ...schemas,
      messages: toUIMessages(messages),
    });

    return checked.success
      ? ok(checked.data)
      : err(
          dbError("validation", checked.error.message, {
            hint: "AI_MESSAGES_INVALID",
            issues: [{ message: checked.error.message }],
          }),
        );
  });
}
