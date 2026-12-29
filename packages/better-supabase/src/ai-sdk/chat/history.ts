import type { ModelMessage, UIMessage } from "ai";

import { createSummaryMessage } from "ai";

import type {
  AiChat,
  AiChatRecord,
  AiChatSummary,
} from "../../blocks/ai-chat/ai-chat.ts";

/**
 * Keeps the prompt short without changing its first bytes on every turn. A
 * history that is pruned on each turn starts differently each time, so the
 * provider's prompt cache never matches. With this option the history stays
 * whole until it passes a threshold; then its older part is summarized once,
 * the summary is stored on the chat, and every later turn sends that same
 * summary in place of those messages.
 */
export interface AssistantSummaryOptions<
  UI_MESSAGE extends UIMessage = UIMessage,
> {
  /**
   * Summarize once more than this many messages follow the stored summary.
   * Count UI messages: a user message and the answer to it are two.
   */
  readonly afterMessages: number;
  /**
   * How many of the newest messages stay as they are. Defaults to half of
   * `afterMessages`.
   */
  readonly keep?: number;
  /**
   * Writes the summary of `messages`. `previous` is the stored summary they
   * follow, which the new one replaces, so fold it in.
   */
  readonly summarize: (input: {
    readonly chat: AiChatRecord;
    readonly messages: UI_MESSAGE[];
    readonly previous: string | undefined;
  }) => PromiseLike<string>;
}

/** The history a turn sends: the stored summary and the messages after it. */
export interface SummarizedHistory<UI_MESSAGE extends UIMessage = UIMessage> {
  readonly uiMessages: UI_MESSAGE[];
  readonly summary: AiChatSummary | undefined;
}

/**
 * The messages after the chat's stored summary. A summary whose last message is
 * not on this branch of the chat does not apply, and the history stays whole.
 */
export function afterSummary<UI_MESSAGE extends UIMessage>(
  uiMessages: UI_MESSAGE[],
  summary: AiChatSummary | undefined,
): SummarizedHistory<UI_MESSAGE> {
  if (summary === undefined) {
    return { uiMessages, summary: undefined };
  }

  const through = uiMessages.findIndex(
    (message) => message.id === summary.throughMessageId,
  );

  return through === -1
    ? { uiMessages, summary: undefined }
    : { uiMessages: uiMessages.slice(through + 1), summary };
}

/**
 * Where to cut a history of `length` messages so `keep` of the newest stay and
 * the kept part starts with a user message. `0` means nothing is summarized.
 */
function cutOf(uiMessages: readonly UIMessage[], keep: number): number {
  let cut = Math.max(0, uiMessages.length - Math.max(1, keep));

  while (cut > 0 && uiMessages[cut]?.role !== "user") {
    cut -= 1;
  }

  return cut;
}

/**
 * The turn's history under `options`: the stored summary applies, and a history
 * past the threshold is summarized and stored first. A failed `summarize` or
 * write leaves the history as it was and is reported to `onError`, so the
 * answer is never refused for it.
 */
export async function summarizedHistory<UI_MESSAGE extends UIMessage>(
  chats: Pick<AiChat, "chats">,
  chat: AiChatRecord,
  uiMessages: UI_MESSAGE[],
  options: AssistantSummaryOptions<UI_MESSAGE> | undefined,
  onError: (error: unknown) => void,
): Promise<SummarizedHistory<UI_MESSAGE>> {
  const current = afterSummary(uiMessages, chat.summary);

  if (
    options === undefined ||
    current.uiMessages.length <= options.afterMessages
  ) {
    return current;
  }

  const cut = cutOf(
    current.uiMessages,
    options.keep ?? Math.floor(options.afterMessages / 2),
  );

  const last = current.uiMessages[cut - 1];

  if (last === undefined) {
    return current;
  }

  try {
    const text = await options.summarize({
      chat,
      messages: current.uiMessages.slice(0, cut),
      previous: current.summary?.text,
    });

    const stored = await chats.chats.setSummary({
      chatId: chat.id,
      summary: text,
      throughMessageId: last.id,
    });

    if (!stored.ok) {
      onError(stored.error);

      return current;
    }

    return {
      uiMessages: current.uiMessages.slice(cut),
      summary: { text, throughMessageId: last.id },
    };
  } catch (cause) {
    onError(cause);

    return current;
  }
}

/** The stored summary as the first model message, before the history. */
export function withSummary(
  messages: ModelMessage[],
  summary: AiChatSummary | undefined,
): ModelMessage[] {
  return summary === undefined
    ? messages
    : [
        createSummaryMessage(
          `<conversation-summary>\n${summary.text}\n</conversation-summary>`,
        ),
        ...messages,
      ];
}
