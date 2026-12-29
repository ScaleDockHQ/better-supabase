import type { createMockAdapter } from "@chat-adapter/tests";

import { createMockState, createTestMessage } from "@chat-adapter/tests";
import { describe, expect, it, vi } from "vitest";

import type { ChatLike } from "../../src/chat-sdk/index.ts";

import { createInbox } from "../../src/blocks/inbox/index.ts";
import { inboundHandler } from "../../src/chat-sdk/inbound.ts";
import { AT, fakeTransport, storedEventRow } from "../blocks/inbox/fixtures.ts";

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

describe("inboundHandler", () => {
  const event = (adapter: string, body = "{}") => ({
    ...storedEventRow,
    adapter,
    body,
  });

  function setup(webhooks: ChatLike["webhooks"], pending: unknown[] = []) {
    const { transport, call } = fakeTransport({
      set_inbound_event_status: true,
      set_delivery_status: 1,
      pending_inbound_events: pending,
      record_inbound: {
        conversation_id: "c1",
        message_id: "m1",
        contact_id: "ct1",
        tenant_id: "org",
        created: true,
        duplicate: false,
      },
    });

    const { chat, state } = chatOf(webhooks);
    const inbox = createInbox({ transport });

    const statuses = () =>
      call.mock.calls
        .filter(([, fn]) => fn === "set_inbound_event_status")
        .map(([, , args]) => args.status);

    return {
      chat,
      state,
      call,
      statuses,
      handler: inboundHandler({ chat, inbox, inboxes: { slack: "i1" } }),
    };
  }

  it("applies delivery-only events without replaying them", async () => {
    const slack = vi.fn();
    const { handler, call, statuses } = setup({ whatsapp: slack });

    const stored = {
      id: "e1",
      adapter: "twilio",
      externalId: null,
      inboxId: null,
      tenant: null,
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: "MessageSid=SM1&MessageStatus=delivered",
      attempts: 0,
      receivedAt: Temporal.Instant.from(AT),
    };

    await handler.process(stored);

    expect(slack).not.toHaveBeenCalled();
    expect(statuses()).toEqual(["processing", "processed"]);

    const update = call.mock.calls.find(
      ([, fn]) => fn === "set_delivery_status",
    )?.[2];

    expect(update).toMatchObject({
      channel: "sms",
      external_id: "SM1",
      status: "delivered",
    });
  });

  it("replays other events into Chat SDK and waits for its tasks", async () => {
    let finished = false;

    const slack = vi.fn(
      async (
        request: Request,
        options?: { waitUntil?: (task: Promise<unknown>) => void },
      ) => {
        expect(request.url).toBe("https://inbox.local/slack");
        expect(await request.text()).toBe('{"a":1}');

        options?.waitUntil?.(
          new Promise((resolve) => {
            setTimeout(resolve, 1);
          }).then(() => {
            finished = true;

            return true;
          }),
        );

        return new Response("ok");
      },
    );

    const { handler, statuses } = setup({ slack }, [
      event("slack", '{"a":1}'),
      event("teams"),
      event("broken"),
    ]);

    const failing = setup({
      broken: async () => new Response("no", { status: 500 }),
    });

    const result = await handler.drain({ maxAttempts: 3 });

    expect(finished).toBe(true);
    expect(result).toEqual({ processed: 3, failed: 0 });
    expect(statuses()).toEqual([
      "processing",
      "processed",
      "processing",
      "ignored",
      "processing",
      "ignored",
    ]);
    await expect(
      failing.handler.process({
        id: "e2",
        adapter: "broken",
        headers: {},
        body: "{}",
      }),
    ).rejects.toThrow(/broken answered 500/);
    expect(failing.statuses()).toEqual(["processing", "failed"]);
  });

  it("counts failed events", async () => {
    const { handler } = setup(
      { slack: async () => new Response("no", { status: 502 }) },
      [event("slack")],
    );

    expect(await handler.drain()).toEqual({ processed: 0, failed: 1 });
  });

  it("passes propagateHandlerErrors to the adapter's webhook", async () => {
    const slack = vi.fn(async () => new Response("ok"));
    const { chat } = chatOf({ slack });

    const inbox = createInbox({
      transport: fakeTransport({
        set_inbound_event_status: true,
        pending_inbound_events: [event("slack")],
      }).transport,
    });

    await inboundHandler({ chat, inbox, inboxes: {} }).drain();

    expect(slack.mock.calls[0]).not.toHaveProperty("1.propagateHandlerErrors");

    await inboundHandler({
      chat,
      inbox,
      inboxes: {},
      propagateHandlerErrors: true,
    }).drain();

    expect(slack.mock.calls[1]).toHaveProperty(
      "1.propagateHandlerErrors",
      true,
    );
  });

  it("mirrors contact messages and skips bots and echoes", async () => {
    const { handler, call, state } = setup({});
    const thread = { id: "slack:C1:1.2", adapter: { name: "slack" } };

    const message = createTestMessage("1.3", "hi", {
      author: {
        userId: "U1",
        userName: "ada",
        fullName: "Ada",
        isBot: false,
        isMe: false,
      },
      attachments: [
        {
          type: "image",
          url: "https://files.test/a.png",
          name: "a.png",
          mimeType: "image/png",
          size: 3,
        },
        { type: "file" },
      ],
    });

    expect(await handler.mirror(thread, message)).toMatchObject({
      created: true,
    });

    const recorded = call.mock.calls.find(
      ([, fn]) => fn === "record_inbound",
    )?.[2];

    expect(recorded?.input).toMatchObject({
      inbox_id: "i1",
      thread_id: "slack:C1:1.2",
      contact: { external_id: "U1", name: "Ada" },
    });

    const self = createTestMessage("1.4", "beep", {
      author: {
        userId: "B1",
        userName: "bot",
        fullName: "Bot",
        isBot: true,
        isMe: true,
      },
    });

    expect(await handler.mirror(thread, self)).toBeNull();

    const otherBot = createTestMessage("1.7", "deploy done", {
      author: {
        userId: "B2",
        userName: "ci",
        fullName: "CI",
        isBot: true,
        isMe: false,
      },
    });

    expect(await handler.mirror(thread, otherBot)).not.toBeNull();

    await state.set("better-supabase:inbox:echo:slack:1.5", true);

    expect(
      await handler.mirror(thread, createTestMessage("1.5", "echo")),
    ).toBeNull();
    await expect(
      handler.mirror(
        { id: "x", adapter: { name: "teams" } },
        createTestMessage("1.6", "hi"),
      ),
    ).rejects.toThrow(/no inbox for adapter "teams"/);
  });

  it("copies files through copyFile", async () => {
    const { transport, call } = fakeTransport({
      record_inbound: {
        conversation_id: "c1",
        message_id: "m1",
        contact_id: "ct1",
        tenant_id: "org",
        created: true,
        duplicate: false,
      },
    });

    const { chat } = chatOf();

    const copyFile = vi
      .fn()
      .mockResolvedValueOnce({ path: "org/a.png" })
      .mockResolvedValueOnce(null);

    const handler = inboundHandler({
      chat,
      inbox: createInbox({ transport }),
      inboxes: { slack: "i1" },
      copyFile,
    });

    await handler.mirror(
      { id: "t", adapter: { name: "slack" } },
      createTestMessage("1", "hi", {
        author: {
          userId: "U1",
          userName: "ada",
          fullName: "",
          isBot: false,
          isMe: false,
          email: "a@x.test",
        },
        attachments: [{ type: "image" }, { type: "file" }],
      }),
    );

    expect(copyFile).toHaveBeenCalledWith(
      { type: "image" },
      { adapter: "slack", threadId: "t" },
    );
    expect(call.mock.calls[0]?.[2].input).toMatchObject({
      contact: { name: "ada", email: "a@x.test" },
      message: { files: [{ path: "org/a.png" }] },
    });
  });
});

describe("importFiles", () => {
  const pendingRow = (id: string, source: Record<string, unknown>) => ({
    id,
    tenant_id: "org",
    conversation_id: "c1",
    message_id: "m1",
    bucket: "attachments",
    object_path: `org/conversation/c1/${id}`,
    name: `${id}.png`,
    mime_type: "image/png",
    source,
  });

  function setup() {
    const { transport, call } = fakeTransport({
      pending_inbox_files: [
        pendingRow("f1", { url: "https://cdn.test/f1.png" }),
        pendingRow("f2", { url: "https://cdn.test/missing.png" }),
        pendingRow("f3", { path: "org/c1/f3.png", bucket: "inbox-files" }),
      ],
      confirm_attachment: { id: "f1", status: "clean" },
      inbox_file_failed: true,
    });

    const handler = inboundHandler({
      chat: chatOf().chat,
      inbox: createInbox({ transport }),
      inboxes: {},
    });

    const calls = (fn: string) =>
      call.mock.calls
        .filter(([, name]) => name === fn)
        .map(([, , args]) => args);

    return { handler, calls };
  }

  it("fetches each source, writes it and confirms the attachment", async () => {
    const fetch = vi.fn(async (url: string) =>
      url.endsWith("missing.png")
        ? new Response(null, { status: 404 })
        : new Response("png"),
    );

    vi.stubGlobal("fetch", fetch);

    try {
      const { handler, calls } = setup();
      const write = vi.fn(async (_file: { id: string }) => undefined);

      expect(await handler.importFiles({ write, limit: 3 })).toEqual({
        processed: 1,
        failed: 2,
      });
      expect(calls("pending_inbox_files")).toEqual([{ max: 3 }]);
      expect(write).toHaveBeenCalledOnce();
      expect(write.mock.calls[0]?.[0]).toMatchObject({
        id: "f1",
        bucket: "attachments",
        path: "org/conversation/c1/f1",
      });
      expect(calls("confirm_attachment")).toEqual([{ id: "f1" }]);
      expect(calls("inbox_file_failed")).toEqual([
        {
          attachment: "f2",
          detail: "https://cdn.test/missing.png answered 404",
        },
        { attachment: "f3", detail: "file f3 has no URL; pass read" },
      ]);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("reads through read and marks a failed write", async () => {
    const { handler, calls } = setup();
    const read = vi.fn(async (_file: unknown) => new Blob(["x"]));

    const write = vi.fn(async (file: { id: string }) => {
      if (file.id === "f2") {
        throw new Error("quota");
      }
    });

    expect(await handler.importFiles({ read, write })).toEqual({
      processed: 2,
      failed: 1,
    });
    expect(calls("pending_inbox_files")).toEqual([{ max: 50 }]);
    expect(read.mock.calls[2]?.[0]).toMatchObject({
      source: { path: "org/c1/f3.png", bucket: "inbox-files" },
    });
    expect(calls("inbox_file_failed")).toEqual([
      { attachment: "f2", detail: "quota" },
    ]);
  });
});

describe("inboundHandler replay options", () => {
  const stored = (body = "{}") => ({
    id: "e1",
    adapter: "whatsapp",
    externalId: null,
    inboxId: null,
    tenant: null,
    headers: {},
    body,
    attempts: 0,
    receivedAt: Temporal.Instant.from(AT),
  });

  function build(options: Record<string, unknown> = {}) {
    const whatsapp = vi.fn(
      async (_request: Request, _options?: unknown) => new Response("ok"),
    );

    const { transport } = fakeTransport({
      set_inbound_event_status: true,
      set_delivery_status: 1,
    });

    const { chat } = chatOf({ whatsapp });

    const handler = inboundHandler({
      chat,
      inbox: createInbox({ transport }),
      inboxes: { whatsapp: "i1" },
      ...options,
    });

    return { whatsapp, handler };
  }

  it("checks for duplicates on the first attempt only by default", async () => {
    const { whatsapp, handler } = build();

    await handler.process({ ...stored(), attempt: 1 });
    await handler.process({ ...stored(), attempt: 2 });
    await handler.process(stored());

    expect(whatsapp.mock.calls[0]?.[1]).not.toHaveProperty("deduplicate");
    expect(whatsapp.mock.calls[1]?.[1]).toMatchObject({ deduplicate: false });
    expect(whatsapp.mock.calls[2]?.[1]).not.toHaveProperty("deduplicate");
  });

  it("follows deduplicate: always and never", async () => {
    const always = build({ deduplicate: "always" });
    const never = build({ deduplicate: "never" });

    await always.handler.process({ ...stored(), attempt: 4 });
    await never.handler.process({ ...stored(), attempt: 1 });

    expect(always.whatsapp.mock.calls[0]?.[1]).not.toHaveProperty(
      "deduplicate",
    );
    expect(never.whatsapp.mock.calls[0]?.[1]).toMatchObject({
      deduplicate: false,
    });
  });

  it("counts the attempt when drain replays a pending event", async () => {
    const whatsapp = vi.fn(
      async (_request: Request, _options?: unknown) => new Response("ok"),
    );

    const { transport } = fakeTransport({
      set_inbound_event_status: true,
      pending_inbound_events: [
        { ...storedEventRow, adapter: "whatsapp", attempts: 2 },
      ],
    });

    const handler = inboundHandler({
      chat: chatOf({ whatsapp }).chat,
      inbox: createInbox({ transport }),
      inboxes: {},
    });

    await handler.drain();

    expect(whatsapp.mock.calls[0]?.[1]).toMatchObject({ deduplicate: false });
  });

  const reply = JSON.stringify({
    object: "whatsapp_business_account",
    entry: [
      {
        changes: [
          {
            value: {
              messages: [
                {
                  from: "3199",
                  id: "wamid.1",
                  type: "interactive",
                  interactive: {
                    type: "button_reply",
                    button_reply: { id: "approve", title: "Approve" },
                  },
                },
              ],
            },
          },
        ],
      },
    ],
  });

  it("feeds button replies to onAction and skips the replay", async () => {
    const onAction = vi.fn();
    const { whatsapp, handler } = build({ onAction });

    await handler.process(stored(reply));

    expect(onAction).toHaveBeenCalledWith(
      expect.objectContaining({ actionId: "approve", from: "3199" }),
      expect.objectContaining({ adapter: "whatsapp" }),
    );
    expect(whatsapp).not.toHaveBeenCalled();
  });

  it("drops a reply that chatActions refuses", async () => {
    const onAction = vi.fn();

    const actions = vi.fn(async () => ({
      allowed: false as const,
      reason: "no",
    }));

    const { handler } = build({ onAction, actions });

    await handler.process(stored(reply));

    expect(actions).toHaveBeenCalledOnce();
    expect(onAction).not.toHaveBeenCalled();
  });
});
