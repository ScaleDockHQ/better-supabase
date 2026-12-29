import type { Adapter, AdapterPostableMessage, RawMessage } from "chat";

import type { Inbox } from "../blocks/inbox/contract.ts";
import type { Conversation, InboxMessage } from "../blocks/inbox/types.ts";
import type { MessageFile } from "../blocks/messaging/messaging.ts";
import type { ChatLike } from "./channels.ts";
import type { ChatInboundStore } from "./store.ts";

import { errorText } from "../core/block-helpers.ts";
import { sleep } from "../core/sleep.ts";
import { ECHO_TTL_MS, echoKey } from "./echo.ts";
import { ThreadLeaseBusyError, withThreadLease } from "./lease.ts";
import { storeOf } from "./store.ts";

const postedKey = (messageId: string): string =>
  `better-supabase:inbox:posted:${messageId}`;

/** What `deliver` remembers of a post the platform accepted. */
interface PostedMessage {
  readonly id: string;
  readonly threadId: string;
}

/** The lease scope of one reply, so it never meets a thread's own lease. */
const DELIVER_SCOPE = "better-supabase:inbox:deliver";

const POSTED: ReadonlySet<string> = new Set(["sent", "delivered", "read"]);

const fromText = (message: InboxMessage): AdapterPostableMessage =>
  message.format === "markdown" ? { markdown: message.body } : message.body;

/** The job the `inbox` module queues for a staff reply on a channel inbox. */
export interface InboxOutboundJob {
  readonly message_id: string;
  readonly conversation_id: string;
  readonly inbox_id?: string;
}

/** A file `deliver` posts next to a reply, in the Chat SDK's `FileUpload` shape. */
export interface DeliverFile {
  readonly data: Buffer | Blob | ArrayBuffer;
  readonly filename: string;
  readonly mimeType?: string;
}

export interface DeliverOptions {
  readonly chat: ChatLike;
  /** `createInbox` on a service transport, or a `ChatInboundStore`. */
  readonly inbox: Inbox | ChatInboundStore;
  /**
   * Reads an attachment of the staff reply (for example from Supabase Storage)
   * so it posts as a file. Without it a reply's attachments are not sent.
   * Return `null` to skip one.
   */
  readonly download?: (file: MessageFile) => Promise<DeliverFile | null>;
  /**
   * The adapter that posts a conversation's replies. Defaults to the inbox's
   * channel (`sms` posts with `twilio`).
   */
  readonly adapterFor?: (conversation: Conversation) => string;
  /**
   * The approved template to send when the channel's reply window is closed,
   * such as WhatsApp's 24 hours after the contact's last message. Return `null`
   * to post the message as is.
   */
  readonly template?: (context: {
    readonly conversation: Conversation;
    readonly message: InboxMessage;
    readonly adapter: Adapter;
  }) => Promise<AdapterPostableMessage | null> | AdapterPostableMessage | null;
  /**
   * How often a post the platform rate-limits is retried in place, after the
   * `retryAfterMs` (or `retryAfter` seconds) the error carries. Defaults to 2.
   */
  readonly rateLimitRetries?: number;
  /**
   * The longest wait a retry takes; a longer `retryAfter` throws so the job
   * retries later. Defaults to 10 seconds.
   */
  readonly maxRetryWaitMs?: number;
  /**
   * How long a job waits, in milliseconds, for another worker that delivers the
   * same reply. Past it the job fails with a `ThreadLeaseBusyError` and posts
   * nothing, so the queue retries it. Defaults to 5 seconds.
   */
  readonly lockWaitMs?: number;
  /**
   * Called when the platform accepted a post and neither the delivery nor the
   * Chat state could record it. The job then ends without an error, because a
   * retry would post the reply a second time; the delivery keeps its earlier
   * status, so log this or alert on it.
   */
  readonly onUnrecorded?: (post: {
    readonly messageId: string;
    readonly channel: string;
    /** The platform's id of the posted message. */
    readonly externalId: string;
    readonly error: unknown;
  }) => void;
}

/**
 * The wait a Chat SDK rate limit error asks for: `RateLimitError`'s
 * `retryAfterMs`, or the `retryAfter` seconds of `@chat-adapter/shared`'s
 * `AdapterRateLimitError`. `undefined` for any other error.
 */
function rateLimitWaitMs(error: unknown): number | undefined {
  if (
    typeof error !== "object" ||
    error === null ||
    !("code" in error) ||
    error.code !== "RATE_LIMITED"
  ) {
    return undefined;
  }

  if ("retryAfterMs" in error && typeof error.retryAfterMs === "number") {
    return error.retryAfterMs;
  }

  if ("retryAfter" in error && typeof error.retryAfter === "number") {
    return error.retryAfter * 1000;
  }

  return 0;
}

/**
 * Posts a staff reply the `inbox` module queued on its channel, records the
 * delivery with the platform's message id, and remembers the id so `mirror`
 * skips the platform's echo. A rate-limited post waits and retries in place
 * (`rateLimitRetries`); a failed post is recorded and thrown, so the job
 * retries.
 *
 * A reply is posted once. A reply whose delivery is `sent`, `delivered` or
 * `read` is skipped. Two workers on one job take turns under a lock in the Chat
 * state (`lockWaitMs`), so the second finds the first one's record. When the
 * delivery can't be recorded after the platform accepted the post, the job
 * fails and its retry records the delivery without posting, from a marker in
 * the Chat state. When the marker can't be written either, the job ends and
 * `onUnrecorded` is called.
 *
 * One case posts twice: the platform accepted a post and the worker never
 * learned it, because the response was lost or the process died before the
 * marker was written. The retry cannot tell that from a post that failed.
 */
export function deliver(
  options: DeliverOptions,
): (job: InboxOutboundJob) => Promise<RawMessage | null> {
  const { chat } = options;
  const store = storeOf(options.inbox);
  const retries = options.rateLimitRetries ?? 2;
  const maxWait = options.maxRetryWaitMs ?? 10_000;

  const postWithRetry = async (
    post: () => Promise<RawMessage>,
  ): Promise<RawMessage> => {
    for (let attempt = 0; ; attempt += 1) {
      try {
        return await post();
      } catch (error) {
        const wait = rateLimitWaitMs(error);

        if (wait === undefined || attempt >= retries || wait > maxWait) {
          throw error;
        }

        await sleep(wait);
      }
    }
  };

  const run = async (job: InboxOutboundJob): Promise<RawMessage | null> => {
    const found = await store.outbound(job.message_id);

    if (!found) {
      return null;
    }

    const { message, conversation } = found;

    if (message.delivery && POSTED.has(message.delivery.status)) {
      return null;
    }

    const name =
      options.adapterFor?.(conversation) ??
      (conversation.inbox?.channel === "sms"
        ? "twilio"
        : conversation.inbox?.channel);

    const adapter = name === undefined ? undefined : chat.getAdapter(name);

    if (!adapter || name === undefined) {
      throw new Error(
        `deliver: no adapter for conversation ${conversation.id}`,
      );
    }

    const channel = conversation.inbox?.channel ?? name;
    const state = chat.getState();

    const post = async (): Promise<RawMessage> => {
      const template = await options.template?.({
        conversation,
        message,
        adapter,
      });

      const files: DeliverFile[] = [];

      for (const attachment of template ? [] : message.attachments) {
        const file = await options.download?.(attachment);

        if (file) {
          files.push(file);
        }
      }

      const text =
        message.format === "markdown"
          ? { markdown: message.body }
          : { raw: message.body };

      const content =
        template ?? (files.length > 0 ? { ...text, files } : fromText(message));

      return postWithRetry(() =>
        adapter.postMessage(conversation.threadId, content),
      );
    };

    const earlier = await state.get<PostedMessage>(postedKey(message.id));
    let posted: RawMessage;
    let marked = earlier !== null;

    if (earlier === null) {
      try {
        posted = await post();
      } catch (error) {
        await store
          .recordDeliveryAttempt({
            messageId: message.id,
            channel,
            status: "failed",
            error: errorText(error),
          })
          .catch(() => undefined);
        throw error;
      }

      marked = await written(
        state.set(
          postedKey(message.id),
          { id: posted.id, threadId: posted.threadId },
          ECHO_TTL_MS,
        ),
      );
    } else {
      posted = { id: earlier.id, threadId: earlier.threadId, raw: null };
    }

    // The platform has the reply from here on, so a failure below must not
    // reach the `failed` record above or a retry that posts.
    await written(state.set(echoKey(name, posted.id), true, ECHO_TTL_MS));

    try {
      await store.recordOutbound({
        messageId: message.id,
        channel,
        externalId: posted.id,
      });
    } catch (error) {
      if (marked) {
        throw error;
      }

      options.onUnrecorded?.({
        messageId: message.id,
        channel,
        externalId: posted.id,
        error,
      });

      return posted;
    }

    await written(state.delete(postedKey(message.id)));

    return posted;
  };

  return async (job) => {
    let outcome: PromiseSettledResult<RawMessage | null>;

    try {
      outcome = await withThreadLease(
        job.message_id,
        {
          state: chat.getState(),
          scope: DELIVER_SCOPE,
          waitMs: options.lockWaitMs ?? 5000,
        },
        async () => {
          const [settled] = await Promise.allSettled([run(job)]);

          return settled;
        },
      );
    } catch (error) {
      if (error instanceof ThreadLeaseBusyError) {
        throw error;
      }

      // Only taking the lease rejects here. A state that cannot lock still
      // delivers, as one that cannot remember a post does: the delivery
      // record alone then guards the reply.
      return run(job);
    }

    if (outcome.status === "rejected") {
      throw outcome.reason;
    }

    return outcome.value;
  };
}

/** Whether a state write went through. */
async function written(write: Promise<unknown>): Promise<boolean> {
  try {
    await write;

    return true;
  } catch {
    return false;
  }
}
