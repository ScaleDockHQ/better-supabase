import type { LanguageModelUsage, ModelMessage } from "ai";

import {
  createSummaryMessage,
  isSummaryMessage,
  splitMessages,
  tokenUsage,
} from "ai";

/** Writes one summary of the older messages of a conversation. */
export type SummarizeMessages = (
  older: readonly ModelMessage[],
) => PromiseLike<string>;

export interface CompactMessagesOptions {
  readonly messages: readonly ModelMessage[];
  /**
   * The trailing exchanges kept word for word. An exchange keeps a tool call
   * with its result and an approval with its answer. Defaults to 4.
   */
  readonly keepRecentExchanges?: number;
  /**
   * Summarizes the older messages. They start with the previous summary when
   * there is one (`isSummaryMessage`), so it can update that one.
   */
  readonly summarize: SummarizeMessages;
}

/** Summarizes a long agent run once a model call's input reaches a size. */
export interface AgentSummarizeOptions {
  /** Summarize once a model call's input reaches this many tokens. */
  readonly maxInputTokens: number;
  /** The trailing exchanges kept word for word. Defaults to 4. */
  readonly keepRecentExchanges?: number;
  readonly summarize: SummarizeMessages;
  /**
   * Called when `summarize` fails. The step then runs on the messages as they
   * were.
   */
  readonly onError?: (error: unknown) => void;
}

const DEFAULT_RECENT_EXCHANGES = 4;

/**
 * Replaces the older messages of a conversation with one summary message
 * (`createSummaryMessage`), and keeps the system messages, the provider's own
 * compaction items and the recent exchanges as they are (`splitMessages`).
 * Returns the messages unchanged when only a summary or nothing is older, or
 * when the summary is empty.
 */
export async function compactMessages(
  options: CompactMessagesOptions,
): Promise<ModelMessage[]> {
  const { system, custom, older, recent } = splitMessages({
    messages: options.messages,
    keepRecentExchanges:
      options.keepRecentExchanges ?? DEFAULT_RECENT_EXCHANGES,
  });

  if (older.every((message) => isSummaryMessage(message))) {
    return [...options.messages];
  }

  const summary = (await options.summarize(older)).trim();

  if (summary === "") {
    return [...options.messages];
  }

  return [...system, ...custom, createSummaryMessage(summary), ...recent];
}

/**
 * The input tokens of the last model call among `steps`, read with the AI SDK's
 * `tokenUsage`, or `undefined` before the first call.
 */
export function lastInputTokens(
  steps: readonly { readonly usage: LanguageModelUsage }[],
): number | undefined {
  const usage = tokenUsage();

  for (const [stepNumber, step] of steps.entries()) {
    usage.record(step.usage, { stepNumber });
  }

  return usage.last?.inputTokens;
}
