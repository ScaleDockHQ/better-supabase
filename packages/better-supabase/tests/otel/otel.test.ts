import type {
  Attributes,
  Meter,
  Span,
  SpanOptions,
  TextMapPropagator,
  Tracer,
} from "@opentelemetry/api";

import {
  context,
  propagation,
  SpanStatusCode,
  trace,
} from "@opentelemetry/api";
import { afterEach, describe, expect, it, vi } from "vitest";

import { emitBlockEvent } from "../../src/core/block-events.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError } from "../../src/core/errors.ts";
import { EventHub } from "../../src/core/events.ts";
import { err, ok } from "../../src/core/result.ts";
import {
  otel,
  traceAuth,
  tracedFetch,
  traceBlockEvents,
} from "../../src/otel/index.ts";
import { capturingClient } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";

interface Recorded {
  name: string;
  attributes: Attributes;
  status?: { code: SpanStatusCode; message?: string };
  ended: boolean;
  startTime?: unknown;
}

function memoryTracer() {
  const spans: Recorded[] = [];

  const make = (name: string, options?: SpanOptions): Span => {
    const record: Recorded = {
      name,
      attributes: { ...options?.attributes },
      ended: false,
      startTime: options?.startTime,
    };

    spans.push(record);

    const span = {
      setAttribute: (key: string, value: unknown) => {
        record.attributes[key] = value as never;

        return span;
      },
      setAttributes: (values: Attributes) => {
        Object.assign(record.attributes, values);

        return span;
      },
      setStatus: (status: { code: SpanStatusCode; message?: string }) => {
        record.status = status;

        return span;
      },
      recordException: () => undefined,
      isRecording: () => true,
      end: () => {
        record.ended = true;
      },
    };

    return span as unknown as Span;
  };

  const tracer = {
    startSpan: make,
    startActiveSpan: (
      name: string,
      options: SpanOptions,
      fn: (span: Span) => unknown,
    ) => fn(make(name, options)),
  } as unknown as Tracer;

  return { tracer, spans };
}

function memoryMeter() {
  const records: { value: number; attributes: Attributes | undefined }[] = [];

  const meter = {
    createHistogram: () => ({
      record: (value: number, attributes?: Attributes) =>
        records.push({ value, attributes }),
    }),
  } as unknown as Meter;

  return { meter, records };
}

describe("otel", () => {
  afterEach(() => {
    propagation.disable();
  });

  it("records a client span per operation without filter values", async () => {
    const { tracer, spans } = memoryTracer();
    const { meter, records } = memoryMeter();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));
    const { client } = capturingClient(() => ({ body: [{ id: "c1" }] }));
    await betterSupabase
      .connect(client)
      .customers.list({ where: { name: "secret value" }, select: ["id"] })
      .orThrow();

    expect(spans).toEqual([
      {
        name: "SELECT customers",
        attributes: {
          "db.system.name": "postgresql",
          "db.namespace": "postgres|public",
          "db.collection.name": "customers",
          "db.operation.name": "SELECT",
          "db.query.summary": "SELECT customers",
          "better_supabase.executor": "postgrest",
          "better_supabase.db.round_trips": 1,
          "better_supabase.db.waves": 1,
          "better_supabase.db.calls": 1,
          "db.response.returned_rows": 1,
        },
        ended: true,
        startTime: undefined,
      },
    ]);
    expect(JSON.stringify(spans)).not.toContain("secret");
    expect(records).toHaveLength(1);
    expect(records[0]?.attributes).toEqual({
      "db.system.name": "postgresql",
      "db.collection.name": "customers",
      "db.operation.name": "SELECT",
    });
  });

  it("numbers the round trips: parallel calls share one, a later call starts the next", async () => {
    const { tracer, spans } = memoryTracer();

    const betterSupabase = createSupabase(schema).use(
      otel({ tracer, metrics: false }),
    );

    const { client } = capturingClient(() => ({ body: [] }));
    const db = betterSupabase.connect(client);

    await Promise.all([
      db.customers.list().orThrow(),
      db.customers.list().orThrow(),
    ]);
    await db.customers.list().orThrow();

    expect(
      spans.map((span) => span.attributes["better_supabase.db.round_trips"]),
    ).toEqual([1, 1, 2]);
  });

  it("marks failed operations", async () => {
    const { tracer, spans } = memoryTracer();

    const betterSupabase = createSupabase(schema).use(
      otel({ tracer, metrics: false }),
    );

    const { client } = capturingClient(() => ({
      status: 409,
      body: { code: "23505", message: "duplicate key value" },
    }));

    const result = await betterSupabase
      .connect(client)
      .customers.create({ organizationId: "o1", name: "A" });

    expect(result.error?.kind).toBe("conflict");
    expect(spans[0]).toMatchObject({
      name: "INSERT customers",
      attributes: {
        "error.type": "conflict",
        "db.response.status_code": "23505",
      },
      status: { code: SpanStatusCode.ERROR },
      ended: true,
    });
  });

  it("adds the database, server and only SQLSTATE status codes", async () => {
    const { tracer, spans } = memoryTracer();
    const { meter, records } = memoryMeter();

    const betterSupabase = createSupabase(schema).use(
      otel({
        tracer,
        meter,
        database: "crm",
        server: { address: "abc.supabase.co", port: 443 },
      }),
    );

    const { client } = capturingClient(() => ({
      status: 406,
      body: { code: "PGRST116", message: "no rows" },
    }));

    const result = await betterSupabase
      .connect(client)
      .customers.list({ select: ["id"] });

    expect(result.ok).toBe(false);
    expect(spans[0]?.attributes).toMatchObject({
      "db.namespace": "crm|public",
      "server.address": "abc.supabase.co",
      "server.port": 443,
    });
    expect(spans[0]?.attributes).not.toHaveProperty("db.response.status_code");
    expect(records[0]?.attributes).toMatchObject({
      "server.address": "abc.supabase.co",
      "server.port": 443,
    });
  });

  it("records database function calls", async () => {
    const { tracer, spans } = memoryTracer();
    const { meter, records } = memoryMeter();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));

    const db = betterSupabase.connect({
      name: "postgres",
      execute: async () => ok({ rows: [], count: null }),
      rpc: async () => err(dbError("forbidden", "denied", { code: "42501" })),
    });

    await db.$rpc("rs_workspace_summary", { p: null });

    expect(spans[0]).toMatchObject({
      name: "EXECUTE rs_workspace_summary",
      attributes: {
        "db.namespace": "postgres|public",
        "db.operation.name": "EXECUTE",
        "db.stored_procedure.name": "rs_workspace_summary",
        "error.type": "forbidden",
        "db.response.status_code": "42501",
      },
      status: { code: SpanStatusCode.ERROR },
      ended: true,
    });
    expect(records[0]?.attributes).toMatchObject({
      "db.operation.name": "EXECUTE",
      "error.type": "forbidden",
    });
  });

  it("records one span for a batch of reads", async () => {
    const { tracer, spans } = memoryTracer();
    const { meter, records } = memoryMeter();
    const betterSupabase = createSupabase(schema).use(otel({ tracer, meter }));
    let failSecond = false;

    const db = betterSupabase.connect({
      name: "postgres",
      execute: async () => ok({ rows: [], count: null }),
      batch: async (ops) =>
        ops.map((_, index) =>
          failSecond && index === 1
            ? err(dbError("timeout", "canceled", { code: "57014" }))
            : ok({ rows: [{ id: "c1" }], count: null }),
        ),
    });

    await db.$many([
      betterSupabase.spec.customers.list({ select: ["id"] }),
      betterSupabase.spec.customers.list({ select: ["id"] }),
    ]);

    expect(spans.map((span) => span.name)).toEqual([
      "SELECT customers",
      "SELECT customers",
      "BATCH SELECT customers",
    ]);
    expect(spans[2]).toMatchObject({
      name: "BATCH SELECT customers",
      attributes: {
        "db.namespace": "postgres|public",
        "db.collection.name": "customers",
        "db.operation.name": "BATCH SELECT",
        "db.operation.batch.size": 2,
        "db.response.returned_rows": 2,
      },
      ended: true,
    });
    expect(
      records.map((record) => record.attributes?.["db.operation.name"]),
    ).toContain("BATCH SELECT");

    failSecond = true;
    await db.$many([
      betterSupabase.spec.customers.list({ select: ["id"] }),
      betterSupabase.spec.customers.list({ select: ["id"] }),
    ]);

    expect(spans[5]).toMatchObject({
      name: "BATCH SELECT customers",
      attributes: {
        "error.type": "timeout",
        "db.response.status_code": "57014",
      },
      status: { code: SpanStatusCode.ERROR },
    });
  });

  it("keeps the schema alone as the namespace for other executors", async () => {
    const { tracer, spans } = memoryTracer();

    const betterSupabase = createSupabase(schema).use(
      otel({ tracer, metrics: false, server: { address: "db.internal" } }),
    );

    const db = betterSupabase.connect({
      name: "custom",
      execute: async () => ok({ rows: [], count: null }),
    });

    await db.customers.list({ select: ["id"] });

    expect(spans[0]?.attributes).toMatchObject({
      "db.system.name": "custom",
      "db.namespace": "public",
      "server.address": "db.internal",
    });
    expect(spans[0]?.attributes).not.toHaveProperty("server.port");
  });

  it("traces auth events", () => {
    const { tracer, spans } = memoryTracer();
    const events = new EventHub();
    const stop = traceAuth({ events }, { tracer });
    events.emit("auth", { source: "cookie", ok: true, userId: "u1" });
    events.emit("refresh", { ok: false, shared: true, durationMs: 25 });
    stop();
    events.emit("auth", { source: "none", ok: true });

    expect(spans.map((span) => [span.name, span.status?.code])).toEqual([
      ["auth.resolve", undefined],
      ["auth.refresh", SpanStatusCode.ERROR],
    ]);
    expect(spans[0]?.attributes).toMatchObject({
      "enduser.id": "u1",
      "better_supabase.auth.source": "cookie",
    });
  });

  it("traces block events as spans or as events on the active span", () => {
    const { tracer, spans } = memoryTracer();
    const events = new EventHub();
    const stop = traceBlockEvents({ events }, { tracer });
    emitBlockEvent(
      events,
      "support_session.denied",
      { adminId: "a1", targetUserId: "u1", denial: "permission" },
      { tenant: "t1", actorId: "a1" },
    );
    emitBlockEvent(events, "organization.created", { organizationId: "o1" });
    const added: [string, Attributes | undefined][] = [];

    const active = vi.spyOn(trace, "getActiveSpan").mockReturnValue({
      addEvent: (name: string, attributes?: Attributes) => {
        added.push([name, attributes]);
      },
    } as unknown as Span);

    emitBlockEvent(events, "webhook_endpoint.failed", { endpointId: "e1" });
    active.mockRestore();
    stop();
    emitBlockEvent(events, "organization.created", { organizationId: "o2" });

    expect(spans.map((span) => [span.name, span.status?.code])).toEqual([
      ["block support_session.denied", SpanStatusCode.ERROR],
      ["block organization.created", undefined],
    ]);
    expect(spans[0]?.attributes).toEqual({
      "better_supabase.block.event": "support_session.denied",
      "better_supabase.tenant": "t1",
      "better_supabase.actor.id": "a1",
    });
    expect(spans[1]?.attributes).toMatchObject({
      "better_supabase.organization.id": "o1",
    });
    expect(added).toEqual([
      [
        "webhook_endpoint.failed",
        {
          "better_supabase.block.event": "webhook_endpoint.failed",
          "better_supabase.webhook.endpoint_id": "e1",
        },
      ],
    ]);
  });

  it("propagates traceparent through fetch", async () => {
    const propagator: TextMapPropagator = {
      inject: (_context, carrier, setter) => {
        setter.set(
          carrier,
          "traceparent",
          "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",
        );
      },
      extract: (value) => value,
      fields: () => ["traceparent"],
    };

    propagation.setGlobalPropagator(propagator);
    let seen: Headers | undefined;

    const fetch = tracedFetch(async (_input, init) => {
      seen = new Headers(init?.headers);

      return new Response(null, { status: 204 });
    });

    await context.with(
      trace.setSpanContext(
        context.active(),
        trace
          .wrapSpanContext({
            traceId: "a".repeat(32),
            spanId: "b".repeat(16),
            traceFlags: 1,
          })
          .spanContext(),
      ),
      () => fetch("http://localhost/rest/v1/x", { headers: { apikey: "k" } }),
    );

    expect(seen?.get("traceparent")).toMatch(/^00-/);
    expect(seen?.get("apikey")).toBe("k");
  });
});
