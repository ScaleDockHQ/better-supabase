import type { Attachment, Message } from "chat";

import type { Inbox } from "../blocks/inbox/contract.ts";
import type {
  InboundResult,
  InboxFileSource,
  PendingInboxFile,
} from "../blocks/inbox/types.ts";
import type { ChatLike } from "./channels.ts";
import type { DeliveryParser, ParsedDeliveries } from "./delivery.ts";
import type { ChatActionDecision } from "./identity.ts";
import type {
  ChatInteractiveAction,
  InteractiveParser,
} from "./interactive.ts";
import type { ChatInboundEvent, ChatInboundStore } from "./store.ts";

import { errorText } from "../core/block-helpers.ts";
import { DELIVERY_PARSERS } from "./delivery.ts";
import { echoKey } from "./echo.ts";
import { chatActionOf } from "./identity.ts";
import { INTERACTIVE_PARSERS } from "./interactive.ts";
import { isInboundStore, storeOf } from "./store.ts";

const CHANNELS: Readonly<Record<string, string>> = { twilio: "sms" };
const channelFor = (adapter: string): string => CHANNELS[adapter] ?? adapter;

/** The thread a Chat SDK handler gets, as much as `mirror` needs. */
export interface MirrorThread {
  readonly id: string;
  readonly adapter: { readonly name: string };
}

export interface InboundHandlerOptions {
  readonly chat: ChatLike;
  /**
   * `createInbox` on a service transport, or a `ChatInboundStore`. `drain` and
   * `importFiles` read the inbox's webhook store and files, so they need the
   * `Inbox`; with a store, replay events through `process`.
   */
  readonly inbox: Inbox | ChatInboundStore;
  /** The inbox each adapter's threads land in, by adapter name. */
  readonly inboxes: Readonly<Record<string, string>>;
  /**
   * Delivery status parsers by adapter name. Defaults to WhatsApp, Messenger,
   * Instagram and Twilio.
   */
  readonly parsers?: Readonly<Record<string, DeliveryParser>>;
  /**
   * Copies a platform file into storage for the inbox. Without it a file is
   * kept only when it has a public URL; platform URLs often need the bot's
   * token, so copy them. Either way the inbox stores it as a pending attachment
   * that `importFiles` fetches.
   */
  readonly copyFile?: (
    file: Attachment,
    context: { readonly adapter: string; readonly threadId: string },
  ) => Promise<InboxFileSource | null>;
  /**
   * The URL replayed requests carry. Defaults to
   * `https://inbox.local/<adapter>`.
   */
  readonly baseUrl?: string;
  /**
   * Passed to each adapter's webhook as `propagateHandlerErrors`: a handler
   * that throws fails the event, so `drain` replays it. Defaults to `false`,
   * where Chat SDK logs the error and the event counts as processed.
   */
  readonly propagateHandlerErrors?: boolean;
  /**
   * Whether Chat SDK's duplicate check runs on a replay. Chat SDK remembers
   * each message id it handled, so a retry of an event whose handler threw
   * would be dropped as a duplicate and lost.
   *
   * - `"first-attempt"` (the default) checks on the first attempt and skips the
   *   check from the second, so a retry reaches the handlers.
   * - `"always"` always checks. Use it when the Chat instance that replays has
   *   its own state and no retry should reprocess a message.
   * - `"never"` never checks: use it when the store or the queue already dedupes,
   *   as `chatWebhookPipeline` does.
   *
   * The attempt comes from `ChatInboundEvent.attempt`.
   */
  readonly deduplicate?: "first-attempt" | "always" | "never";
  /**
   * Interactive reply parsers by adapter name. Defaults to WhatsApp's button
   * and list replies (`whatsappInteractiveOf`).
   */
  readonly interactive?: Readonly<Record<string, InteractiveParser>>;
  /**
   * `chatActions(...)`: decides whether the contact behind a button reply may
   * act. A reply it refuses never reaches `onAction`. Without it every reply
   * reaches `onAction`, undecided.
   */
  readonly actions?: (
    action: ReturnType<typeof chatActionOf>,
  ) => Promise<ChatActionDecision>;
  /**
   * Runs for each button, list or quick reply in a replayed event. An event of
   * nothing but replies is not replayed into Chat SDK afterwards; one with
   * messages as well is. Without it replies reach Chat SDK like any message. A
   * throw fails the event, so it retries.
   */
  readonly onAction?: (
    action: ChatInteractiveAction,
    context: {
      readonly adapter: string;
      readonly event: ChatInboundEvent;
      /** The decision of `actions`; `undefined` without it. */
      readonly decision?: ChatActionDecision;
    },
  ) => Promise<void> | void;
}

export interface DrainResult {
  readonly processed: number;
  readonly failed: number;
}

export interface InboundHandler {
  /**
   * Replays one stored event: delivery statuses go to the inbox, the rest into
   * Chat SDK.
   */
  process(event: ChatInboundEvent): Promise<void>;
  /** Processes pending events, oldest first. */
  drain(options?: {
    readonly limit?: number;
    readonly maxAttempts?: number;
  }): Promise<DrainResult>;
  /**
   * Records a channel message in the inbox, from a Chat SDK handler. Skips the
   * bot's own messages (`author.isMe`) and the ones `deliver` posted (their
   * echo), returning `null` for those; other bots' messages are recorded.
   */
  mirror(thread: MirrorThread, message: Message): Promise<InboundResult | null>;
  /**
   * Fetches the channel files the inbox holds as pending attachments, writes
   * each to Storage and confirms it; a file that fails is marked `failed`.
   */
  importFiles(options: ImportFilesOptions): Promise<DrainResult>;
}

export interface ImportFilesOptions {
  /**
   * Writes the bytes to `file.bucket` at `file.path`, such as
   * `supabase.storage.from(file.bucket).upload(file.path, data)` with the
   * service role.
   */
  readonly write: (file: PendingInboxFile, data: Blob) => Promise<void>;
  /**
   * Reads a file. Defaults to fetching `file.source.url`; a source with only a
   * `path` (in `file.source.bucket`) fails until you pass `read`.
   */
  readonly read?: (file: PendingInboxFile) => Promise<Blob>;
  /** Defaults to 50. */
  readonly limit?: number;
}

async function getSource(file: PendingInboxFile): Promise<Blob> {
  if (file.source.url === undefined) {
    throw new Error(`file ${file.id} has no URL; pass read`);
  }

  const response = await fetch(file.source.url);

  if (!response.ok) {
    throw new Error(`${file.source.url} answered ${String(response.status)}`);
  }

  return response.blob();
}

/**
 * Replays stored webhook events and mirrors channel messages into the inbox. A
 * replay runs the adapter's own request check again, so an adapter that rejects
 * old signatures (Slack's five-minute window, or a Vercel Connect
 * `webhookVerifier`) fails events older than its window: drain them within it,
 * or let `webhook` verify and give the adapter a check that accepts replays.
 */
export function inboundHandler(options: InboundHandlerOptions): InboundHandler {
  const { chat } = options;
  const store = storeOf(options.inbox);
  // The webhook store and the file queue exist on the Inbox only.
  const inbox = isInboundStore(options.inbox) ? undefined : options.inbox;
  const parsers = options.parsers ?? DELIVERY_PARSERS;
  const baseUrl = options.baseUrl ?? "https://inbox.local";
  const interactiveParsers = options.interactive ?? INTERACTIVE_PARSERS;
  const dedupe = options.deduplicate ?? "first-attempt";

  const applyDeliveries = async (
    adapter: string,
    parsed: ParsedDeliveries,
  ): Promise<void> => {
    for (const update of parsed.updates) {
      await store.updateDeliveryStatus({
        channel: channelFor(adapter),
        externalId: update.externalId,
        status: update.status,
        ...(update.error === undefined ? {} : { error: update.error }),
      });
    }
  };

  const mark = async (
    event: ChatInboundEvent,
    status: "processing" | "processed" | "ignored" | "failed",
    error?: string,
  ): Promise<void> => {
    if (inbox === undefined) {
      return;
    }

    await inbox.inbound
      .setStatus({
        id: event.id,
        status,
        ...(error === undefined ? {} : { error }),
      })
      .orThrow();
  };

  const deduplicates = (event: ChatInboundEvent): boolean => {
    switch (dedupe) {
      case "always": {
        return true;
      }

      case "never": {
        return false;
      }

      case "first-attempt": {
        return (event.attempt ?? 1) <= 1;
      }

      default: {
        const unreachable: never = dedupe;

        return unreachable;
      }
    }
  };

  // Returns true when the event held nothing but replies.
  const applyActions = async (event: ChatInboundEvent): Promise<boolean> => {
    if (options.onAction === undefined) {
      return false;
    }

    const parsed = interactiveParsers[event.adapter]?.(event) ?? null;

    if (parsed === null || parsed.actions.length === 0) {
      return false;
    }

    for (const action of parsed.actions) {
      const decision = options.actions
        ? await options.actions(
            chatActionOf({
              actionId: action.actionId,
              ...(action.title === undefined ? {} : { value: action.title }),
              user: { userId: action.from },
              adapter: { name: event.adapter },
            }),
          )
        : undefined;

      if (decision !== undefined && !decision.allowed) {
        continue;
      }

      await options.onAction(action, {
        adapter: event.adapter,
        event,
        ...(decision === undefined ? {} : { decision }),
      });
    }

    return parsed.only;
  };

  const process = async (event: ChatInboundEvent): Promise<void> => {
    await mark(event, "processing");

    try {
      const parsed = parsers[event.adapter]?.(event) ?? null;

      if (parsed) {
        await applyDeliveries(event.adapter, parsed);
      }

      if (parsed?.only) {
        await mark(event, "processed");

        return;
      }

      if (await applyActions(event)) {
        await mark(event, "processed");

        return;
      }

      const handle = chat.webhooks[event.adapter];

      if (!handle) {
        await mark(event, "ignored", `no adapter named ${event.adapter}`);

        return;
      }

      const tasks: Promise<unknown>[] = [];

      const response = await handle(
        new Request(`${baseUrl}/${encodeURIComponent(event.adapter)}`, {
          method: "POST",
          headers: event.headers,
          body: event.body,
        }),
        {
          waitUntil: (task) => void tasks.push(task),
          ...(options.propagateHandlerErrors === true
            ? { propagateHandlerErrors: true }
            : {}),
          ...(deduplicates(event) ? {} : { deduplicate: false }),
        },
      );

      await Promise.all(tasks);

      if (response.status >= 400) {
        throw new Error(`${event.adapter} answered ${String(response.status)}`);
      }

      await mark(event, "processed");
    } catch (error) {
      await mark(event, "failed", errorText(error)).catch(() => undefined);
      throw error;
    }
  };

  const files = async (
    message: Message,
    adapter: string,
    threadId: string,
  ): Promise<InboxFileSource[]> => {
    const out: InboxFileSource[] = [];

    for (const file of message.attachments) {
      if (options.copyFile) {
        const copied = await options.copyFile(file, { adapter, threadId });

        if (copied) {
          out.push(copied);
        }
      } else if (file.url !== undefined) {
        out.push({
          url: file.url,
          ...(file.name === undefined ? {} : { name: file.name }),
          ...(file.mimeType === undefined
            ? {}
            : { contentType: file.mimeType }),
          ...(file.size === undefined ? {} : { size: file.size }),
        });
      }
    }

    return out;
  };

  return {
    process,
    drain: async (drainOptions = {}) => {
      if (inbox === undefined) {
        throw new TypeError(
          "drain reads the Inbox's webhook store: pass the Inbox, or replay events with process()",
        );
      }

      const events = await inbox.inbound
        .pending({
          limit: drainOptions.limit ?? 50,
          ...(drainOptions.maxAttempts === undefined
            ? {}
            : { maxAttempts: drainOptions.maxAttempts }),
        })
        .orThrow();

      let processed = 0;
      let failed = 0;

      for (const event of events) {
        try {
          await process({ ...event, attempt: event.attempts + 1 });
          processed += 1;
        } catch {
          failed += 1;
        }
      }

      return { processed, failed };
    },
    mirror: async (thread, message) => {
      const adapter = thread.adapter.name;

      if (message.author.isMe) {
        return null;
      }

      const state = chat.getState();

      if ((await state.get(echoKey(adapter, message.id))) !== null) {
        return null;
      }

      const inboxId = options.inboxes[adapter];

      if (inboxId === undefined) {
        throw new Error(`inboundHandler: no inbox for adapter "${adapter}"`);
      }

      const sources = await files(message, adapter, thread.id);

      return store.recordInbound({
        inboxId,
        threadId: thread.id,
        contact: {
          externalId: message.author.userId,
          name: message.author.fullName || message.author.userName,
          ...(message.author.email === undefined
            ? {}
            : { email: message.author.email }),
        },
        message: {
          body: message.text,
          externalId: message.id,
          ...(sources.length > 0 ? { files: sources } : {}),
        },
      });
    },
    importFiles: async (importOptions) => {
      if (inbox === undefined) {
        throw new TypeError("importFiles needs the Inbox, not a store");
      }

      const read = importOptions.read ?? getSource;

      const pending = await inbox.files
        .pending(importOptions.limit ?? 50)
        .orThrow();

      let processed = 0;
      let failed = 0;

      for (const file of pending) {
        try {
          await importOptions.write(file, await read(file));
          await inbox.files.stored(file.id).orThrow();
          processed += 1;
        } catch (error) {
          await inbox.files.failed({
            attachmentId: file.id,
            detail: errorText(error),
          });
          failed += 1;
        }
      }

      return { processed, failed };
    },
  };
}
