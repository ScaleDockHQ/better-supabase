import type { Inbox } from "../../src/blocks/inbox/index.ts";
import type { InboxOutboundJob } from "../../src/chat-sdk/outbound.ts";

import { createInbox } from "../../src/blocks/inbox/index.ts";
import { dbError, DbException } from "../../src/core/errors.ts";
import {
  conversationRow,
  fakeTransport,
  messageRow,
} from "../blocks/inbox/fixtures.ts";

interface StoredMessage {
  readonly id: string;
  readonly externalId: string;
  readonly direction: "inbound" | "outbound";
  body: string;
  metadata: unknown;
  delivery: { channel: string; status: string; external_id: unknown } | null;
}

export interface TurnInbox {
  readonly inbox: Inbox;
  /** The stream that holds conversation `c1`, or `null`. */
  readonly active: () => string | null;
  readonly inbound: () => readonly StoredMessage[];
  /** The bot's messages, in the order they were first posted. */
  readonly outbound: () => readonly StoredMessage[];
  /** The outbound jobs the inbox queued, one per new bot message. */
  readonly jobs: InboxOutboundJob[];
  /** The arguments of every call of one inbox function. */
  readonly calls: (fn: string) => unknown[];
}

/**
 * An inbox that behaves as the module does for one WhatsApp conversation, `c1`:
 * one active stream, an inbound message once per external id, a bot message
 * once per external id with one outbound job, and a delivery per message.
 */
export function turnInbox(
  options: {
    readonly active?: string | null;
    /** Runs before a delivery is recorded; a throw fails the record. */
    readonly beforeRecord?: (args: { readonly status: string }) => void;
  } = {},
): TurnInbox {
  let stream = options.active ?? null;
  const messages: StoredMessage[] = [];
  const jobs: InboxOutboundJob[] = [];

  const rowOf = (stored: StoredMessage) => ({
    ...messageRow,
    id: stored.id,
    body: stored.body,
    format: "markdown",
    attachments: [],
    reactions: [],
    external_id: stored.externalId,
    author_type: stored.direction === "inbound" ? "contact" : "bot",
    direction: stored.direction,
    metadata: stored.metadata,
    delivery: stored.delivery,
  });

  const byExternal = (
    direction: StoredMessage["direction"],
    externalId: string,
  ): StoredMessage | undefined =>
    messages.find(
      (stored) =>
        stored.direction === direction && stored.externalId === externalId,
    );

  const { transport, call } = fakeTransport({
    set_inbound_event_status: true,
    get_conversation: () => ({ ...conversationRow, active_stream_id: stream }),
    set_active_stream: (args: { stream_id: string | null }) => {
      if (
        args.stream_id !== null &&
        stream !== null &&
        stream !== args.stream_id
      ) {
        throw new DbException(
          dbError("conflict", "another stream is active in this conversation", {
            hint: "INBOX_STREAM_ACTIVE",
          }),
        );
      }

      stream = args.stream_id;

      return { ...conversationRow, active_stream_id: stream };
    },
    record_inbound: (args: {
      input: { message: { body: string; external_id: string } };
    }) => {
      const { body, external_id: externalId } = args.input.message;
      const known = byExternal("inbound", externalId);

      const stored = known ?? {
        id: `in${messages.length + 1}`,
        externalId,
        direction: "inbound" as const,
        body,
        metadata: {},
        delivery: null,
      };

      if (known === undefined) {
        messages.push(stored);
      }

      return {
        conversation_id: "c1",
        message_id: stored.id,
        contact_id: "ct1",
        tenant_id: "org",
        created: false,
        duplicate: known !== undefined,
      };
    },
    send_inbox_message: (args: {
      input: { body: string; external_id: string; metadata: unknown };
    }) => {
      const { body, external_id: externalId, metadata } = args.input;
      const known = byExternal("outbound", externalId);

      const stored = known ?? {
        id: `out${messages.length + 1}`,
        externalId,
        direction: "outbound" as const,
        body,
        metadata,
        delivery: null,
      };

      if (known === undefined) {
        messages.push(stored);
        jobs.push({ message_id: stored.id, conversation_id: "c1" });
      }

      return rowOf(stored);
    },
    edit_inbox_message: (args: { message: string; body: string }) => {
      const stored = messages.find((message) => message.id === args.message);

      if (stored === undefined) {
        throw new DbException(dbError("not_found", "no such message"));
      }

      stored.body = args.body;

      return rowOf(stored);
    },
    get_inbox_message: (args: { message: string }) => {
      const stored = messages.find((message) => message.id === args.message);

      return stored === undefined ? null : rowOf(stored);
    },
    record_delivery: (args: {
      message: string;
      channel: string;
      status: string;
      external_id?: unknown;
    }) => {
      options.beforeRecord?.(args);

      const stored = messages.find((message) => message.id === args.message);

      if (stored !== undefined) {
        stored.delivery = {
          channel: args.channel,
          status: args.status,
          external_id: args.external_id ?? null,
        };
      }

      return null;
    },
  });

  return {
    inbox: createInbox({ transport }),
    active: () => stream,
    inbound: () => messages.filter((stored) => stored.direction === "inbound"),
    outbound: () =>
      messages.filter((stored) => stored.direction === "outbound"),
    jobs,
    calls: (fn) =>
      call.mock.calls
        .filter(([, name]) => name === fn)
        .map(([, , args]) => args),
  };
}
