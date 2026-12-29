import type { RawMessage } from "chat";

import {
  createMockAdapter,
  createMockState,
  createTestMessage,
} from "@chat-adapter/tests";
import { describe, expect, it, vi } from "vitest";

import type {
  ChatInboundEvent,
  ChatLike,
  ChatWebhookEvent,
  MirrorThread,
} from "../../src/chat-sdk/index.ts";

import {
  chatEventOf,
  chatWebhookPipeline,
  deliver,
  inboxTurnStore,
  withThreadLease,
} from "../../src/chat-sdk/index.ts";
import { turnInbox } from "./turn-inbox.ts";

const THREAD = "whatsapp:+3100:+3199";

/** One WhatsApp delivery with one message, as Meta posts it. */
const delivery = (id = "wamid.in1", text = "When do you open?"): string =>
  JSON.stringify({
    entry: [
      {
        changes: [
          { value: { messages: [{ id, from: "3199", text: { body: text } }] } },
        ],
      },
    ],
  });

interface WhatsappBody {
  readonly entry: readonly {
    readonly changes: readonly {
      readonly value: {
        readonly messages: readonly {
          readonly id: string;
          readonly text: { readonly body: string };
        }[];
      };
    }[];
  }[];
}

const request = (body: string): Request =>
  new Request("https://app.test/hooks/whatsapp", { method: "POST", body });

/**
 * The webhook split, the turn store, the lease and the outbound job of one
 * WhatsApp inbox, wired as an app wires them. The Chat instance is a stand-in
 * that hands each message of a replayed body to the handler, as Chat SDK does
 * with its duplicate check off.
 */
function setup(
  options: {
    /** The bot's answer to a message; a throw is a crash of the turn. */
    readonly model?: (text: string) => Promise<string>;
    readonly post?: (threadId: string) => Promise<RawMessage>;
    readonly beforeRecord?: (args: { readonly status: string }) => void;
  } = {},
) {
  const fake = turnInbox(
    options.beforeRecord === undefined
      ? {}
      : { beforeRecord: options.beforeRecord },
  );

  const state = Object.assign(createMockState(), { keyPrefix: "chat-sdk" });
  let answers = 0;

  const model = vi.fn(
    options.model ??
      (async () => {
        answers += 1;

        return `We open at nine. (answer ${answers})`;
      }),
  );

  const postMessage = vi.fn(
    options.post ??
      (async (threadId: string) => ({ id: "wamid.out1", threadId, raw: {} })),
  );

  const whatsapp = createMockAdapter("whatsapp", { postMessage });

  // WhatsApp cannot edit a sent message, so the first post of an answer stays.
  const store = inboxTurnStore({ inbox: fake.inbox, edit: false });

  const answer = async (
    thread: MirrorThread,
    message: ReturnType<typeof createTestMessage>,
  ): Promise<void> => {
    await withThreadLease(
      thread.id,
      { state, waitMs: 2000, pollMs: 1 },
      async () => {
        const stored = await pipeline.handler.mirror(thread, message);

        if (stored === null) {
          return;
        }

        // The answer's id comes from the stored message, so every replay of
        // the delivery saves under the same id. A duplicate is answered too:
        // the attempt before it may have died before its save.
        const id = `reply:${stored.messageId}`;
        const turn = { threadId: stored.conversationId, streamId: id };

        if (!(await store.claim(turn)).claimed) {
          return;
        }

        try {
          await store.save({
            threadId: stored.conversationId,
            message: {
              id,
              role: "assistant",
              parts: [{ type: "text", text: await model(message.text) }],
            },
            parentId: stored.messageId,
            status: "complete",
          });
        } finally {
          await store.release({ ...turn, status: "completed" });
        }
      },
    );
  };

  const chat: ChatLike = {
    webhooks: {
      whatsapp: async (replayed, handlerOptions) => {
        // SAFETY: the test posts bodies of this shape only.
        const body = (await replayed.json()) as WhatsappBody;

        for (const entry of body.entry) {
          for (const change of entry.changes) {
            for (const message of change.value.messages) {
              handlerOptions?.waitUntil?.(
                answer(
                  { id: THREAD, adapter: { name: "whatsapp" } },
                  createTestMessage(message.id, message.text.body, {
                    threadId: THREAD,
                  }),
                ),
              );
            }
          }
        }

        return new Response("ok");
      },
    },
    getAdapter: (name) => (name === "whatsapp" ? whatsapp : undefined),
    getState: () => state,
  };

  const receiveState = Object.assign(createMockState(), {
    keyPrefix: "chat-sdk:receive",
  });

  const kept = new Map<string, ChatWebhookEvent>();
  const queued: ChatInboundEvent[] = [];

  const pipeline = chatWebhookPipeline({
    chat,
    receiveChat: {
      webhooks: { whatsapp: async () => new Response("ok") },
      getAdapter: () => undefined,
      getState: () => receiveState,
    },
    adapter: "whatsapp",
    inbox: fake.inbox,
    inboxes: { whatsapp: "i1" },
    sink: {
      store: async (event: ChatWebhookEvent) => {
        const duplicate = kept.has(event.id);

        if (!duplicate) {
          kept.set(event.id, event);

          const replayable = chatEventOf(event);

          if (replayable !== null) {
            queued.push(replayable);
          }
        }

        return { ok: true, data: { id: event.id, duplicate } };
      },
    },
  });

  const send = deliver({ chat, inbox: fake.inbox });

  return {
    ...fake,
    pipeline,
    queued,
    model,
    postMessage,
    /** Runs every outbound job the inbox queued, each `times` over. */
    sendAll: async (times = 1): Promise<void> => {
      for (const job of fake.jobs) {
        for (let run = 0; run < times; run += 1) {
          await send(job);
        }
      }
    },
    send,
  };
}

describe("a replayed WhatsApp delivery", () => {
  it("stores one message and sends one reply when every job runs twice", async () => {
    const app = setup();
    const body = delivery();

    // Meta repeats a delivery it got no answer for in time.
    expect((await app.pipeline.receive(request(body))).status).toBe(200);
    expect((await app.pipeline.receive(request(body))).status).toBe(200);
    expect(app.queued).toHaveLength(1);

    const [event] = app.queued;

    // The queue delivers at least once: the inbound job runs twice.
    await app.pipeline.process({ ...event!, attempt: 1 });
    await app.pipeline.process({ ...event!, attempt: 2 });

    expect(app.inbound()).toMatchObject([
      { externalId: "wamid.in1", body: "When do you open?" },
    ]);
    expect(app.outbound()).toMatchObject([
      { externalId: "turn:reply:in1", body: "We open at nine. (answer 1)" },
    ]);
    expect(app.jobs).toHaveLength(1);
    expect(app.active()).toBeNull();

    // And so does the outbound job.
    await app.sendAll(2);

    expect(app.postMessage).toHaveBeenCalledExactlyOnceWith(
      THREAD,
      expect.anything(),
    );
    expect(app.outbound()[0]?.delivery).toEqual({
      channel: "whatsapp",
      status: "sent",
      external_id: "wamid.out1",
    });
  });

  it("stores one message and sends one reply when two workers replay it at once", async () => {
    const app = setup();

    await app.pipeline.receive(request(delivery()));

    const [event] = app.queued;

    await Promise.all([
      app.pipeline.process({ ...event!, attempt: 1 }),
      app.pipeline.process({ ...event!, attempt: 1 }),
    ]);

    await Promise.all([app.sendAll(), app.sendAll()]);

    expect(app.inbound()).toHaveLength(1);
    expect(app.outbound()).toHaveLength(1);
    expect(app.postMessage).toHaveBeenCalledOnce();
  });

  it("answers on the replay when the first attempt died before it saved the answer", async () => {
    let calls = 0;

    const app = setup({
      model: async () => {
        calls += 1;

        if (calls === 1) {
          throw new Error("the worker was killed");
        }

        return "We open at nine.";
      },
    });

    await app.pipeline.receive(request(delivery()));

    const [event] = app.queued;

    await expect(
      app.pipeline.process({ ...event!, attempt: 1 }),
    ).rejects.toThrow("the worker was killed");

    expect(app.inbound()).toHaveLength(1);
    expect(app.outbound()).toEqual([]);
    expect(app.active()).toBeNull();

    await app.pipeline.process({ ...event!, attempt: 2 });
    await app.sendAll();

    expect(app.inbound()).toHaveLength(1);
    expect(app.outbound().map((message) => message.body)).toEqual([
      "We open at nine.",
    ]);
    expect(app.postMessage).toHaveBeenCalledOnce();
  });

  it("sends once when the job dies between the send and the record of its result", async () => {
    let records = 0;

    const app = setup({
      beforeRecord: ({ status }) => {
        records += 1;

        if (status === "sent" && records === 1) {
          throw new Error("the connection to the database dropped");
        }
      },
    });

    await app.pipeline.receive(request(delivery()));
    await app.pipeline.process({ ...app.queued[0]!, attempt: 1 });

    const [job] = app.jobs;

    await expect(app.send(job!)).rejects.toThrow(
      "the connection to the database dropped",
    );

    expect(app.postMessage).toHaveBeenCalledOnce();
    expect(app.outbound()[0]?.delivery).toBeNull();

    // The retry finds the accepted post in the Chat state and records it.
    await app.send(job!);
    await app.send(job!);

    expect(app.postMessage).toHaveBeenCalledOnce();
    expect(app.outbound()).toHaveLength(1);
    expect(app.outbound()[0]?.delivery).toEqual({
      channel: "whatsapp",
      status: "sent",
      external_id: "wamid.out1",
    });
  });

  // The one case without a guarantee: WhatsApp takes no idempotency key, so a
  // post whose answer never reaches the worker looks like a post that failed.
  // The same holds for a worker that dies after the platform answered and
  // before the Chat state remembered the post.
  it("sends a second time when the platform accepted a post and its answer was lost", async () => {
    let sent = 0;

    const app = setup({
      post: async (threadId) => {
        sent += 1;

        if (sent === 1) {
          throw new Error("the socket closed before the response");
        }

        return { id: `wamid.out${sent}`, threadId, raw: {} };
      },
    });

    await app.pipeline.receive(request(delivery()));
    await app.pipeline.process({ ...app.queued[0]!, attempt: 1 });

    const [job] = app.jobs;

    await expect(app.send(job!)).rejects.toThrow(
      "the socket closed before the response",
    );

    expect(app.outbound()[0]?.delivery).toMatchObject({ status: "failed" });

    await app.send(job!);

    expect(sent).toBe(2);
    expect(app.inbound()).toHaveLength(1);
    expect(app.outbound()).toHaveLength(1);
    expect(app.outbound()[0]?.delivery).toMatchObject({
      status: "sent",
      external_id: "wamid.out2",
    });
  });
});
