import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";

const body = (modules: AnyBlocksConfig) => moduleBody("outbox", { modules })!;

const overApp = (modules: AnyBlocksConfig) =>
  renderBlocks(["outbox"], {
    modules,
    ownTables: { "public.domain_events": "app.sql" },
  })
    .filter((file) => file.module === "outbox")
    .map((file) => file.contents)
    .join("\n");

describe("outbox module", () => {
  it("owns its tables and keeps the functions for the service role", () => {
    const sql = body({});

    expect(sql).toContain('create table "better_supabase"."outbox_events" (');
    expect(sql).toContain('"xid" xid8 not null default pg_current_xact_id()');
    expect(sql).toContain("nulls not distinct");
    expect(sql).toContain(
      "v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());",
    );
    expect(sql).toContain('"xid" < v_xmin');
    expect(sql).not.toContain(
      '"xid" < pg_snapshot_xmin(pg_current_snapshot())',
    );
    expect(sql).toContain('new."xid" := pg_current_xact_id();');
    expect(sql).toContain(
      'grant execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;',
    );
    expect(sql).toContain("older_than interval default '30 days'");
    expect(sql).toContain("track_events");
  });

  it("runs over the app's events table with other names and no xid column", () => {
    const sql = overApp({
      outbox: {
        idType: "uuid",
        tables: { events: "public.domain_events" },
        columns: {
          events: { type: "kind", position: "seq", xid: null, key: null },
        },
        options: {
          settle: "2 seconds",
          emitRoles: ["authenticated"],
          defaultSource: "domain",
        },
      },
    });

    expect(sql).not.toContain(
      'create table if not exists "public"."domain_events"',
    );
    expect(sql).toContain("coalesce(source, 'domain')");
    expect(sql).toContain('create table "better_supabase"."outbox_consumers"');
    expect(sql).toContain('insert into "public"."domain_events" ("kind"');
    expect(sql).toContain("tenant::uuid");
    expect(sql).toContain("now() - '2 seconds'::interval");
    expect(sql).toContain('returning "id"::text into found_id');
    expect(sql).toContain('where e."seq" > c."cursor_position"');
    expect(sql).not.toContain('add column "xid"');
    expect(sql).not.toContain('where e."key"');
    expect(sql).toContain("to service_role, authenticated;");
  });

  it("gives events a uuid id and a separate position", () => {
    const sql = body({});

    expect(sql).toContain('"id" uuid primary key default gen_random_uuid()');
    expect(sql).toContain(
      '"position" bigint generated always as identity unique',
    );
    expect(sql).toContain(
      'create index outbox_events_xid_idx on "better_supabase"."outbox_events" ("xid", "position");',
    );
    expect(sql).toContain('("cursor_xid", "cursor_position") = (');
    expect(sql).toContain(
      '(e."xid", e."position") > (c."cursor_xid", c."cursor_position")',
    );
    expect(sql).toContain("outbox_unregister");
    expect(sql).toContain("limit coalesce(batch, 10000)");

    const shared = body({
      outbox: { columns: { events: { position: "id" } } },
    });

    expect(shared).toContain(
      '"id" bigint generated always as identity primary key',
    );
  });

  it("adds the xid column to the app's events table and refuses a zero settle", () => {
    const appEvents = overApp({
      outbox: { tables: { events: "public.domain_events" } },
    });

    expect(appEvents).toContain(
      'alter table "public"."domain_events" add column if not exists "xid" xid8 not null default pg_current_xact_id();',
    );
    expect(() =>
      body({
        outbox: {
          columns: { events: { xid: null } },
          options: { settle: "0 seconds" },
        },
      }),
    ).toThrow(/settle must be longer than zero/);
  });

  it("rejects option values it would splice into SQL", () => {
    expect(() =>
      body({ outbox: { options: { tenantType: "uuid; drop" } } }),
    ).toThrow(/tenantType/);
    expect(() => body({ outbox: { options: { emitRoles: ["x y"] } } })).toThrow(
      /emitRoles/,
    );
  });

  it("renders nothing in custom mode", () => {
    expect(
      moduleBody("outbox", { modules: { outbox: { mode: "custom" } } }),
    ).toBeUndefined();
  });

  it("lets other modules emit once the outbox is installed", () => {
    const without = renderBlocks(["organizations"]).at(-1)!.contents;

    expect(without).not.toContain("emit_event");

    const files = renderBlocks(["organizations", "outbox"]);

    const organizations = files.find((file) =>
      file.path.includes("organizations"),
    )!;

    expect(organizations.contents).toContain(
      `perform "better_supabase".emit_event('organization.created'`,
    );

    const silenced = renderBlocks(["organizations", "outbox"], {
      modules: { organizations: { events: false } },
    }).find((file) => file.path.includes("organizations"))!;

    expect(silenced.contents).not.toContain("emit_event");
  });
});

describe("outbox partitioned", () => {
  const sql = body({ outbox: { options: { partitioned: true } } });

  it("partitions events by month with a sequence for the position", () => {
    expect(sql).toContain(
      'create sequence if not exists "better_supabase".outbox_events_position_seq;',
    );
    expect(sql).toContain(
      `"position" bigint not null default nextval('"better_supabase".outbox_events_position_seq')`,
    );
    expect(sql).toContain('primary key ("id", "created_at")');
    expect(sql).toContain(') partition by range ("created_at");');
    expect(sql).toContain(
      'create table if not exists "better_supabase"."outbox_events_default" partition of "better_supabase"."outbox_events" default;',
    );
    expect(sql).toContain(
      `select better_supabase.ensure_partitions('"better_supabase"."outbox_events"'::regclass, 3);`,
    );
    expect(sql).not.toContain(
      "create unique index if not exists outbox_events_key_idx",
    );
  });

  it("dedupes keys with an advisory lock", () => {
    expect(sql).toContain(
      `perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('"better_supabase"."outbox_events"'), pg_catalog.hashtext(coalesce(tenant, '') || ':' || key));`,
    );
  });

  it("drops whole months no active consumer still waits for", () => {
    expect(sql).toContain(
      `better_supabase.expired_partitions('"better_supabase"."outbox_events"'::regclass, now() - coalesce(older_than, '30 days'::interval))`,
    );
    expect(sql).toContain(
      `where $1 and (p."xid", p."position") > ($2, $3))', v_part) into v_part_busy using v_waiting, v_min_xid, v_min_cursor;`,
    );
    expect(sql).toContain("return v_purged + v_dropped;");
  });

  it("stays unpartitioned by default", () => {
    const plain = body({});

    expect(plain).not.toContain("partition by range");
    expect(plain).not.toContain("expired_partitions");
    expect(plain).toContain("create unique index outbox_events_key_idx");
  });

  it("revokes the row trigger function from the API roles", () => {
    expect(body({})).toContain(
      'revoke execute on function "better_supabase"."outbox_row_event"() from public, anon, authenticated;',
    );
  });

  it("stores the request's trace context and bounds the payload at 64 KB", () => {
    const sql = body({});

    expect(sql).toContain('"traceparent" text,\n  "tracestate" text,');
    expect(sql).toContain(
      "nullif(current_setting('request.headers', true), '')::jsonb",
    );
    expect(sql).toContain(
      "v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'",
    );
    expect(sql).toContain(
      "if octet_length(coalesce(payload, '{}')::text) > 65536 then",
    );
    expect(sql).toContain("hint = 'OUTBOX_PAYLOAD_TOO_LARGE'");
    expect(sql).toContain("'traceparent', e.\"traceparent\"");
  });
});
