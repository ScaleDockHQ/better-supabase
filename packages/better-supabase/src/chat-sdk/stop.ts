import type { ActionEvent, Chat } from "chat";

/** The action id that stops the bot's turn in a thread. */
export const INBOX_STOP_ACTION = "chat:stop";

/** The part of a Chat SDK `Chat` that `stopOnAction` uses. */
export interface StopActionChat {
  onAction(
    actionIds: string[] | string,
    handler: (event: ActionEvent) => void | Promise<void>,
  ): void;
  abortTurn: Chat["abortTurn"];
}

export interface StopOnActionOptions {
  /**
   * Stops the turn that runs outside Chat SDK for the thread, such as a durable
   * workflow run: resume its stop hook here, for example with
   * `resumeThreadHook(threadId, {}, { token: durableStopToken })` from
   * `better-supabase/workflow-sdk`.
   */
  readonly stop: (threadId: string, event: ActionEvent) => unknown;
  /** The action ids of the stop button. Defaults to `chat:stop`. */
  readonly actionId?: string | readonly string[];
}

/**
 * Wires a stop button to the turn of its thread. A press first aborts the
 * handler Chat SDK runs for the thread (`chat.abortTurn`, which reaches every
 * process that shares the state), then calls `stop`, which reaches a turn Chat
 * SDK does not run. `stop` is called when the abort fails too, and the abort's
 * error is rethrown after it. `inboxAdapter` handles its own stop action: give
 * it the same function as `onStop`.
 */
export function stopOnAction(
  chat: StopActionChat,
  options: StopOnActionOptions,
): void {
  const ids = options.actionId ?? INBOX_STOP_ACTION;

  chat.onAction(typeof ids === "string" ? ids : [...ids], async (event) => {
    try {
      await chat.abortTurn(event.threadId);
    } finally {
      await options.stop(event.threadId, event);
    }
  });
}
