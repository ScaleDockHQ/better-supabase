import { createMockAdapter, createMockState } from "@chat-adapter/tests";
import { RateLimitError } from "chat";
import { describe, expect, it, vi } from "vitest";

import type { ChatLike } from "../../src/chat-sdk/index.ts";

import { createInbox } from "../../src/blocks/inbox/index.ts";
import { ThreadLeaseBusyError } from "../../src/chat-sdk/lease.ts";
import { deliver } from "../../src/chat-sdk/outbound.ts";
import { whatsappWindowOpen } from "../../src/chat-sdk/whatsapp.ts";
import {
  AT,
  conversationRow,
  fakeTransport,
  messageRow,
} from "../blocks/inbox/fixtures.ts";

function chatOf(
  webhooks: ChatLike["webhooks"] = {},
  adapters: Record<string, ReturnType<typeof createMockAdapter>> = {},
) {
  const state = createMockState();

  const chat: ChatLike = {
    webhooks,
    getAdapter: (name) => adapters[name],
    getState: () => state,
  };

  return { chat, state };
}

describe("deliver", () => {
  function setup(
    overrides: {
      message?: unknown;
      conversation?: unknown;
      recordDelivery?: (args: Record<string, unknown>) => unknown;
    } = {},
  ) {
    const { transport, call } = fakeTransport({
      get_inbox_message:
        "message" in overrides
          ? overrides.message
          : { ...messageRow, direction: "outbound", author_type: "agent" },
      get_conversation:
        "conversation" in overrides ? overrides.conversation : conversationRow,
      record_delivery: overrides.recordDelivery ?? null,
    });

    const postMessage = vi.fn(async (threadId: string) => ({
      id: "wamid.out",
      threadId,
      raw: {},
    }));

    const whatsapp = createMockAdapter("whatsapp", { postMessage });

    const twilio = createMockAdapter("twilio", {
      postMessage: vi.fn(async () => {
        throw new Error("rate limited");
      }),
    });

    const { chat, state } = chatOf({}, { whatsapp, twilio });

    const deliveries = () =>
      call.mock.calls
        .filter(([, fn]) => fn === "record_delivery")
        .map(([, , args]) => args);

    return {
      chat,
      state,
      postMessage,
      deliveries,
      inbox: createInbox({ transport }),
    };
  }

  it("posts the reply, records it and remembers the echo", async () => {
    const { chat, inbox, state, postMessage, deliveries } = setup();

    const raw = await deliver({ chat, inbox })({
      message_id: "m1",
      conversation_id: "c1",
    });

    expect(raw?.id).toBe("wamid.out");
    expect(postMessage).toHaveBeenCalledWith("whatsapp:+3100:+3199", "hi");
    expect(
      await state.get("better-supabase:inbox:echo:whatsapp:wamid.out"),
    ).toBe(true);
    expect(deliveries()).toMatchObject([
      { channel: "whatsapp", external_id: "wamid.out", status: "sent" },
    ]);
  });

  it("sends a template when the window is closed", async () => {
    const { chat, inbox, postMessage } = setup({
      message: { ...messageRow, format: "markdown", body: "**x**" },
    });

    const template = vi.fn(() => ({ raw: "template" }));
    await deliver({ chat, inbox, template })({
      message_id: "m1",
      conversation_id: "c1",
    });

    expect(postMessage).toHaveBeenCalledWith("whatsapp:+3100:+3199", {
      raw: "template",
    });

    const markdown = setup({
      message: { ...messageRow, format: "markdown", body: "**x**" },
    });

    await deliver({
      chat: markdown.chat,
      inbox: markdown.inbox,
      template: () => null,
    })({ message_id: "m1", conversation_id: "c1" });

    expect(markdown.postMessage).toHaveBeenCalledWith("whatsapp:+3100:+3199", {
      markdown: "**x**",
    });
  });

  it("records a failed post and rethrows", async () => {
    const { chat, inbox, deliveries } = setup({
      conversation: {
        ...conversationRow,
        inbox: { id: "i1", name: "SMS", channel: "sms" },
      },
    });

    await expect(
      deliver({ chat, inbox })({ message_id: "m1", conversation_id: "c1" }),
    ).rejects.toThrow("rate limited");
    expect(deliveries()).toMatchObject([
      { channel: "sms", status: "failed", error: "rate limited" },
    ]);
  });

  it("retries a rate-limited post after the wait it asks for", async () => {
    const { chat, inbox, postMessage, deliveries } = setup();
    postMessage
      .mockRejectedValueOnce(new RateLimitError("slow down", 1))
      .mockRejectedValueOnce(
        Object.assign(new Error("slack 429"), {
          code: "RATE_LIMITED",
          retryAfter: 0,
        }),
      );

    const raw = await deliver({ chat, inbox })({
      message_id: "m1",
      conversation_id: "c1",
    });

    expect(raw?.id).toBe("wamid.out");
    expect(postMessage).toHaveBeenCalledTimes(3);
    expect(deliveries()).toMatchObject([{ status: "sent" }]);

    const long = setup();
    long.postMessage.mockRejectedValue(new RateLimitError("later", 60_000));

    await expect(
      deliver({ chat: long.chat, inbox: long.inbox })({
        message_id: "m1",
        conversation_id: "c1",
      }),
    ).rejects.toThrow("later");
    expect(long.postMessage).toHaveBeenCalledOnce();

    const capped = setup();
    capped.postMessage.mockRejectedValue(new RateLimitError("again"));

    await expect(
      deliver({ chat: capped.chat, inbox: capped.inbox, rateLimitRetries: 1 })({
        message_id: "m1",
        conversation_id: "c1",
      }),
    ).rejects.toThrow("again");
    expect(capped.postMessage).toHaveBeenCalledTimes(2);
  });

  it("does not post again when recording the delivery failed after the post", async () => {
    let down = true;

    const { chat, inbox, state, postMessage, deliveries } = setup({
      recordDelivery: () => {
        if (down) {
          throw new Error("database is down");
        }

        return null;
      },
    });

    const send = deliver({ chat, inbox });
    const job = { message_id: "m1", conversation_id: "c1" };

    await expect(send(job)).rejects.toThrow("database is down");
    expect(postMessage).toHaveBeenCalledOnce();
    expect(deliveries()).toMatchObject([
      { external_id: "wamid.out", status: "sent" },
    ]);

    down = false;

    const raw = await send(job);

    expect(raw).toMatchObject({
      id: "wamid.out",
      threadId: "whatsapp:+3100:+3199",
    });
    expect(postMessage).toHaveBeenCalledOnce();
    expect(deliveries()).toMatchObject([
      { external_id: "wamid.out", status: "sent" },
      { channel: "whatsapp", external_id: "wamid.out", status: "sent" },
    ]);

    expect(await state.get("better-supabase:inbox:posted:m1")).toBeNull();
  });

  it("records no failed delivery for a post the platform accepted", async () => {
    const { chat, inbox, deliveries } = setup({
      recordDelivery: (args) => {
        if (args["status"] === "sent") {
          throw new Error("database is down");
        }

        return null;
      },
    });

    await expect(
      deliver({ chat, inbox })({ message_id: "m1", conversation_id: "c1" }),
    ).rejects.toThrow("database is down");
    expect(deliveries().map((args) => args.status)).toEqual(["sent"]);
  });

  it("delivers when the state cannot remember the post or its echo", async () => {
    const { chat, inbox, state, postMessage, deliveries } = setup();

    vi.spyOn(state, "set").mockRejectedValue(new Error("state is down"));

    const raw = await deliver({ chat, inbox })({
      message_id: "m1",
      conversation_id: "c1",
    });

    expect(raw?.id).toBe("wamid.out");
    expect(postMessage).toHaveBeenCalledOnce();
    expect(deliveries()).toMatchObject([{ status: "sent" }]);
  });

  it("ends the job when nothing can remember an accepted post, and reports it", async () => {
    const failure = new Error("database is down");

    const { chat, inbox, state, postMessage } = setup({
      recordDelivery: () => {
        throw failure;
      },
    });

    vi.spyOn(state, "set").mockRejectedValue(new Error("state is down"));

    const onUnrecorded = vi.fn();
    const send = deliver({ chat, inbox, onUnrecorded });

    const raw = await send({ message_id: "m1", conversation_id: "c1" });

    expect(raw?.id).toBe("wamid.out");
    expect(postMessage).toHaveBeenCalledOnce();
    expect(onUnrecorded).toHaveBeenCalledOnce();
    expect(onUnrecorded.mock.calls[0]?.[0]).toMatchObject({
      messageId: "m1",
      channel: "whatsapp",
      externalId: "wamid.out",
    });
  });

  it("posts once when two workers run one job at the same time", async () => {
    let delivery: unknown = null;
    const sent = { ...messageRow, direction: "outbound", author_type: "agent" };

    const { chat, inbox, postMessage, deliveries } = setup({
      message: () => ({ ...sent, delivery }),
      recordDelivery: (args) => {
        delivery = { channel: args["channel"], status: args["status"] };

        return null;
      },
    });

    const send = deliver({ chat, inbox });
    const job = { message_id: "m1", conversation_id: "c1" };
    const [first, second] = await Promise.all([send(job), send(job)]);

    expect(postMessage).toHaveBeenCalledOnce();
    expect(first?.id).toBe("wamid.out");
    expect(second).toBeNull();
    expect(deliveries()).toMatchObject([{ status: "sent" }]);
  });

  it("fails the job, without a post, while another worker still holds the reply", async () => {
    const { chat, inbox, state, postMessage, deliveries } = setup();

    await state.acquireLock("better-supabase:inbox:deliver:m1", 60_000);

    const send = deliver({ chat, inbox, lockWaitMs: 0 });

    await expect(
      send({ message_id: "m1", conversation_id: "c1" }),
    ).rejects.toBeInstanceOf(ThreadLeaseBusyError);

    expect(postMessage).not.toHaveBeenCalled();
    expect(deliveries()).toEqual([]);
  });

  it("delivers without the lock when the state cannot lock", async () => {
    const { chat, inbox, state, postMessage, deliveries } = setup();

    vi.spyOn(state, "acquireLock").mockRejectedValue(
      new Error("state is down"),
    );

    const raw = await deliver({ chat, inbox })({
      message_id: "m1",
      conversation_id: "c1",
    });

    expect(raw?.id).toBe("wamid.out");
    expect(postMessage).toHaveBeenCalledOnce();
    expect(deliveries()).toMatchObject([{ status: "sent" }]);
  });

  it("skips a reply whose delivery is already recorded as sent", async () => {
    for (const status of ["sent", "delivered", "read"]) {
      const { chat, inbox, postMessage, deliveries } = setup({
        message: {
          ...messageRow,
          direction: "outbound",
          author_type: "agent",
          delivery: { channel: "whatsapp", status, error: null },
        },
      });

      expect(
        await deliver({ chat, inbox })({
          message_id: "m1",
          conversation_id: "c1",
        }),
      ).toBeNull();
      expect(postMessage).not.toHaveBeenCalled();
      expect(deliveries()).toEqual([]);
    }

    for (const status of ["queued", "failed"]) {
      const { chat, inbox, postMessage } = setup({
        message: {
          ...messageRow,
          direction: "outbound",
          author_type: "agent",
          delivery: { channel: "whatsapp", status, error: null },
        },
      });

      await deliver({ chat, inbox })({
        message_id: "m1",
        conversation_id: "c1",
      });

      expect(postMessage).toHaveBeenCalledOnce();
    }
  });

  it("skips notes, deleted and orphaned messages", async () => {
    for (const overrides of [
      { message: null },
      { message: { ...messageRow, kind: "note" } },
      { message: { ...messageRow, archived_at: AT } },
      { conversation: null },
    ]) {
      const { chat, inbox } = setup(overrides);

      expect(
        await deliver({ chat, inbox })({
          message_id: "m1",
          conversation_id: "c1",
        }),
      ).toBeNull();
    }
  });

  it("fails without an adapter", async () => {
    const { chat, inbox } = setup({
      conversation: { ...conversationRow, inbox: null },
    });

    await expect(
      deliver({ chat, inbox })({ message_id: "m1", conversation_id: "c1" }),
    ).rejects.toThrow(/no adapter/);

    const custom = setup();

    await expect(
      deliver({
        chat: custom.chat,
        inbox: custom.inbox,
        adapterFor: () => "teams",
      })({ message_id: "m1", conversation_id: "c1" }),
    ).rejects.toThrow(/no adapter/);
  });
});

describe("whatsappWindowOpen", () => {
  const inboxWith = (row: unknown) =>
    createInbox({
      transport: fakeTransport({ get_conversation: row }).transport,
    });

  const at = Temporal.Instant.from(AT);

  it("is open within 24 hours of conversations.last_inbound_at", async () => {
    const inbox = inboxWith(conversationRow);

    expect(await whatsappWindowOpen(inbox, "c1", at.add({ hours: 23 }))).toBe(
      true,
    );
    expect(await whatsappWindowOpen(inbox, "c1", at.add({ hours: 25 }))).toBe(
      false,
    );
    expect(
      await whatsappWindowOpen(
        inboxWith({ ...conversationRow, last_inbound_at: null }),
        "c1",
        at,
      ),
    ).toBe(false);
    expect(await whatsappWindowOpen(inboxWith(null), "c1")).toBe(false);
  });
});
