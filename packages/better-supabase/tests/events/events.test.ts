import { describe, expect, it, vi } from "vitest";

import type { MutationNotice } from "../../src/core/events.ts";
import type { CloudEvent } from "../../src/events/index.ts";

import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { memoryCache } from "../../src/core/cache.ts";
import { createSupabase } from "../../src/core/define.ts";
import { definePlugin } from "../../src/core/plugin.ts";
import {
  forwardMutations,
  fromHttp,
  httpSink,
  toCloudEvents,
  toHttp,
} from "../../src/events/index.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

const fixed = {
  id: () => "evt-1",
  now: () => Temporal.Instant.from("2026-01-01T00:00:00Z"),
  source: "/crm",
};

describe("CloudEvents", () => {
  it("sets dataschema from a URI or per table", () => {
    const notice = {
      table: "customers",
      kind: "insert",
      rows: [{ id: "c1" }],
      context: {},
    } as const;

    expect(
      toCloudEvents(notice, {
        ...fixed,
        dataschema: "https://crm.test/schemas/row.json",
      })[0],
    ).toMatchObject({ dataschema: "https://crm.test/schemas/row.json" });

    const seen: unknown[] = [];

    const [event] = toCloudEvents(notice, {
      ...fixed,
      dataschema: (context) => {
        seen.push(context);

        return context.table === "customers"
          ? `https://crm.test/schemas/${context.table}.json`
          : undefined;
      },
    });

    expect(event?.dataschema).toBe("https://crm.test/schemas/customers.json");
    expect(seen).toEqual([
      { type: "dev.better-supabase.row.created", table: "customers" },
    ]);

    const [none] = toCloudEvents(
      { ...notice, table: "notes" },
      { ...fixed, dataschema: () => undefined },
    );

    expect(none).not.toHaveProperty("dataschema");
    expect(toCloudEvents(notice, fixed)[0]).not.toHaveProperty("dataschema");
  });

  it("builds one event per row", () => {
    const events = toCloudEvents(
      {
        table: "customers",
        kind: "insert",
        rows: [{ id: "c1", name: "Acme" }],
        context: { tenant: "org-1", actor: { id: "u1", kind: "user" } },
      },
      { ...fixed, meta: schema.meta },
    );

    expect(events).toEqual([
      {
        specversion: "1.0",
        id: "evt-1",
        source: "/crm",
        type: "dev.better-supabase.row.created",
        subject: "customers/c1",
        time: "2026-01-01T00:00:00Z",
        datacontenttype: "application/json",
        data: {
          table: "customers",
          row: { id: "c1", name: "Acme" },
          actorId: "u1",
        },
        partitionkey: "org-1",
      },
    ]);

    const custom = toCloudEvents(
      { table: "notes", kind: "delete", rows: [{}], context: {} },
      { ...fixed, typePrefix: "com.acme" },
    );

    expect(custom[0]).toMatchObject({ type: "com.acme.row.deleted" });
    expect(custom[0]).not.toHaveProperty("subject");
  });

  it("forwards mutations to a sink", async () => {
    const betterSupabase = createSupabase(schema);
    const sent: CloudEvent[][] = [];

    const stop = forwardMutations(
      betterSupabase,
      { send: (events) => void sent.push([...events]) },
      { ...fixed, filter: (n) => n.table === "customers" },
    );

    const { client } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c9", organization_id: "o1", name: "N" }],
    }));

    const db = betterSupabase.connect(client);
    await db.customers.create({ organizationId: "o1", name: "N" }).orThrow();
    await db.notes.create({
      customerId: "c9",
      body: "x",
      kind: "call",
    } as never);
    stop();
    await db.customers.create({ organizationId: "o1", name: "M" }).orThrow();

    expect(sent).toHaveLength(1);
    expect(sent[0]?.[0]).toMatchObject({
      subject: "customers/c9",
      data: { table: "customers", row: { id: "c9" } },
    });
  });

  it("tracks sends in flight until they settle, failed ones too", async () => {
    const betterSupabase = createSupabase(schema);
    let release: () => void = () => undefined;

    const late = new Promise<void>((resolve) => {
      release = resolve;
    });

    const delivered: string[] = [];
    const failures: unknown[] = [];
    forwardMutations(
      betterSupabase,
      {
        send: async (events) => {
          await late;

          if (events[0]?.subject === "customers/c2") {
            throw new Error("down");
          }

          delivered.push(String(events[0]?.subject));
        },
      },
      { ...fixed, onError: (error) => failures.push(error) },
    );
    let id = 0;

    const { client } = capturingClient(() => ({
      status: 201,
      body: [{ id: `c${String((id += 1))}`, organization_id: "o1", name: "N" }],
    }));

    const db = betterSupabase.connect(client);
    await db.customers.create({ organizationId: "o1", name: "N" }).orThrow();
    await db.customers.create({ organizationId: "o1", name: "N" }).orThrow();

    expect(betterSupabase.events.pending).toBe(true);

    let flushed = false;

    const flush = betterSupabase.events.settled().then(() => {
      flushed = true;

      return true;
    });

    await Promise.resolve();

    expect(flushed).toBe(false);

    release();
    await flush;

    expect(delivered).toEqual(["customers/c1"]);
    expect(failures).toEqual([new Error("down")]);
    expect(betterSupabase.events.pending).toBe(false);
  });

  it("reports soft deletes by key with the resolved tenant", async () => {
    const betterSupabase = createSupabase(schema)
      .use(trashExtension())
      .use(membershipsExtension());

    const sent: CloudEvent[] = [];
    forwardMutations(
      betterSupabase,
      { send: (events) => void sent.push(...events) },
      fixed,
    );
    const cache = memoryCache();
    betterSupabase.cache(cache);
    const notices: MutationNotice[] = [];
    betterSupabase.events.on("mutation", (notice) => notices.push(notice));

    const { client } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    await betterSupabase
      .connect(client, { claims: { tenant_id: "org-1" } })
      .customers.delete("c1")
      .orThrow();

    expect(notices[0]).toMatchObject({
      kind: "update",
      intent: "softDelete",
      rows: [],
      keys: [{ id: "c1" }],
      tenant: "org-1",
    });
    expect(sent[0]).toMatchObject({
      type: "dev.better-supabase.row.softdeleted",
      subject: "customers/c1",
      partitionkey: "org-1",
    });
    expect(cache.invalidated[0]).toMatchObject({
      table: "customers",
      ids: ["c1"],
      tenant: "org-1",
    });
  });

  it("reports the intent the rewriting plugin sets, not one core guesses", async () => {
    const archiving = (intent?: "softDelete") =>
      definePlugin({
        name: "archiving",
        beforeMutation: (op) =>
          op.kind === "delete"
            ? {
                kind: "update",
                table: op.table,
                set: { name: "archived" },
                where: op.where,
                returning: undefined,
                ...(intent ? { intent } : {}),
              }
            : op,
      });

    const intents = async (plugin: ReturnType<typeof archiving>) => {
      const betterSupabase = createSupabase(schema).use(plugin);
      const notices: MutationNotice[] = [];
      betterSupabase.events.on("mutation", (notice) => notices.push(notice));

      const { client } = capturingClient(() => ({
        status: 204,
        headers: { "content-range": "*/1" },
      }));

      await betterSupabase.connect(client).tags.delete("t1").orThrow();

      return notices.map((notice) => [notice.kind, notice.intent]);
    };

    expect(await intents(archiving())).toEqual([["update", "update"]]);
    expect(await intents(archiving("softDelete"))).toEqual([
      ["update", "softDelete"],
    ]);
  });

  it("hands hooks and listeners a copy of the rows", async () => {
    const tamper = definePlugin({
      name: "tamper",
      afterMutation(event) {
        (event.rows[0] as Record<string, unknown>)["name"] = "changed";
      },
    });

    const betterSupabase = createSupabase(schema).use(tamper);
    betterSupabase.events.on("mutation", (notice) => {
      (notice.rows[0] as Record<string, unknown>)["id"] = "other";
    });

    const { client } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c1", name: "Acme", metadata: { tier: "pro" } }],
    }));

    const row = await betterSupabase
      .connect(client)
      .customers.create({ organizationId: "o1", name: "Acme" })
      .orThrow();

    expect(row).toMatchObject({ id: "c1", name: "Acme" });
  });

  it("reports sink failures without failing the mutation", async () => {
    const betterSupabase = createSupabase(schema);
    const onError = vi.fn();
    forwardMutations(
      betterSupabase,
      { send: () => Promise.reject(new Error("down")) },
      { ...fixed, onError },
    );

    const { client } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c1" }],
    }));

    await betterSupabase
      .connect(client)
      .customers.create({ organizationId: "o1", name: "N" })
      .orThrow();
    await vi.waitFor(() => {
      expect(onError).toHaveBeenCalledOnce();
    });
  });

  it("rejects a request that isn't a CloudEvent", async () => {
    const post = (contentType: string | undefined, body: string) =>
      fromHttp(
        new Request("http://x", {
          method: "POST",
          headers: {
            ...(contentType ? { "content-type": contentType } : {}),
            "ce-specversion": "1.0",
          },
          body,
        }),
      );

    await expect(
      post("application/cloudevents-batch+json", '[{"id":1}]'),
    ).rejects.toThrow("Invalid CloudEvents batch");
    await expect(
      post("application/cloudevents-batch+json", "{}"),
    ).rejects.toThrow("Invalid CloudEvents batch");
    await expect(post("application/cloudevents+json", "null")).rejects.toThrow(
      "Invalid CloudEvent",
    );
    await expect(post("text/plain", "hello")).rejects.toThrow(
      "Request is not a CloudEvent",
    );
    await expect(post(undefined, "")).rejects.toThrow(
      "Request is not a CloudEvent",
    );
  });

  it("reads a binary event with text data", async () => {
    const [event] = await fromHttp(
      new Request("http://x", {
        method: "POST",
        headers: {
          "content-type": "text/plain",
          "ce-specversion": "1.0",
          "ce-id": "1",
          "ce-source": "/s",
          "ce-type": "t",
        },
        body: "hello",
      }),
    );

    expect(event).toMatchObject({
      data: "hello",
      datacontenttype: "text/plain",
    });
  });

  it("round-trips the HTTP binding in every mode", async () => {
    const event: CloudEvent = {
      specversion: "1.0",
      id: "1",
      source: "/s",
      type: "t",
      subject: "a b",
      data: { x: 1 },
      datacontenttype: "application/json",
    };

    for (const mode of ["structured", "binary", "batch"] as const) {
      const [message] = toHttp([event], mode);

      const parsed = await fromHttp(
        new Request("http://x", {
          method: "POST",
          headers: message!.headers,
          body: message!.body,
        }),
      );

      expect(parsed).toEqual([event]);
    }

    expect(toHttp([event], "binary")[0]?.headers).toMatchObject({
      "ce-id": "1",
      "ce-subject": "a b",
      "content-type": "application/json",
    });
  });

  it("writes bigint row values as decimal strings in every mode", () => {
    const event: CloudEvent = {
      specversion: "1.0",
      id: "1",
      source: "/s",
      type: "t",
      data: { table: "ledger", row: { id: 9_007_199_254_740_993n } },
      datacontenttype: "application/json",
    };

    for (const mode of ["structured", "binary", "batch"] as const) {
      const [message] = toHttp([event], mode);

      expect(message?.body).toContain('"id":"9007199254740993"');
    }
  });

  it("posts batches over HTTP", async () => {
    const fetch = vi.fn(
      async (_url: string | URL | Request, _init?: RequestInit) =>
        new Response(null, { status: 202 }),
    );

    await httpSink("http://sink", {
      fetch,
      headers: { authorization: "Bearer t" },
    }).send([{ specversion: "1.0", id: "1", source: "/s", type: "t" }]);

    expect(fetch.mock.calls[0]?.[1]).toMatchObject({
      method: "POST",
      headers: {
        authorization: "Bearer t",
        "content-type": "application/cloudevents-batch+json",
      },
    });

    const failing = httpSink("http://sink", {
      fetch: async () => new Response(null, { status: 500 }),
    });

    await expect(
      failing.send([{ specversion: "1.0", id: "1", source: "/s", type: "t" }]),
    ).rejects.toThrow("Event sink responded 500");
  });

  it("aborts a request that outlives timeoutMs", async () => {
    const hanging = httpSink("http://sink", {
      timeoutMs: 10,
      fetch: async (_url, init) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () => {
            reject(init.signal?.reason);
          });
        }),
    });

    await expect(
      hanging.send([{ specversion: "1.0", id: "1", source: "/s", type: "t" }]),
    ).rejects.toThrow(/timed out|aborted/i);
  });
});
