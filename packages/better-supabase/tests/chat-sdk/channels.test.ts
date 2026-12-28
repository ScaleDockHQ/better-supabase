import { describe, expect, it, vi } from "vitest";

import type { CredentialProvider } from "../../src/credentials/index.ts";

import { createInbox } from "../../src/blocks/inbox/index.ts";
import { channelAdapter, maintain, webhook } from "../../src/chat-sdk/index.ts";
import { isProblem } from "../../src/core/problem.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { fakeTransport } from "../blocks/inbox/fixtures.ts";

const ref = { provider: "vault", secret: "slack" };

function provider(inbound?: boolean | "error"): CredentialProvider {
  return {
    apiVersion: 1,
    name: "fake",
    getToken: vi.fn(() => AsyncResult.ok({ token: "xoxb", headers: {} })),
    capabilities: () => ({
      userSubjects: false,
      authorization: false,
      revoke: true,
      inbound: true,
    }),
    revoke: () => AsyncResult.ok(true),
    ...(inbound === undefined
      ? {}
      : {
          verifyInbound: () =>
            inbound === "error"
              ? AsyncResult.err({
                  kind: "network",
                  message: "down",
                  status: 503,
                })
              : AsyncResult.ok(inbound),
        }),
  };
}

const post = (body: string, headers: Record<string, string> = {}) =>
  new Request("https://app.test/hooks/slack", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      cookie: "a=b",
      authorization: "x",
      ...headers,
    },
    body,
  });

describe("channelAdapter", () => {
  it("builds the adapter from the stored token", async () => {
    const getToken = vi.fn(() =>
      AsyncResult.ok({ token: "xoxb", headers: {} }),
    );

    const credentials = { ...provider(), getToken };

    const built = await channelAdapter({
      credentials,
      ref,
      create: (token) => ({ token: token.token }),
    });

    expect(built).toEqual({ token: "xoxb" });
    expect(getToken).toHaveBeenCalledWith(ref, { subject: { type: "app" } });
  });

  it("reads the token again for each call through resolve", async () => {
    let n = 0;

    const getToken = vi.fn(() =>
      AsyncResult.ok({ token: `xoxb-${(n += 1)}`, headers: {} }),
    );

    const built = await channelAdapter({
      credentials: { ...provider(), getToken },
      ref,
      create: (_token, resolve) => ({ botToken: resolve }),
    });

    expect(await built.botToken()).toBe("xoxb-2");
    expect(await built.botToken()).toBe("xoxb-3");
  });
});

describe("webhook", () => {
  const stored = () =>
    fakeTransport({ store_inbound_event: { id: "e1", duplicate: false } });

  it("stores the event without credentials headers and acks", async () => {
    const { transport, call } = stored();
    const after = vi.fn();

    const handle = webhook({
      inbox: createInbox({ transport }),
      adapter: "slack",
      inboxId: "i1",
      tenant: "org",
      externalId: (body) =>
        (JSON.parse(body) as { event_id?: string }).event_id,
      after,
    });

    const response = await handle(
      post('{"event_id":"Ev1"}', { "x-slack-signature": "v0=1" }),
    );

    expect(response.status).toBe(200);
    expect(after).toHaveBeenCalledWith({ id: "e1", duplicate: false });

    const args = call.mock.calls[0]?.[2];

    expect(args).toMatchObject({
      adapter: "slack",
      external_id: "Ev1",
      inbox: "i1",
      tenant: "org",
    });
    expect(Object.keys(args?.headers ?? {})).toEqual([
      "content-type",
      "x-slack-signature",
    ]);
  });

  it("passes challenges through", async () => {
    const { transport, call } = stored();
    const passthroughHandler = vi.fn(async () => new Response("challenge"));

    const handle = webhook({
      inbox: createInbox({ transport }),
      adapter: "slack",
      passthroughHandler,
    });

    expect(
      await (await handle(post('{"type":"url_verification"}'))).text(),
    ).toBe("challenge");

    const bare = webhook({
      inbox: createInbox({ transport }),
      adapter: "whatsapp",
    });

    expect((await bare(new Request("https://app.test/hooks"))).status).toBe(
      404,
    );
    expect(call).not.toHaveBeenCalled();
  });

  it("verifies before storing", async () => {
    const { transport, call } = stored();
    const inbox = createInbox({ transport });

    const status = async (options: Parameters<typeof webhook>[0]) =>
      (await webhook(options)(post("{}"))).status;

    expect(await status({ inbox, adapter: "slack", ref })).toBe(500);
    expect(
      await status({ inbox, adapter: "slack", ref, credentials: provider() }),
    ).toBe(500);
    expect(
      await status({
        inbox,
        adapter: "slack",
        ref,
        credentials: provider(false),
      }),
    ).toBe(401);
    expect(
      await status({
        inbox,
        adapter: "slack",
        ref,
        credentials: provider("error"),
      }),
    ).toBe(401);
    expect(await status({ inbox, adapter: "slack", verify: () => false })).toBe(
      401,
    );
    expect(call).not.toHaveBeenCalled();
    expect(
      await status({
        inbox,
        adapter: "slack",
        ref,
        credentials: provider(true),
      }),
    ).toBe(200);
    expect(
      await status({ inbox, adapter: "slack", verify: async () => true }),
    ).toBe(200);
  });

  it("answers 503 when the store fails", async () => {
    const { transport } = fakeTransport({});

    const handle = webhook({
      inbox: createInbox({ transport }),
      adapter: "slack",
    });

    const response = await handle(post("{}"));

    expect(response.status).toBe(503);
    expect(isProblem(await response.json())).toBe(true);
  });
});

describe("maintain", () => {
  it("wakes, publishes, replays, purges and sweeps", async () => {
    const { transport, call } = fakeTransport({
      wake_snoozed_conversations: 2,
      publish_due_inbox_messages: 3,
      purge_inbound_events: 5,
    });

    const inbox = createInbox({ transport });

    const handler = {
      process: vi.fn(),
      mirror: vi.fn(),
      drain: vi.fn(async () => ({ processed: 1, failed: 0 })),
      importFiles: vi.fn(),
    };

    const state = { purge: vi.fn(async () => 7) };

    expect(
      await maintain({ inbox, handler, state, keepEvents: "1 day" }),
    ).toEqual({
      woken: 2,
      published: 3,
      purgedEvents: 5,
      replayed: { processed: 1, failed: 0 },
      purgedState: 7,
    });
    expect(
      call.mock.calls.find(([, fn]) => fn === "purge_inbound_events")?.[2],
    ).toMatchObject({ older_than: "1 day" });
    expect(await maintain({ inbox })).toEqual({
      woken: 2,
      published: 3,
      purgedEvents: 5,
      replayed: { processed: 0, failed: 0 },
      purgedState: 0,
    });
  });
});
