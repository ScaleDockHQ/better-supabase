import type { Adapter, Message, WebhookOptions } from "chat";

import type { Inbox } from "../blocks/inbox/contract.ts";
import type { InboxMessage, InboxUpload } from "../blocks/inbox/types.ts";
import type { MessageFile } from "../blocks/messaging/messaging.ts";
import type { StreamStore } from "../streams/store.ts";
import type { BotJobsOptions } from "./identity.ts";
import type {
  InboxActionEvent,
  InboxOutgoingFile,
  InboxReactionEvent,
} from "./inbox-adapter-parts.ts";

/**
 * The job the `inbox` module queues for a contact message while `bot_mode =
 * 'bot'`.
 */
export interface InboxBotJob {
  readonly conversation_id: string;
  readonly message_id: string;
  readonly thread_id?: string;
  readonly inbox_id?: string;
}

export interface InboxAdapterOptions {
  /** `createInbox` on a service transport: the bot writes as the service. */
  readonly inbox: Inbox;
  /** The bot's name on its messages and reactions. Defaults to `bot`. */
  readonly userName?: string;
  /**
   * Checks a request `handleWebhook` gets, such as a shared secret or a
   * signature. Without it `handleWebhook` answers 401; bot jobs go through
   * `dispatch` instead.
   */
  readonly verify?: (request: Request) => boolean | Promise<boolean>;
  /**
   * Stores streamed replies so a reader can resume them; the stream id lands in
   * the message's `metadata.stream_id`.
   */
  readonly streams?: StreamStore;
  /**
   * Issues a ticket for the contact's linked user before the bot's handlers
   * run, so they read and write as that user: `dispatch` resolves
   * `inboxIdentityOf(contactId)` through `principalByIdentity` (or the server's
   * `identities` hook) and calls `ticketFor` for a `kind: "user"` link, as
   * `botJobs` does. Read it with `ticketOf(message)`. A contact with no link
   * stays a visitor and gets no ticket.
   */
  readonly identities?: Omit<BotJobsOptions<unknown, unknown>, "enqueue">;
  /**
   * Reads a scanned attachment, such as from Storage with the service role. The
   * bot gets each clean file with its attachment id in `fetchMetadata`; with
   * `download` it can also read the bytes.
   */
  readonly download?: (file: MessageFile) => Promise<ArrayBuffer>;
  /**
   * The concurrency scope `getConcurrencyScope()` returns, such as the tenant
   * id when one `Chat` instance serves several tenants' inboxes.
   */
  readonly concurrencyScope?: string;
  /**
   * The inbox `openDM(contactId)` opens a bot conversation in. Without it the
   * adapter has no `openDM`, so `chat.openDM()` and the DM fallback of
   * `postEphemeral` are not available.
   */
  readonly dmInbox?: string;
  /**
   * Writes the bytes of a file the bot posts, to the `bucket` and `path` of
   * `target` (for example `supabase.storage.from(bucket).upload(path, data)`
   * with the service role). The adapter creates the attachment before and
   * confirms it after. Without it, posting a message with files throws.
   */
  readonly upload?: (
    target: InboxUpload,
    file: InboxOutgoingFile,
  ) => Promise<void>;
  /**
   * Marks a streamed reply as AI generated (`metadata.ai_generated`), so a
   * client can label it. Defaults to true; a streamed reply is the model's.
   */
  readonly aiGeneratedStreams?: boolean;
  /**
   * What happens to the model's reasoning chunks of a streamed reply. They
   * never become part of the message a contact reads. `"drop"` (the default)
   * discards them, and `"metadata"` keeps the text in `metadata.reasoning` of
   * the stored message, for your own tooling. Only choose `"metadata"` when the
   * contact's client does not show message metadata.
   */
  readonly reasoning?: "drop" | "metadata";
  /**
   * The action id that stops the bot's turn: `dispatchAction` calls `abortTurn`
   * for the thread instead of the bot's handlers. Defaults to `chat:stop`.
   */
  readonly stopActionId?: string;
  /**
   * Called after `abortTurn` when the stop action arrives, with the thread id.
   * `abortTurn` only reaches a handler Chat SDK runs; stop a turn that runs
   * elsewhere here, such as a durable workflow run through its stop hook
   * (`resumeThreadHook` of `better-supabase/workflow-sdk`).
   */
  readonly onStop?: (threadId: string, event: InboxActionEvent) => unknown;
}

/** The parts of an inbox thread id, `inbox:<inbox id>:<conversation id>`. */
export interface InboxThread {
  readonly inboxId: string;
  readonly conversationId: string;
}

export interface InboxAdapter extends Adapter<InboxThread, InboxMessage> {
  readonly name: "inbox";
  /**
   * Hands a queued bot job to Chat SDK: loads the contact's message and runs
   * the bot's handlers. Other authors are skipped. The options reach
   * `processMessage`; with `waitUntil` the whole job runs in the background and
   * the call returns at once.
   */
  dispatch(job: InboxBotJob, options?: WebhookOptions): Promise<void>;
  /**
   * The ticket `dispatch` issued for the message's linked user, for
   * `forContext({ ticket })`, while its handlers run; `undefined` for a
   * visitor, after `dispatch` returns, or without the `identities` option.
   */
  ticketOf(message: Message<InboxMessage>): string | undefined;
  /**
   * Hands a card button press to Chat SDK's `onAction` handlers. The stop
   * action (`stopActionId`) aborts the thread's running turn instead.
   */
  dispatchAction(
    event: InboxActionEvent,
    options?: WebhookOptions,
  ): Promise<void>;
  /** Hands a reaction to Chat SDK's `onReaction` handlers. */
  dispatchReaction(
    event: InboxReactionEvent,
    options?: WebhookOptions,
  ): Promise<void>;
}
