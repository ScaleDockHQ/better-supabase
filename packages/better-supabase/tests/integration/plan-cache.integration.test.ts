import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { InStackDiffResult } from "../../src/cli/in-stack-diff.ts";

import { createPlanStore } from "../../src/cli/cache/plan-store.ts";
import { targetFingerprint } from "../../src/cli/cache/target-fingerprint.ts";
import { inStackDiff } from "../../src/cli/in-stack-diff.ts";
import { dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const DATABASE = `bsb_plan_cache_${process.pid}`;
const ROLE = `bsb_plan_cache_role_${process.pid}`;

const SCHEMA = `create schema app;
create extension citext with schema app;
create table app.items (id bigint primary key, name app.citext not null);
create index items_name on app.items (name);
alter table app.items enable row level security;
create policy items_read on app.items for select to authenticated using (true);
create function app.hello() returns text language sql as $$ select 'hi' $$;
comment on table app.items is 'items';
grant select on app.items to authenticated;
`;

const targetUrl = (): string => {
  const url = new URL(dbUrl);

  url.pathname = `/${DATABASE}`;

  return url.toString();
};

/** The result as `db diff --json` prints it, without the cache verdict. */
const printed = (result: InStackDiffResult): string =>
  JSON.stringify({ ...result, cache: undefined });

// Every row of the matrix changes the stack (or a file) and then runs the diff
// twice: through the cache and without it. A cached run must either miss or
// print exactly what the fresh run prints; a stale hit fails the equality. The
// change has to move the fresh plan too, or a stale hit would go unnoticed.
describe.skipIf(!live)("the in-stack plan cache on a live stack", () => {
  let root = "";
  let admin: Pool;
  let target: Pool;
  let previous = "";

  const run = (cached: boolean, tools = "pg-delta@test:pg-topo@test") =>
    inStackDiff({
      url: targetUrl(),
      root,
      env: {},
      files: ["supabase/schemas/app.sql"],
      schemasDir: "supabase/schemas",
      migrations: [],
      // Every action reaches the SQL, so each change moves the printed plan.
      allowDataLoss: true,
      allowAccessWidening: true,
      // The target is a template1 database and the shadow a template0 one;
      // this suite tests the cache, not the platform baseline (ADR 1325).
      allowPlatformStatements: true,
      ...(cached
        ? {
            planCache: {
              store: createPlanStore(join(root, "cache"), "test"),
              tools,
            },
          }
        : {}),
    });

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-plan-cache-"));
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/app.sql"), SCHEMA);
    admin = new Pool({ connectionString: dbUrl, max: 1 });
    await admin.query(`drop database if exists ${DATABASE} with (force)`);
    await admin.query(`create database ${DATABASE}`);
    target = new Pool({ connectionString: targetUrl(), max: 2 });
    await target.query(SCHEMA);
  }, 120_000);

  afterAll(async () => {
    await target.end();
    await admin.query(`drop database if exists ${DATABASE} with (force)`);
    await admin.query(`drop role if exists ${ROLE}`);
    await admin.end();
    await rm(root, { recursive: true, force: true });
  });

  /** Runs cached, then fresh, and checks the cached run against the fresh one. */
  async function check(
    expected: "hit" | "miss",
    moves: boolean,
  ): Promise<void> {
    const cached = await run(true);
    const fresh = await run(false);

    expect(cached.cache).toBe(expected);
    expect(printed(cached)).toBe(printed(fresh));

    expect(printed(fresh) !== previous).toBe(moves);

    previous = printed(fresh);
  }

  it("stores the first plan and serves it on the next run", async () => {
    const fresh = await run(true);
    const again = await run(true);

    expect(fresh.cache).toBe("miss");
    expect(again.cache).toBe("hit");
    expect(printed(again)).toBe(printed(fresh));
    expect(printed(await run(false))).toBe(printed(fresh));

    previous = printed(fresh);
  }, 120_000);

  it.each([
    ["a table", "create table app.extra (id int)"],
    ["a column", "alter table app.items add column note text"],
    ["an index", "create index items_id_name on app.items (id, name)"],
    [
      "a policy",
      "create policy items_add on app.items for insert to authenticated with check (true)",
    ],
    [
      "a function body",
      "create or replace function app.hello() returns text language sql as $$ select 'hello' $$",
    ],
    ["a grant", "grant insert on app.items to authenticated"],
    // The stack installs an extension's default version whatever `version`
    // says, so an update can't be staged here; adding one is the same row kind.
    ["an extension", "create extension hstore with schema app"],
    ["a comment", "comment on table app.items is 'changed'"],
    // pg-delta leaves roles out at database scope, so the role gets a grant.
    [
      "a role with a grant",
      `create role ${ROLE}; grant select on app.items to ${ROLE}`,
    ],
    [
      "a column default",
      "alter table app.items alter column name set default 'x'",
    ],
  ])(
    "misses after %s made directly on the database",
    async (_kind, sql) => {
      await target.query(sql);
      await check("miss", true);
    },
    120_000,
  );

  it("misses after a change that puts the catalog content back", async () => {
    // Same content as before the grant row, new row versions: a miss is the
    // safe answer, and the plan equals the fresh one.
    await target.query("revoke insert on app.items from authenticated");
    await target.query("grant insert on app.items to authenticated");
    await check("miss", false);
  }, 120_000);

  it("misses for a replace by a transaction older than the last commit", async () => {
    // An id taken before the last commit: the newest xmin and the row count
    // stay the same, the row versions do not (ADR 1317, alternatives).
    const early = await target.connect();

    try {
      await early.query("begin");
      await early.query("select pg_current_xact_id()");
      await target.query("comment on table app.extra is 'later'");
      await run(true);
      await early.query("drop policy items_add on app.items");
      await early.query(
        "create policy items_add on app.items for insert to anon with check (true)",
      );
      await early.query("commit");
    } finally {
      early.release();
    }

    await check("miss", true);
  }, 120_000);

  it("hits after a change to a file outside the schema files", async () => {
    await run(true);
    await writeFile(join(root, "supabase/seed.sql"), "select 1;");
    await writeFile(join(root, "README.md"), "notes");
    await check("hit", false);
  }, 120_000);

  it("misses after a change to a schema file", async () => {
    await writeFile(
      join(root, "supabase/schemas/app.sql"),
      `${SCHEMA}create table app.more (id int);\n`,
    );
    await check("miss", true);
  }, 120_000);

  it("misses after a pg-delta or pg-topo upgrade", async () => {
    await run(true);

    const upgraded = await run(true, "pg-delta@next:pg-topo@test");

    expect(upgraded.cache).toBe("miss");
    expect(printed(upgraded)).toBe(printed(await run(false)));
  }, 120_000);

  it("fingerprints the pgmq queue list pg-delta reads", async () => {
    const stack = new Pool({ connectionString: dbUrl, max: 1 });
    const queue = `bsb_plan_cache_${process.pid}`;

    try {
      const installed = await stack.query(
        "select 1 from pg_extension where extname = 'pgmq'",
      );

      if (installed.rows.length === 0) {
        return;
      }

      await stack.query("select pgmq.create($1)", [queue]);

      const client = await stack.connect();

      try {
        const before = await targetFingerprint(client);

        // A data change in pgmq.meta, with no DDL at all.
        await client.query(
          "update pgmq.meta set created_at = created_at where queue_name = $1",
          [queue],
        );

        expect(await targetFingerprint(client)).not.toBe(before);
      } finally {
        client.release();
      }
    } finally {
      await stack.query("select pgmq.drop_queue($1)", [queue]).catch(() => {});
      await stack.end();
    }
  }, 60_000);
});

const SCOPED_DATABASE = `bsb_plan_scope_${process.pid}`;

// The files own `app` and the pgmq extension. A sync engine owns `stripe`, and
// the app makes its queues at runtime; the declared view reads a stripe table.
const SCOPED_SCHEMA = `create extension if not exists pgmq;
create schema app;
create table app.items (id bigint primary key);
`;

const SCOPED_FILES = `${SCOPED_SCHEMA}create view app.customer_ids as select id from stripe.customers;
`;

const RUNTIME = `create schema stripe;
create table stripe.customers (id text primary key);
select pgmq.create('stripe_events');
`;

const ASSUMED = { schemas: ["stripe"], queues: ["stripe_*"] };

/**
 * `printed`, with pg-delta's diagnostics in a fixed order: it reports the pgmq
 * warnings in either order, fresh run or not.
 */
const settled = (result: InStackDiffResult): string =>
  printed({
    ...result,
    diagnostics: result.diagnostics.toSorted((a, b) =>
      JSON.stringify(a).localeCompare(JSON.stringify(b)),
    ),
  });

/** Whether the SQL touches anything the files leave to someone else. */
const touchesAssumed = (sql: string): boolean =>
  /stripe|drop_queue|drop extension/iu.test(sql);

describe.skipIf(!live)("the plan cache with an assumed scope", () => {
  let root = "";
  let admin: Pool;
  let target: Pool;

  const url = (): string => {
    const next = new URL(dbUrl);

    next.pathname = `/${SCOPED_DATABASE}`;

    return next.toString();
  };

  const run = (
    cached: boolean,
    assumed: { schemas?: string[]; queues?: string[] } | null = ASSUMED,
  ) =>
    inStackDiff({
      url: url(),
      root,
      env: {},
      files: ["supabase/schemas/app.sql"],
      schemasDir: "supabase/schemas",
      migrations: [],
      allowDataLoss: true,
      allowAccessWidening: true,
      // The target is a template1 database and the shadow a template0 one;
      // this suite tests the cache, not the platform baseline (ADR 1325).
      allowPlatformStatements: true,
      ...(assumed === null ? {} : { assumed }),
      ...(cached
        ? {
            planCache: {
              store: createPlanStore(join(root, "cache"), "test"),
              tools: "pg-delta@test:pg-topo@test",
            },
          }
        : {}),
    });

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-plan-scope-"));
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/app.sql"), SCOPED_FILES);
    admin = new Pool({ connectionString: dbUrl, max: 1 });
    await admin.query(
      `drop database if exists ${SCOPED_DATABASE} with (force)`,
    );
    await admin.query(`create database ${SCOPED_DATABASE}`);
    target = new Pool({ connectionString: url(), max: 2 });
    // The proof clones the database, which ends every session on it, idle
    // pooled ones included; the pool opens a new one on the next query.
    target.on("error", () => {});
    await target.query(SCOPED_SCHEMA);
    await target.query(RUNTIME);
    await target.query(
      "create view app.customer_ids as select id from stripe.customers",
    );
  }, 120_000);

  afterAll(async () => {
    await target.end();
    await admin.query(
      `drop database if exists ${SCOPED_DATABASE} with (force)`,
    );
    await admin.end();
    await rm(root, { recursive: true, force: true });
  });

  it("can't load the files without a scope: the view's table is missing", async () => {
    // Assumed schemas are seeded into the shadow, so the view loads with one.
    await expect(run(false, null)).rejects.toThrow(/shadow load/u);
  }, 120_000);

  it("plans nothing outside the scope, fresh or cached", async () => {
    const fresh = await run(false);
    const first = await run(true);
    const again = await run(true);

    expect(touchesAssumed(fresh.sql)).toBe(false);
    expect(fresh.blocking).toEqual([]);
    expect(first.cache).toBe("miss");
    expect(again.cache).toBe("hit");
    expect(settled(first)).toBe(settled(fresh));
    expect(settled(again)).toBe(settled(fresh));
  }, 120_000);

  it("misses after a change outside the scope and still plans no drop", async () => {
    await run(true);
    await target.query("alter table stripe.customers add column email text");
    await target.query("select pgmq.create('stripe_refunds')");

    const cached = await run(true);
    const fresh = await run(false);

    // The fingerprint stays database-wide (ADR 1318), so no stale hit.
    expect(cached.cache).toBe("miss");
    expect(settled(cached)).toBe(settled(fresh));
    expect(touchesAssumed(fresh.sql)).toBe(false);
  }, 120_000);

  it("misses after a change inside the scope and plans it", async () => {
    await run(true);
    await target.query("create table app.extra (id int)");

    const cached = await run(true);
    const fresh = await run(false);

    expect(cached.cache).toBe("miss");
    expect(settled(cached)).toBe(settled(fresh));
    expect(fresh.sql).toContain('DROP TABLE "app"."extra"');
    expect(touchesAssumed(fresh.sql)).toBe(false);
  }, 120_000);

  it("proves a scoped plan on a clone of the stack", async () => {
    await target.query("create table app.proved (id int)");
    // Rows the proof's no-row-loss check has to keep in the assumed objects.
    await target.query("insert into stripe.customers (id) values ('cus_1')");
    await target.query("select pgmq.send('stripe_events', '{}'::jsonb)");

    const result = await inStackDiff({
      url: url(),
      root,
      env: {},
      files: ["supabase/schemas/app.sql"],
      schemasDir: "supabase/schemas",
      migrations: [],
      allowDataLoss: true,
      allowAccessWidening: true,
      // The target is a template1 database and the shadow a template0 one;
      // this suite tests the cache, not the platform baseline (ADR 1325).
      allowPlatformStatements: true,
      assumed: ASSUMED,
      prove: true,
    });

    expect(result.sql).toContain('DROP TABLE "app"."proved"');
    expect(touchesAssumed(result.sql)).toBe(false);
    expect(result.proof).toStrictEqual({ status: "proved" });
  }, 180_000);

  it("misses when the scope changes between two runs", async () => {
    await run(true);

    const narrower = { schemas: ["stripe"] };
    const cached = await run(true, narrower);
    const fresh = await run(false, narrower);

    // Without the queues in scope the same database plans their drops.
    expect(cached.cache).toBe("miss");
    expect(settled(cached)).toBe(settled(fresh));
    expect(fresh.sql).toContain("pgmq.drop_queue('stripe_events')");
    expect(fresh.sql).not.toContain('"stripe"."customers"');

    const back = await run(true);

    expect(back.cache).toBe("hit");
    expect(touchesAssumed(back.sql)).toBe(false);
  }, 120_000);

  it("does not stop on objects pg-delta can't model in an assumed schema", async () => {
    await target.query(
      "create text search configuration stripe.search (copy = english)",
    );
    await target.query(
      "create operator stripe.=== (leftarg = int, rightarg = int, function = int4eq)",
    );

    const assumedOnly = await run(false);

    // Strict coverage is on by default; the warnings stay visible.
    expect(assumedOnly.blocking).toEqual([]);
    expect(
      assumedOnly.diagnostics.filter((item) => item.code === "unmodeled_kind"),
    ).toHaveLength(2);

    await target.query(
      "create operator public.=== (leftarg = int, rightarg = int, function = int4eq)",
    );

    try {
      const mixed = await run(false);

      // One operator outside the scope keeps the kind blocking.
      expect(mixed.blocking.map((item) => item.context?.["kind"])).toEqual([
        "operator",
      ]);
      expect(mixed.sql).toBe("");
    } finally {
      await target.query("drop operator public.=== (int, int)");
    }
  }, 120_000);
});
