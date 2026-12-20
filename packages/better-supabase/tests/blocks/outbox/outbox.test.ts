import { describe, expect, it } from "vitest";

import type {
  OutboxEvent,
  OutboxOptions,
} from "../../../src/blocks/outbox/outbox.ts";
import type { CloudEvent } from "../../../src/events/index.ts";
import type { SqlClient } from "../../../src/postgres/executor.ts";

import {
  createOutbox,
  outboxCloudEvent,
} from "../../../src/blocks/outbox/outbox.ts";
import { sqlTransport } from "../../../src/core/block-transport.ts";

interface Call {
  readonly fn: string;
  readonly args: unknown[];
}

function row(position: number, type = "organization.created") {
  return {
    position,
    id: position,
    type,
    payload: { n: position },
    source: "better-supabase/blocks/organizations",
    subject: `organizations/${String(position)}`,
    tenant: "t1",
    key: null,
    actor_id: "u1",
    created_at: "2026-01-01T00:00:00Z",
  };
}

function fakeSql(replies: Record<string, unknown[]>): {
  sql: SqlClient;
  calls: Call[];
} {
  const calls: Call[] = [];

  const sql: SqlClient = {
    async queryRaw<T>(text: string, params: unknown[] = []): Promise<T[]> {
      const fn = /\."([a-z_]+)"\(/.exec(text)?.[1] ?? "";
      calls.push({ fn, args: params });
      const queue = replies[fn];
      const value = queue && queue.length > 0 ? queue.shift() : null;

      if (value instanceof Error) {
        throw value;
      }

      return [{ value }] as T[];
    },
  };

  return { sql, calls };
}

const OPTIONS = { source: "https://crm.example.com" };

describe("createOutbox", () => {
  it("emits with the module's argument order", async () => {
    const { sql, calls } = fakeSql({
      emit_event: ["0199a7c4-0000-7000-8000-000000000007"],
    });

    const outbox = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
      schema: "app",
    });

    const result = await outbox.emit({
      type: "invoice.paid",
      payload: { id: 1 },
      tenant: "t1",
      key: "inv-1",
    });

    expect(result).toMatchObject({
      ok: true,
      data: "0199a7c4-0000-7000-8000-000000000007",
    });
    expect(calls[0]).toEqual({
      fn: "emit_event",
      args: ["invoice.paid", '{"id":1}', null, "t1", "inv-1", null, null, null],
    });
  });

  it("calls the functions with named arguments over a transport", async () => {
    const calls: { schema: string; fn: string; args: unknown }[] = [];

    const replies: Record<string, unknown[]> = {
      emit_event: ["e1"],
      outbox_claim: [[row(1)]],
      outbox_ack: [true],
    };

    const outbox = createOutbox({
      transport: {
        call: async (schema, fn, args) => {
          calls.push({ schema, fn, args });

          return replies[fn]?.shift() ?? null;
        },
      },
      ...OPTIONS,
      schema: "events",
    });

    expect(
      (await outbox.emit({ type: "invoice.paid", payload: { id: 1 } })).data,
    ).toBe("e1");
    expect(calls[0]).toEqual({
      schema: "events",
      fn: "emit_event",
      args: {
        event_type: "invoice.paid",
        payload: { id: 1 },
        subject: null,
        tenant: null,
        key: null,
        source: null,
        traceparent: null,
        tracestate: null,
      },
    });

    const seen: string[] = [];

    expect(
      await outbox.consume({
        consumer: "search",
        handler: (events) => {
          seen.push(...events.map((event) => event.type));
        },
        owner: "w1",
      }),
    ).toEqual({ delivered: 1 });
    expect(seen).toEqual(["organization.created"]);
    expect(calls.slice(1).map((call) => call.args)).toEqual([
      { consumer: "search", owner: "w1", max_events: 100, lease: "1 minute" },
      { consumer: "search", owner: "w1", upto: 1 },
    ]);
  });

  it("registers a consumer and maps database errors", async () => {
    const failure = Object.assign(new Error("Unknown"), {
      code: "P0002",
      hint: "OUTBOX_UNKNOWN_CONSUMER",
    });

    const { sql, calls } = fakeSql({
      outbox_register: [0],
      outbox_unregister: [true],
      purge_outbox: [failure, 3],
    });

    const outbox = createOutbox({ transport: sqlTransport(sql), ...OPTIONS });

    expect(
      await outbox.register({
        consumer: "billing",
        types: ["invoice.*"],
        fromStart: true,
      }),
    ).toMatchObject({ ok: true, data: 0 });
    expect(calls[0]!.args).toEqual(["billing", ["invoice.*"], true]);

    const purged = await outbox.purge({ olderThan: "7 days" });

    expect(purged.ok).toBe(false);
    expect(purged.error).toMatchObject({ hint: "OUTBOX_UNKNOWN_CONSUMER" });
    expect((await outbox.purge({ batch: 500 })).data).toBe(3);
    expect(calls.at(-1)).toEqual({
      fn: "purge_outbox",
      args: [null, 500, null],
    });
    expect((await outbox.unregister("billing")).data).toBe(true);
  });

  it("relays batches as CloudEvents and moves the cursor", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(1), row(2)], [row(3)]],
      outbox_ack: [true, true],
    });

    const sent: CloudEvent[] = [];

    const outbox = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
      typePrefix: "com.crm",
    });

    const result = await outbox.relay({
      consumer: "crm",
      sink: { send: (events) => void sent.push(...events) },
      batch: 2,
      owner: "w1",
    });

    expect(result).toEqual({ delivered: 3 });
    expect(sent.map((event) => event.id)).toEqual(["1", "2", "3"]);
    expect(sent[0]).toMatchObject({
      type: "com.crm.organization.created",
      source: "https://crm.example.com",
      subject: "organizations/1",
      partitionkey: "t1",
      producer: "better-supabase/blocks/organizations",
      data: { n: 1 },
    });
    expect(
      calls.filter((call) => call.fn === "outbox_ack").map((call) => call.args),
    ).toEqual([
      ["crm", "w1", 2],
      ["crm", "w1", 3],
    ]);
  });

  it("hands consume handlers the rows with the actor", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(1)], [row(2)]],
      outbox_ack: [true, true, true],
    });

    const seen: OutboxEvent[] = [];
    const outbox = createOutbox({ transport: sqlTransport(sql), ...OPTIONS });

    const result = await outbox.consume({
      consumer: "search",
      handler: async (events) => {
        seen.push(...events);
      },
      owner: "w1",
    });

    expect(result).toEqual({ delivered: 1 });
    expect(seen[0]).toMatchObject({
      position: 1,
      type: "organization.created",
      actorId: "u1",
      tenant: "t1",
    });
    expect(calls.find((call) => call.fn === "outbox_ack")!.args).toEqual([
      "search",
      "w1",
      1,
    ]);

    const failed = await outbox.consume({
      consumer: "search",
      handler: () => {
        throw new Error("index down");
      },
      owner: "w1",
    });

    expect(failed.error?.message).toContain("index down");
  });

  it("records a failed attempt instead of acknowledging when the sink throws", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(1), row(2)]],
      outbox_fail: ["retrying"],
    });

    const outbox = createOutbox({ transport: sqlTransport(sql), ...OPTIONS });

    const result = await outbox.relay({
      consumer: "crm",
      sink: {
        send: () => {
          throw new Error("receiver down");
        },
      },
      owner: "w1",
    });

    expect(result.delivered).toBe(0);
    expect(result.error?.message).toContain("receiver down");
    expect(result.deadLettered).toBeUndefined();
    expect(calls.map((call) => call.fn)).not.toContain("outbox_ack");
    expect(calls.at(-1)).toEqual({
      fn: "outbox_fail",
      args: ["crm", "w1", 1, "receiver down", 10, "10 minutes"],
    });
  });

  it("records a failed attempt when a consume handler returns a failed Result", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(1), row(2)]],
      outbox_fail: ["retrying"],
    });

    const result = await createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).consume({
      consumer: "billing-seats",
      handler: () => ({
        ok: false,
        error: { kind: "conflict", message: "Seat count changed" },
      }),
      owner: "w1",
    });

    expect(result.delivered).toBe(0);
    expect(result.error).toMatchObject({
      kind: "conflict",
      message: "Seat count changed",
    });
    expect(calls.map((call) => call.fn)).not.toContain("outbox_ack");
    expect(calls.at(-1)?.fn).toBe("outbox_fail");
  });

  it("records a failed attempt when the failed Result carries a plain error", async () => {
    const { sql } = fakeSql({
      outbox_claim: [[row(1)]],
      outbox_fail: ["retrying"],
    });

    const result = await createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).consume({
      consumer: "billing-seats",
      handler: () => ({ ok: false, error: "offline" }),
      owner: "w1",
    });

    expect(result.delivered).toBe(0);
    expect(result.error?.message).toContain("offline");
  });

  it("names the one claimed event so it can go to the dead letters", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(7)]],
      outbox_fail: ["dead"],
    });

    const result = await createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).consume({
      consumer: "billing-seats",
      handler: () => {
        throw new Error("No such customer");
      },
      owner: "w1",
      maxAttempts: 3,
      maxBackoff: "1 minute",
    });

    expect(result).toMatchObject({ delivered: 0, deadLettered: 1 });
    expect(calls.at(-1)).toEqual({
      fn: "outbox_fail",
      args: ["billing-seats", "w1", 7, "No such customer", 3, "1 minute"],
    });
  });

  it("lists dead letters and purges past idle consumers", async () => {
    const { sql, calls } = fakeSql({
      outbox_dead_letters: [
        [
          {
            consumer: "crm",
            position: 7,
            event: row(7),
            attempts: 10,
            error: "boom",
            dead_at: "2026-01-02T00:00:00Z",
          },
          { consumer: "crm", event: { bad: 1 } },
          null,
        ],
      ],
      purge_outbox: [4],
    });

    const outbox = createOutbox({ transport: sqlTransport(sql), ...OPTIONS });
    const letters = await outbox.deadLetters({ consumer: "crm" });

    expect(letters.data).toHaveLength(1);
    expect(letters.data?.[0]).toMatchObject({
      consumer: "crm",
      attempts: 10,
      error: "boom",
      event: { position: 7, type: "organization.created" },
    });
    expect(letters.data?.[0]?.deadAt.toString()).toBe("2026-01-02T00:00:00Z");
    expect(calls[0]).toEqual({ fn: "outbox_dead_letters", args: ["crm", 100] });
    expect(
      (
        await outbox.purge({
          olderThan: "7 days",
          batch: 100,
          ignoreIdle: "30 days",
        })
      ).data,
    ).toBe(4);
    expect(calls.at(-1)).toEqual({
      fn: "purge_outbox",
      args: ["7 days", 100, "30 days"],
    });
  });

  it("returns the claim error", async () => {
    const { sql } = fakeSql({
      outbox_claim: [
        Object.assign(new Error("gone"), {
          code: "P0002",
          hint: "OUTBOX_UNKNOWN_CONSUMER",
        }),
      ],
    });

    const result = await createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).relay({ consumer: "crm", sink: { send: () => undefined } });

    expect(result.error).toMatchObject({ hint: "OUTBOX_UNKNOWN_CONSUMER" });
  });

  it("reads history", async () => {
    const { sql, calls } = fakeSql({ outbox_history: [[row(4), { bad: 1 }]] });

    const result = await createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).history({ subject: "organizations/4" });

    expect(result.data?.map((event) => event.position)).toEqual([4]);
    expect(result.data?.[0]?.createdAt.toString()).toBe("2026-01-01T00:00:00Z");
    expect(calls[0]!.args).toEqual(["organizations/4", null, 0, 100]);
  });

  it("builds a CloudEvent without optional fields", () => {
    const event = outboxCloudEvent(
      {
        position: 1,
        id: "1",
        type: "x",
        payload: null,
        source: null,
        subject: null,
        tenant: null,
        key: null,
        actorId: null,
        createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
        schemaVersion: 1,
        correlationId: "1",
      },
      OPTIONS,
    );

    expect(Object.keys(event).toSorted()).toEqual([
      "correlationid",
      "data",
      "datacontenttype",
      "id",
      "source",
      "specversion",
      "time",
      "type",
    ]);
    expect(event.type).toBe("dev.better-supabase.x");
    expect(event.data).toBeNull();
  });

  it("keeps the payload as it is and sends no actor", () => {
    const base = {
      position: 1,
      id: "1",
      type: "x",
      source: null,
      subject: null,
      tenant: null,
      key: null,
      actorId: "u1",
      createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      schemaVersion: 1,
      correlationId: "1",
    };

    const event = outboxCloudEvent({ ...base, payload: { n: 1 } }, OPTIONS);

    expect(event.data).toEqual({ n: 1 });
    expect(event).not.toHaveProperty("actorid");
  });

  it("carries the emitting request's trace context as the distributed tracing extension", () => {
    const traceparent =
      "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";

    const event = outboxCloudEvent(
      {
        position: 1,
        id: "1",
        type: "x",
        payload: null,
        source: null,
        subject: null,
        tenant: null,
        key: null,
        actorId: null,
        createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
        schemaVersion: 1,
        correlationId: "1",
        traceparent,
        tracestate: "congo=t61rcWkgMzE",
      },
      OPTIONS,
    );

    expect(event).toMatchObject({
      traceparent,
      tracestate: "congo=t61rcWkgMzE",
    });
  });
});

describe("the outbox envelope", () => {
  const ROW = {
    position: 4,
    id: "e4",
    type: "order.created",
    payload: { orderId: "o1" },
    tenant: "t1",
    created_at: "2026-01-01T00:00:00Z",
  };

  async function relayed(
    row: Record<string, unknown>,
    options: Partial<OutboxOptions> = {},
  ): Promise<CloudEvent> {
    const sent: CloudEvent[] = [];

    const { sql } = fakeSql({
      outbox_claim: [[{ ...ROW, ...row }], []],
      outbox_ack: [true],
    });

    const result = await createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
      ...options,
    }).relay({
      consumer: "crm",
      sink: { send: (events) => void sent.push(...events) },
    });

    expect(result).toMatchObject({ delivered: 1 });

    return sent[0]!;
  }

  it("relays a row stored before the envelope columns as the start of its chain", async () => {
    const event = await relayed({});

    expect(event).toMatchObject({
      id: "e4",
      partitionkey: "t1",
      correlationid: "e4",
    });
    expect(event).not.toHaveProperty("causationid");
    expect(event).not.toHaveProperty("dataschema");
  });

  it("relays the cause, the chain and the schema of an event", async () => {
    const event = await relayed(
      { schema_version: 2, causation_id: "e1", correlation_id: "c1" },
      {
        dataschema: ({ type, schemaVersion }) =>
          `https://acme.test/${type}.v${String(schemaVersion)}.json`,
      },
    );

    expect(event).toMatchObject({
      causationid: "e1",
      correlationid: "c1",
      dataschema: "https://acme.test/order.created.v2.json",
    });
  });

  it("emits with a schema version, a cause and a chain", async () => {
    const { sql, calls } = fakeSql({ emit_event: ["e1"] });

    await createOutbox({ transport: sqlTransport(sql), ...OPTIONS }).emit({
      type: "invoice.paid",
      schemaVersion: 2,
      causationId: "e0",
      correlationId: "c0",
    });

    expect(calls[0]?.args.slice(-3)).toEqual([2, "e0", "c0"]);
  });
});

describe("relayRoute", () => {
  const request = (method = "GET", secret = "s") =>
    new Request("https://app.test/api/outbox", {
      method,
      headers: { authorization: `Bearer ${secret}` },
    });

  it("needs a secret", () => {
    const { sql } = fakeSql({});

    expect(() =>
      createOutbox({ transport: sqlTransport(sql), ...OPTIONS }).relayRoute({
        secret: undefined,
        consumers: {},
      }),
    ).toThrow(/secret/);
  });

  it("checks the method and the bearer secret", async () => {
    const { sql } = fakeSql({});

    const route = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).relayRoute({ secret: "s", consumers: {} });

    expect((await route(request("PUT"))).status).toBe(405);
    expect((await route(request("GET", "wrong"))).status).toBe(401);
  });

  it("relays each consumer and reports sink errors", async () => {
    const { sql } = fakeSql({
      outbox_claim: [[row(1)], [row(3)], [row(2)]],
      outbox_ack: [true, true, true],
    });

    const errors: string[] = [];
    const actors: (string | null)[] = [];

    const route = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
    }).relayRoute({
      secret: "s",
      consumers: {
        good: { send: () => undefined },
        rows: (events) => {
          actors.push(...events.map((event) => event.actorId));
        },
        bad: {
          send: () => {
            throw new Error("down");
          },
        },
      },
      onError: (_, consumer) => errors.push(consumer),
    });

    const response = await route(request("POST"));
    const body = await response.json();

    expect(body).toMatchObject({
      consumers: {
        good: { delivered: 1 },
        rows: { delivered: 1 },
        bad: { delivered: 0 },
      },
      budgetExhausted: false,
    });
    expect(errors).toEqual(["bad"]);
    expect(actors).toEqual(["u1"]);
  });
});

describe("createOutbox subscribers", () => {
  it("hands a consumer only the events the policy keeps and moves past the rest", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(1), row(2, "invoice.paid"), row(3)]],
      outbox_ack: [true],
    });

    const asked: { type: string; principal: string; kind?: string }[] = [];

    const outbox = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
      subscribers: (event, subscribers) => {
        for (const subscriber of subscribers) {
          asked.push({ type: event.type, ...subscriber });
        }

        return event.type === "invoice.paid" ? [] : subscribers;
      },
    });

    const seen: number[] = [];

    expect(
      await outbox.consume({
        consumer: "search",
        handler: (events) => {
          seen.push(...events.map((event) => event.position));
        },
      }),
    ).toEqual({ delivered: 2, refused: 1 });
    expect(seen).toEqual([1, 3]);
    expect(asked).toContainEqual({
      type: "invoice.paid",
      principal: "search",
      kind: "service",
    });
    expect(calls.find((call) => call.fn === "outbox_ack")!.args[2]).toBe(3);
  });

  it("skips the handler when nothing is kept, and reads authorization.delivery", async () => {
    const { sql } = fakeSql({ outbox_claim: [[row(1)]], outbox_ack: [true] });

    let handled = 0;

    const outbox = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
      authorization: { delivery: { subscribers: () => [] } },
    });

    expect(
      await outbox.consume({
        consumer: "search",
        handler: () => {
          handled += 1;
        },
      }),
    ).toEqual({ delivered: 0, refused: 1 });
    expect(handled).toBe(0);
  });

  it("counts a policy that throws as a failed attempt", async () => {
    const { sql, calls } = fakeSql({
      outbox_claim: [[row(1)]],
      outbox_fail: ["dead"],
    });

    const outbox = createOutbox({
      transport: sqlTransport(sql),
      ...OPTIONS,
      subscribers: () => {
        throw new Error("provider down");
      },
    });

    const result = await outbox.consume({
      consumer: "search",
      handler: () => undefined,
    });

    expect(result).toMatchObject({ delivered: 0, deadLettered: 1 });
    expect(result.error?.message).toBe("provider down");
    expect(calls.map((call) => call.fn)).toEqual([
      "outbox_claim",
      "outbox_fail",
    ]);
  });
});
