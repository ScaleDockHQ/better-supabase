import { describe, expect, it, vi } from "vitest";

import { createInbox } from "../../src/blocks/inbox/index.ts";
import {
  ChatWindowClosedError,
  sendWithinWindowOrTemplate,
  WHATSAPP_WINDOW_MS,
  whatsappReplyState,
} from "../../src/chat-sdk/index.ts";
import {
  AT,
  conversationRow,
  fakeTransport,
} from "../blocks/inbox/fixtures.ts";

const at = Temporal.Instant.from(AT);

const inboxOf = (lastInbound: string | null) =>
  createInbox({
    transport: fakeTransport({
      get_conversation: { ...conversationRow, last_inbound_at: lastInbound },
    }).transport,
  });

const template = { name: "order_update", language: "en_US" };

function threadOf(withTemplate = true) {
  const post = vi.fn(async () => ({ id: "m" }));
  const sendTemplate = vi.fn(async () => ({ id: "t" }));

  return {
    post,
    sendTemplate,
    thread: {
      id: "whatsapp:1:2",
      adapter: withTemplate ? { sendTemplate } : {},
      post,
    },
  };
}

describe("whatsappReplyState", () => {
  it("is open until 24 hours after the contact's last message", () => {
    expect(WHATSAPP_WINDOW_MS).toBe(86_400_000);
    expect(whatsappReplyState(at, { now: at.add({ hours: 23 }) })).toBe("open");
    expect(
      whatsappReplyState(at, { now: at.add({ hours: 24 }), template: true }),
    ).toBe("template");
  });

  it("asks for a template once the window has closed and one exists", () => {
    const now = at.add({ hours: 25 });

    expect(whatsappReplyState(at, { now, template: true })).toBe("template");
    expect(whatsappReplyState(at, { now })).toBe("closed");
    expect(whatsappReplyState(at, { now, template: false })).toBe("closed");
  });

  it("is closed for a contact who never wrote", () => {
    expect(whatsappReplyState(null)).toBe("closed");
    expect(whatsappReplyState(null, { template: true })).toBe("template");
  });
});

describe("sendWithinWindowOrTemplate", () => {
  it("posts the message while the window is open", async () => {
    const { thread, post, sendTemplate } = threadOf();

    const sent = await sendWithinWindowOrTemplate(thread, "hello", {
      inbox: inboxOf(AT),
      conversationId: "c1",
      template,
      now: at.add({ hours: 1 }),
    });

    expect(sent.sent).toBe("message");
    expect(post).toHaveBeenCalledWith("hello");
    expect(sendTemplate).not.toHaveBeenCalled();
  });

  it("sends the template once the window has closed", async () => {
    const { thread, post, sendTemplate } = threadOf();

    const sent = await sendWithinWindowOrTemplate(thread, "hello", {
      inbox: inboxOf(AT),
      conversationId: "c1",
      template,
      now: at.add({ hours: 25 }),
    });

    expect(sent.sent).toBe("template");
    expect(sendTemplate).toHaveBeenCalledWith("whatsapp:1:2", template);
    expect(post).not.toHaveBeenCalled();
  });

  it("fails with CHAT_WINDOW_CLOSED without a template or a sender", async () => {
    const closed = { inbox: inboxOf(null), conversationId: "c1" };

    await expect(
      sendWithinWindowOrTemplate(threadOf().thread, "hello", closed),
    ).rejects.toMatchObject({ code: "CHAT_WINDOW_CLOSED" });
    await expect(
      sendWithinWindowOrTemplate(threadOf(false).thread, "hello", {
        ...closed,
        template,
      }),
    ).rejects.toBeInstanceOf(ChatWindowClosedError);
  });
});
