import type { AiChat } from "../blocks/ai-chat/ai-chat.ts";
import type {
  AiMessagePart,
  AiToolCallPart,
  AiToolResultPart,
} from "../blocks/ai-chat/message.ts";

import { sessionChatId } from "./sync.ts";

/**
 * Eve's `MAX_MESSAGE_PARTS`. A composer that sends to eve keeps attachments
 * inside this cap. The core does not import eve, so the number is copied.
 */
export const EVE_MAX_MESSAGE_PARTS = 64;

/** Drops parts past `max`. A composer that targets eve passes this cap. */
export function capEveParts<T>(
  parts: readonly T[],
  max: number = EVE_MAX_MESSAGE_PARTS,
): readonly T[] {
  return parts.length <= max ? parts : parts.slice(0, max);
}

/** A text block inside a structured history message. */
export interface EveHistoryTextPart {
  readonly type: "text";
  readonly text: string;
}

/** A file attachment. `data` is a URL eve resolves or downloads. */
export interface EveHistoryFilePart {
  readonly type: "file";
  readonly mediaType: string;
  readonly filename?: string;
  readonly data: URL;
}

/**
 * One completed tool call. eve reads either `output` or `error`, and does not
 * run the tool again.
 */
export type EveHistoryToolPart = {
  readonly type: "tool";
  readonly name: string;
  readonly input?: Readonly<Record<string, unknown>>;
} & (
  | { readonly output: unknown; readonly error?: never }
  | { readonly output?: never; readonly error: string }
);

export type EveHistoryUserPart = EveHistoryTextPart | EveHistoryFilePart;

export type EveHistoryAssistantPart = EveHistoryTextPart | EveHistoryToolPart;

/**
 * One message of eve's `history`. Either `text` or non-empty `parts`, never
 * both: that is the shape `send` and `t.session` accept.
 */
export type EveHistoryMessage =
  | {
      readonly id?: string;
      readonly role: "user";
      readonly text: string;
      readonly parts?: never;
    }
  | {
      readonly id?: string;
      readonly role: "user";
      readonly text?: never;
      readonly parts: readonly EveHistoryUserPart[];
    }
  | {
      readonly id?: string;
      readonly role: "assistant";
      readonly text: string;
      readonly parts?: never;
    }
  | {
      readonly id?: string;
      readonly role: "assistant";
      readonly text?: never;
      readonly parts: readonly EveHistoryAssistantPart[];
    };

export interface SessionHistoryOptions {
  /** The leaf to read up to. Defaults to the chat's current leaf. */
  readonly leafId?: string;
  /** Keeps the last `limit` messages. Default: all of them. */
  readonly limit?: number;
  /**
   * `"parts"` (the default) emits text, file and completed tool parts. `"text"`
   * keeps the earlier text-only shape.
   */
  readonly include?: "text" | "parts";
}

const textOf = (parts: readonly AiMessagePart[]): string =>
  parts.flatMap((part) => (part.type === "text" ? [part.text] : [])).join("\n");

const filePart = (part: AiMessagePart): EveHistoryFilePart | undefined => {
  if (part.type !== "file") {
    return undefined;
  }

  try {
    return {
      type: "file",
      mediaType: part.mediaType,
      data: new URL(part.url),
      ...(part.filename === undefined ? {} : { filename: part.filename }),
    };
  } catch {
    return undefined;
  }
};

const toolPart = (
  call: AiToolCallPart,
  result: AiToolResultPart | undefined,
): EveHistoryToolPart | undefined => {
  if (result === undefined) {
    return undefined;
  }

  const input = isObject(call.input) ? call.input : undefined;

  const named = {
    type: "tool" as const,
    name: call.toolName,
    ...(input === undefined ? {} : { input }),
  };

  if (result.isError === true) {
    const error =
      typeof result.output === "string" && result.output.length > 0
        ? result.output
        : "The tool call failed.";

    return { ...named, error };
  }

  return { ...named, output: result.output };
};

const toolResults = (
  parts: readonly AiMessagePart[],
): ReadonlyMap<string, AiToolResultPart> => {
  const results = new Map<string, AiToolResultPart>();

  for (const part of parts) {
    if (part.type === "tool-result") {
      results.set(part.toolCallId, part);
    }
  }

  return results;
};

const userParts = (
  parts: readonly AiMessagePart[],
): readonly EveHistoryUserPart[] => {
  const out: EveHistoryUserPart[] = [];

  for (const part of parts) {
    if (part.type === "text" && part.text.length > 0) {
      out.push({ type: "text", text: part.text });
      continue;
    }

    const file = filePart(part);

    if (file !== undefined) {
      out.push(file);
    }
  }

  return capEveParts(out);
};

const assistantParts = (
  parts: readonly AiMessagePart[],
): readonly EveHistoryAssistantPart[] => {
  const results = toolResults(parts);
  const out: EveHistoryAssistantPart[] = [];

  for (const part of parts) {
    if (part.type === "text" && part.text.length > 0) {
      out.push({ type: "text", text: part.text });
      continue;
    }

    if (part.type !== "tool-call") {
      continue;
    }

    const tool = toolPart(part, results.get(part.toolCallId));

    if (tool !== undefined) {
      out.push(tool);
    }
  }

  return capEveParts(out);
};

const isObject = (value: unknown): value is Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/**
 * The messages of a synced eve session, in eve's `history` shape, to seed a new
 * session with what the old one said: pass it as the first message's `history`
 * when you hand a conversation to a session on a newer eve version. An unknown
 * session reads as no history. The default `include` is `"parts"`, which adds
 * file and completed tool parts; `"text"` keeps the text-only shape.
 */
export async function sessionHistory(
  chats: Pick<AiChat, "messages">,
  sessionId: string,
  options: SessionHistoryOptions = {},
): Promise<readonly EveHistoryMessage[]> {
  const chatId = await sessionChatId(sessionId);
  const include = options.include ?? "parts";

  const path = await chats.messages.path({
    chatId,
    ...(options.leafId === undefined ? {} : { leafId: options.leafId }),
  });

  if (!path.ok) {
    if (path.error.kind === "not_found") {
      return [];
    }

    throw new Error(`eve session history: ${path.error.message}`);
  }

  const messages: EveHistoryMessage[] = [];

  for (const message of path.data) {
    if (message.role !== "user" && message.role !== "assistant") {
      continue;
    }

    if (include === "text") {
      const text = textOf(message.parts);

      if (text.length > 0) {
        messages.push({ id: message.id, role: message.role, text });
      }

      continue;
    }

    if (message.role === "user") {
      const parts = userParts(message.parts);

      if (parts.length > 0) {
        messages.push({ id: message.id, role: "user", parts });
      }

      continue;
    }

    const parts = assistantParts(message.parts);

    if (parts.length > 0) {
      messages.push({ id: message.id, role: "assistant", parts });
    }
  }

  return options.limit === undefined
    ? messages
    : messages.slice(-options.limit);
}
