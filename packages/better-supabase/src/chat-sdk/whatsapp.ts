import type { Inbox } from "../blocks/inbox/contract.ts";
import type { ChatInboundStore } from "./store.ts";

import { nowInstant } from "../core/temporal.ts";
import { storeOf } from "./store.ts";

/** WhatsApp's customer service window: 24 hours after the contact wrote. */
export const WHATSAPP_WINDOW_MS = 86_400_000;

/**
 * What a reply on WhatsApp can be: the `message` itself while the window is
 * `open`, an approved `template` once it has closed, or nothing (`closed`).
 */
export type WhatsappReplyState = "open" | "template" | "closed";

/**
 * The reply state of a conversation from the time its contact last wrote
 * (`conversation.lastInboundAt`), without a read. `template` says whether an
 * approved template exists to send once the window has closed.
 */
export function whatsappReplyState(
  lastInboundAt: Temporal.Instant | null,
  options: {
    readonly template?: boolean;
    readonly now?: Temporal.Instant;
  } = {},
): WhatsappReplyState {
  const now = options.now ?? nowInstant();

  if (
    lastInboundAt !== null &&
    lastInboundAt.epochMilliseconds + WHATSAPP_WINDOW_MS > now.epochMilliseconds
  ) {
    return "open";
  }

  return options.template === true ? "template" : "closed";
}

/**
 * True while WhatsApp's customer service window is open: within 24 hours of the
 * contact's last message. It reads the conversation; with the conversation at
 * hand, `whatsappReplyState(conversation.lastInboundAt)` needs no read.
 */
export async function whatsappWindowOpen(
  inbox: Inbox | ChatInboundStore,
  conversationId: string,
  now: Temporal.Instant = nowInstant(),
): Promise<boolean> {
  const last = await storeOf(inbox).lastInboundAt(conversationId);

  return whatsappReplyState(last, { now }) === "open";
}

/** An approved WhatsApp message template, as `@chat-adapter/whatsapp` sends it. */
export interface WhatsappTemplate {
  readonly name: string;
  /** The template's language code, such as `en_US`. */
  readonly language: string;
  /** Header, body and button parameters, in the Cloud API's `components` shape. */
  readonly components?: readonly Record<string, unknown>[];
}

/**
 * The part of `@chat-adapter/whatsapp`'s adapter that sends a template. It is
 * typed structurally, so the package stays an optional peer.
 */
export interface WhatsappTemplateAdapter {
  sendTemplate(threadId: string, template: WhatsappTemplate): Promise<unknown>;
}

/** A Chat SDK thread, as `sendWithinWindowOrTemplate` uses it. */
export interface WindowedThread<M> {
  readonly id: string;
  readonly adapter: unknown;
  post(message: M): Promise<unknown>;
}

export interface SendWithinWindowOptions {
  /** `createInbox` on a service transport, or a `ChatInboundStore`. */
  readonly inbox: Inbox | ChatInboundStore;
  /** The conversation whose last inbound message opens the window. */
  readonly conversationId: string;
  /** Sent in place of the message once the 24-hour window has closed. */
  readonly template?: WhatsappTemplate;
  readonly now?: Temporal.Instant;
}

/** Thrown when the window is closed and no template can be sent. */
export class ChatWindowClosedError extends Error {
  readonly code = "CHAT_WINDOW_CLOSED";
  readonly conversationId: string;

  constructor(conversationId: string, reason: string) {
    super(
      `The WhatsApp reply window of conversation ${conversationId} is closed: ${reason}`,
    );
    this.name = "ChatWindowClosedError";
    this.conversationId = conversationId;
  }
}

const hasSendTemplate = (value: unknown): value is WhatsappTemplateAdapter =>
  typeof value === "object" &&
  value !== null &&
  "sendTemplate" in value &&
  typeof value.sendTemplate === "function";

/**
 * Posts `message` while the contact's 24-hour window is open (it reads
 * `conversations.last_inbound_at`), and the approved `template` through the
 * adapter's `sendTemplate` once it has closed. A closed window with no
 * template, or an adapter without `sendTemplate`, throws a
 * `ChatWindowClosedError` (`code: "CHAT_WINDOW_CLOSED"`) instead of letting
 * WhatsApp reject the post.
 */
export async function sendWithinWindowOrTemplate<M>(
  thread: WindowedThread<M>,
  message: M,
  options: SendWithinWindowOptions,
): Promise<{ readonly sent: "message" | "template"; readonly raw: unknown }> {
  const state = whatsappReplyState(
    await storeOf(options.inbox).lastInboundAt(options.conversationId),
    {
      template: options.template !== undefined,
      ...(options.now === undefined ? {} : { now: options.now }),
    },
  );

  if (state === "open") {
    return { sent: "message", raw: await thread.post(message) };
  }

  if (state === "closed" || options.template === undefined) {
    throw new ChatWindowClosedError(
      options.conversationId,
      "send an approved template",
    );
  }

  if (!hasSendTemplate(thread.adapter)) {
    throw new ChatWindowClosedError(
      options.conversationId,
      "the adapter cannot send a template",
    );
  }

  return {
    sent: "template",
    raw: await thread.adapter.sendTemplate(thread.id, options.template),
  };
}
