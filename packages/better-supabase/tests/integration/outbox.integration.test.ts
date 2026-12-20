import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { CloudEvent } from "../../src/events/index.ts";
import type { SqlClient } from "../../src/postgres/executor.ts";

import {
  createOutbox,
  sqlTransport,
  withCause,
} from "../../src/blocks/outbox/index.ts";
import { xidSql } from "../../src/cli/baseline/catalog.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";
import { stackDbUrl } from "./stack-env.ts";

const dbUrl = stackDbUrl();

async function reachable(): Promise<boolean> {
  const pool = new Pool({
    connectionString: dbUrl,
    max: 1,
    connectionTimeoutMillis: 1000,
  });

  try {
    await pool.query("select 1");

    return true;
  } catch {
    return false;
  } finally {
    await pool.end();
  }
}

const live = await reachable();
const SCHEMA = `bsb_outbox_${crypto.randomUUID().slice(0, 8)}`;

describe.skipIf(!live)("outbox", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 3 });

  const sql: SqlClient = {
    queryRaw: async <T>(text: string, params?: unknown[]) =>
      // SAFETY: the caller names the row shape of its own query.
      (await pool.query(text, params)).rows as T[],
  };

  const outbox = createOutbox({
    transport: sqlTransport(sql),
    schema: SCHEMA,
    source: "https://crm.example.com",
  });

  const layout = {
    modules: { outbox: { schema: SCHEMA, idType: "text" as const } },
  };

  let registered = true;

  beforeAll(async () => {
    const { rows } = await pool.query(
      "select to_regclass('better_supabase.blocks') is not null and exists (select 1 from better_supabase.blocks where name = 'outbox') as present",
    );

    registered = Boolean(rows[0]?.present);

    const client = await pool.connect();

    try {
      await client.query("begin");

      for (const file of renderBlocks(["outbox"], {
        ...layout,
        rerunnable: true,
      })) {
        await client.query(file.contents);
      }

      await client.query(
        `create table ${SCHEMA}.widgets (id bigint primary key, organization text, name text)`,
      );
      await client.query(
        `select ${SCHEMA}.track_events('${SCHEMA}.widgets', 'widget', 'organization')`,
      );
      await client.query("commit");
    } catch (error) {
      await client.query("rollback");
      throw error;
    } finally {
      client.release();
    }
  });

  afterAll(async () => {
    await pool.query(`drop schema if exists ${SCHEMA} cascade`);

    if (!registered) {
      await pool.query(
        "delete from better_supabase.blocks where name = 'outbox'",
      );
    }

    await pool.end();
  });

  it("holds back events of open transactions so none is skipped", async () => {
    expect(
      (
        await outbox.register({
          consumer: "crm",
          types: ["organization.*", "widget.*"],
        })
      ).ok,
    ).toBe(true);

    const slow = await pool.connect();
    const sent: CloudEvent[] = [];

    const sink = {
      send: (events: readonly CloudEvent[]) => void sent.push(...events),
    };

    try {
      await slow.query("begin");
      await slow.query(
        `select ${SCHEMA}.emit_event('organization.slow', '{}'::jsonb, 'organizations/1')`,
      );

      const fast = await outbox.emit({
        type: "organization.fast",
        payload: { n: 1 },
        tenant: "t1",
      });

      expect(fast.ok).toBe(true);
      expect((await outbox.emit({ type: "other.type" })).ok).toBe(true);

      expect(await outbox.relay({ consumer: "crm", sink })).toEqual({
        delivered: 0,
      });

      await slow.query("commit");
    } finally {
      slow.release();
    }

    expect(await outbox.relay({ consumer: "crm", sink })).toEqual({
      delivered: 2,
    });
    expect(sent.map((event) => event.type)).toEqual([
      "dev.better-supabase.organization.slow",
      "dev.better-supabase.organization.fast",
    ]);
    expect(sent[1]).toMatchObject({ partitionkey: "t1", data: { n: 1 } });
    expect(await outbox.relay({ consumer: "crm", sink })).toEqual({
      delivered: 0,
    });
  });

  it("delivers an event whose transaction commits after a later one", async () => {
    expect(
      (await outbox.register({ consumer: "late", types: ["late.*"] })).ok,
    ).toBe(true);

    const sent: CloudEvent[] = [];

    const sink = {
      send: (events: readonly CloudEvent[]) => void sent.push(...events),
    };

    const early = await pool.connect();

    try {
      await early.query("begin");
      await early.query(
        `select ${SCHEMA}.emit_event('late.first', '{}'::jsonb)`,
      );

      expect((await outbox.emit({ type: "late.second" })).ok).toBe(true);
      expect(await outbox.relay({ consumer: "late", sink })).toEqual({
        delivered: 0,
      });

      await early.query("commit");
    } finally {
      early.release();
    }

    expect(await outbox.relay({ consumer: "late", sink })).toEqual({
      delivered: 2,
    });
    expect(sent.map((event) => event.type)).toEqual([
      "dev.better-supabase.late.first",
      "dev.better-supabase.late.second",
    ]);
    expect((await outbox.unregister("late")).data).toBe(true);
  });

  it("deduplicates keys, tracks rows and keeps history", async () => {
    const first = await outbox.emit({
      type: "invoice.paid",
      payload: {},
      tenant: "t2",
      key: "inv-9",
    });

    const again = await outbox.emit({
      type: "invoice.paid",
      payload: {},
      tenant: "t2",
      key: "inv-9",
    });

    const other = await outbox.emit({
      type: "invoice.paid",
      payload: {},
      tenant: "t3",
      key: "inv-9",
    });

    expect(again.data).toBe(first.data);
    expect(other.data).not.toBe(first.data);

    await pool.query(
      `insert into ${SCHEMA}.widgets values (1, 'acme', 'Bolt')`,
    );
    await pool.query(`update ${SCHEMA}.widgets set name = 'Nut' where id = 1`);
    await pool.query(`update ${SCHEMA}.widgets set name = 'Nut' where id = 1`);
    const history = await outbox.history({ subject: "widgets/1" });

    expect(history.data?.map((event) => event.type)).toEqual([
      "widget.created",
      "widget.updated",
    ]);
    expect(history.data?.[1]).toMatchObject({
      tenant: "acme",
      source: "better-supabase/track_events",
      payload: { row: { name: "Nut" } },
    });
  });

  it("gives a consumer one event of every record with a *.event pattern", async () => {
    expect(
      (
        await outbox.register({
          consumer: "statuses",
          types: ["*.status_changed"],
        })
      ).ok,
    ).toBe(true);

    for (const type of [
      "deal.status_changed",
      "deal.status_paused",
      "quote.status_changed",
      "quote.old_status_changed",
    ]) {
      await pool.query(`select ${SCHEMA}.emit_event($1, '{}')`, [type]);
    }

    const seen: string[] = [];

    await outbox.consume({
      consumer: "statuses",
      handler: (events) => {
        seen.push(...events.map((event) => event.type));
      },
    });

    expect(seen).toEqual(["deal.status_changed", "quote.status_changed"]);
  });

  it("hands consume handlers the rows with the actor", async () => {
    expect(
      (await outbox.register({ consumer: "rows", types: ["rows.*"] })).ok,
    ).toBe(true);

    const actor = crypto.randomUUID();
    const client = await pool.connect();

    try {
      await client.query("begin");
      await client.query("select set_config('request.jwt.claims', $1, true)", [
        JSON.stringify({ sub: actor, role: "authenticated" }),
      ]);
      await client.query(
        `select ${SCHEMA}.emit_event('rows.created', '{"n":1}', null, 'tenant-1')`,
      );
      await client.query("commit");
    } finally {
      client.release();
    }

    const seen: {
      type: string;
      actorId: string | null;
      tenant: string | null;
    }[] = [];

    expect(
      await outbox.consume({
        consumer: "rows",
        handler: (events) => {
          seen.push(
            ...events.map(({ type, actorId, tenant }) => ({
              type,
              actorId,
              tenant,
            })),
          );
        },
      }),
    ).toEqual({ delivered: 1 });
    expect(seen).toEqual([
      { type: "rows.created", actorId: actor, tenant: "tenant-1" },
    ]);
    expect((await outbox.unregister("rows")).data).toBe(true);
  });

  it("keeps the lease to one worker and purges only what consumers passed", async () => {
    await outbox.register({ consumer: "audit", fromStart: true });

    const { rows } = await pool.query(
      `select ${SCHEMA}.outbox_claim('audit', 'w1', 1) as a, ${SCHEMA}.outbox_claim('audit', 'w2', 1) as b`,
    );

    expect(rows[0].a).toHaveLength(1);
    expect(rows[0].b).toEqual([]);

    await pool.query(`select ${SCHEMA}.outbox_ack('audit', 'w1', null)`);

    expect((await outbox.purge({ olderThan: "0 seconds" })).data).toBe(0);

    await outbox.relay({ consumer: "audit", sink: { send: () => undefined } });
    await outbox.relay({ consumer: "crm", sink: { send: () => undefined } });

    expect(
      (await outbox.purge({ olderThan: "0 seconds" })).data,
    ).toBeGreaterThan(0);
  });

  it("backs off, then moves an event that keeps failing to the dead letters", async () => {
    await outbox.register({ consumer: "poison", types: ["poison.*"] });

    expect(
      (await outbox.emit({ type: "poison.bad", payload: { n: 1 } })).ok,
    ).toBe(true);
    expect(
      (await outbox.emit({ type: "poison.good", payload: { n: 2 } })).ok,
    ).toBe(true);

    const handled: string[] = [];

    const handler = (events: readonly { type: string }[]) => {
      if (events.some((event) => event.type === "poison.bad")) {
        throw new Error("No such customer");
      }

      handled.push(...events.map((event) => event.type));
    };

    const options = { maxAttempts: 2 };

    const ready = () =>
      pool.query(
        `update ${SCHEMA}.outbox_consumers set retry_at = now() - interval '1 second' where name = 'poison'`,
      );

    const first = await outbox.consume({
      consumer: "poison",
      handler,
      ...options,
    });

    expect(first).toMatchObject({ delivered: 0 });
    expect(first.error?.message).toContain("No such customer");

    const { rows } = await pool.query(
      `select attempts, last_error, retry_at > now() as waiting from ${SCHEMA}.outbox_consumers where name = 'poison'`,
    );

    expect(rows[0]).toEqual({
      attempts: 1,
      last_error: "No such customer",
      waiting: true,
    });
    expect(
      await outbox.consume({ consumer: "poison", handler, ...options }),
    ).toEqual({ delivered: 0 });

    await ready();

    const second = await outbox.consume({
      consumer: "poison",
      handler,
      ...options,
    });

    expect(second).toMatchObject({ delivered: 0, deadLettered: 1 });

    expect(
      await outbox.consume({ consumer: "poison", handler, ...options }),
    ).toEqual({ delivered: 1 });
    expect(handled).toEqual(["poison.good"]);

    const letters = await outbox.deadLetters({ consumer: "poison" });

    expect(letters.data).toHaveLength(1);
    expect(letters.data?.[0]).toMatchObject({
      consumer: "poison",
      attempts: 2,
      error: "No such customer",
      event: { type: "poison.bad", payload: { n: 1 } },
    });

    const { rows: after } = await pool.query(
      `select attempts, last_error, retry_at from ${SCHEMA}.outbox_consumers where name = 'poison'`,
    );

    expect(after[0]).toEqual({ attempts: 0, last_error: null, retry_at: null });
  });

  it("starts a new consumer before an event stamped with a future transaction id", async () => {
    expect((await outbox.emit({ type: "restored.old" })).ok).toBe(true);

    const ahead = "((pg_current_xact_id()::text::bigint + 100000)::text)::xid8";

    await pool.query(
      `update ${SCHEMA}.outbox_events set xid = ${ahead} where type = 'restored.old'`,
    );

    expect(
      (await outbox.register({ consumer: "restored", types: ["restored.*"] }))
        .ok,
    ).toBe(true);
    expect((await outbox.emit({ type: "restored.new" })).ok).toBe(true);

    const sent: CloudEvent[] = [];

    await outbox.relay({
      consumer: "restored",
      sink: { send: (events) => void sent.push(...events) },
    });

    expect(sent.map((event) => event.type)).toEqual([
      "dev.better-supabase.restored.new",
    ]);
  });

  it("gives every event of a chain the same correlation id", async () => {
    expect(
      (await outbox.register({ consumer: "chain", types: ["chain.*"] })).ok,
    ).toBe(true);

    const caused = (cause: string, correlationId?: string) =>
      createOutbox({
        transport: withCause(sqlTransport(sql), {
          causationId: cause,
          ...(correlationId === undefined ? {} : { correlationId }),
        }),
        schema: SCHEMA,
        source: "https://crm.example.com",
      });

    const first = await outbox.emit({ type: "chain.first" }).orThrow();

    const second = await caused(first)
      .emit({ type: "chain.second", schemaVersion: 2 })
      .orThrow();

    const third = await caused(second).emit({ type: "chain.third" }).orThrow();

    await caused("not-an-event-id").emit({ type: "chain.foreign" }).orThrow();
    await caused(third, "named").emit({ type: "chain.named" }).orThrow();
    // The settings end with the call's statement.
    const last = await outbox.emit({ type: "chain.last" }).orThrow();

    const sent: CloudEvent[] = [];

    await outbox.relay({
      consumer: "chain",
      sink: { send: (events) => void sent.push(...events) },
    });

    expect(
      sent.map((event) => [event["causationid"], event["correlationid"]]),
    ).toEqual([
      [undefined, first],
      [first, first],
      [second, first],
      ["not-an-event-id", sent[3]?.id],
      [third, "named"],
      [undefined, last],
    ]);

    const { rows } = await pool.query(
      `select schema_version from ${SCHEMA}.outbox_events where id = $1`,
      [second],
    );

    expect(rows).toEqual([{ schema_version: 2 }]);
  });

  it("reads the cause in the request headers for the service role only", async () => {
    const emitted = async (role: string): Promise<unknown> => {
      const client = await pool.connect();

      try {
        await client.query("begin");
        await client.query(
          "select set_config('request.jwt.claims', $1, true), set_config('request.headers', $2, true)",
          [
            JSON.stringify({ role }),
            JSON.stringify({
              "x-bsb-causation-id": "e1",
              "x-bsb-correlation-id": "c1",
            }),
          ],
        );

        const { rows } = await client.query<{ id: string }>(
          `select ${SCHEMA}.emit_event('headers.sent') as id`,
        );

        const stored = await client.query(
          `select causation_id, correlation_id from ${SCHEMA}.outbox_events where id::text = $1`,
          [rows[0]?.id],
        );

        return stored.rows[0];
      } finally {
        await client.query("rollback");
        client.release();
      }
    };

    expect(await emitted("service_role")).toEqual({
      causation_id: "e1",
      correlation_id: "c1",
    });
    expect(await emitted("authenticated")).toEqual({
      causation_id: null,
      correlation_id: null,
    });
  });

  it("relays an event stored before the envelope columns", async () => {
    expect(
      (await outbox.register({ consumer: "old", types: ["old.*"] })).ok,
    ).toBe(true);

    // The table as version 7 made it, with an event no consumer has read.
    await pool.query(
      `alter table ${SCHEMA}.outbox_events drop column schema_version, drop column causation_id, drop column correlation_id`,
    );

    const { rows } = await pool.query<{ id: string }>(
      `insert into ${SCHEMA}.outbox_events (type, subject, tenant_id, payload) values ('old.stored', 'old/1', 'tenant-1', '{"n":1}') returning id::text`,
    );

    const id = rows[0]?.id ?? "";

    for (const plan of upgradePlan(
      [{ module: "outbox", version: 7 }],
      layout,
    )) {
      for (const step of plan.steps) {
        await pool.query(step.sql);
      }
    }

    for (const file of renderBlocks(["outbox"], {
      ...layout,
      rerunnable: true,
    })) {
      await pool.query(file.contents);
    }

    await createOutbox({
      transport: withCause(sqlTransport(sql), { causationId: id }),
      schema: SCHEMA,
      source: "https://crm.example.com",
    })
      .emit({ type: "old.after" })
      .orThrow();

    const sent: CloudEvent[] = [];

    await outbox.relay({
      consumer: "old",
      sink: { send: (events) => void sent.push(...events) },
    });

    expect(sent[0]).toMatchObject({
      id,
      type: "dev.better-supabase.old.stored",
      subject: "old/1",
      partitionkey: "tenant-1",
      correlationid: id,
      data: { n: 1 },
    });
    expect(sent[1]).toMatchObject({ causationid: id, correlationid: id });
  });

  it("starts a consumer registered in the emitting transaction after its own event", async () => {
    const older = await pool.connect();
    const own = await pool.connect();

    try {
      await older.query("begin");
      await older.query("select pg_current_xact_id()");
      await own.query("begin");
      await own.query(
        `select ${SCHEMA}.emit_event('own.event', '{}'::jsonb, 'own/1')`,
      );
      await own.query(
        `select ${SCHEMA}.outbox_register('own', array['own.*'])`,
      );
      await own.query("commit");
      await older.query("commit");
    } finally {
      own.release();
      older.release();
    }

    expect((await outbox.emit({ type: "own.after" })).ok).toBe(true);

    const sent: CloudEvent[] = [];

    await outbox.relay({
      consumer: "own",
      sink: { send: (events) => void sent.push(...events) },
    });

    expect(sent.map((event) => event.type)).toEqual([
      "dev.better-supabase.own.after",
    ]);
  });

  it("moves restored transaction ids back to the restoring transaction", async () => {
    expect((await outbox.emit({ type: "rebased.old" })).ok).toBe(true);
    expect(
      (await outbox.register({ consumer: "rebased", types: ["rebased.*"] })).ok,
    ).toBe(true);

    const ahead = "((pg_current_xact_id()::text::bigint + 100000)::text)::xid8";

    await pool.query(
      `update ${SCHEMA}.outbox_events set xid = ${ahead} where type = 'rebased.old'`,
    );
    await pool.query(
      `update ${SCHEMA}.outbox_consumers set cursor_xid = ${ahead}, cursor_position = (select position from ${SCHEMA}.outbox_events where type = 'rebased.old') where name = 'rebased'`,
    );
    await pool.query(
      xidSql([
        { schema: SCHEMA, name: "outbox_events" },
        { schema: SCHEMA, name: "outbox_consumers" },
      ]),
    );

    const { rows } = await pool.query<{ ahead: string }>(
      `select (select count(*) from ${SCHEMA}.outbox_events where xid >= pg_snapshot_xmax(pg_current_snapshot()))
        + (select count(*) from ${SCHEMA}.outbox_consumers where cursor_xid >= pg_snapshot_xmax(pg_current_snapshot())) as ahead`,
    );

    expect(Number(rows[0]?.ahead)).toBe(0);
    expect((await outbox.emit({ type: "rebased.after" })).ok).toBe(true);

    const sent: CloudEvent[] = [];

    await outbox.relay({
      consumer: "rebased",
      sink: { send: (events) => void sent.push(...events) },
    });

    expect(sent.map((event) => event.type)).toEqual([
      "dev.better-supabase.rebased.after",
    ]);
  });

  it("purges past a consumer that stopped claiming when asked to", async () => {
    await outbox.register({ consumer: "idle", fromStart: true });
    await pool.query(
      `update ${SCHEMA}.outbox_consumers set updated_at = now() - interval '2 days' where name = 'idle'`,
    );

    expect((await outbox.emit({ type: "purge.me" })).ok).toBe(true);

    for (const consumer of ["crm", "audit", "poison"]) {
      await outbox.relay({ consumer, sink: { send: () => undefined } });
    }

    expect((await outbox.purge({ olderThan: "0 seconds" })).data).toBe(0);
    expect(
      (
        await outbox.purge({
          olderThan: "0 seconds",
          batch: 10_000,
          ignoreIdle: "1 day",
        })
      ).data,
    ).toBeGreaterThan(0);
    expect((await outbox.deadLetters({ consumer: "poison" })).data).toEqual([]);
  });
});
