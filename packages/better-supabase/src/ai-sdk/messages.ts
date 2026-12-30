import type { UIMessage } from "ai";

import { safeValidateUIMessages } from "ai";

import type { AiMessage } from "../blocks/ai-chat/message.ts";
import type { ToolState, UIPart } from "./message-parts.ts";

import { isRecord } from "../core/block-helpers.ts";
import { dbError } from "../core/errors.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import { fromPart, renderParts } from "./message-parts.ts";

export { DENIED_TOOL_OUTPUT, meta } from "./message-parts.ts";

export {
  settleInterruptedToolCalls,
  type SettleInterruptedToolCallsOptions,
  withStableToolInputs,
} from "./message-stability.ts";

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

/** A message as the chat tree returns it with `native: true`. */
interface StoredLike extends AiMessage {
  readonly format?: string;
  readonly native?: unknown;
}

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
  renderParts(message.parts, new Map(), parts, new Map());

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
      renderParts(message.parts, tools, owner.parts, owner.slots);
      continue;
    }

    const parts: UIPart[] = [];
    const slots = new Map<string, number>();
    renderParts(message.parts, tools, parts, slots);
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
