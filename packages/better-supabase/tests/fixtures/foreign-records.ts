import { afterAll, beforeAll, expect, it } from "vitest";

import type { PgliteConnection } from "../../src/lite/runtime.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { getLite, migrateLite } from "../../src/lite/runtime.ts";
import { renderBlocks } from "../../src/sql/render.ts";

/** The organization the outsider holds every permission in. */
const TENANT = "11111111-1111-4111-8111-111111111111";

/** The organization whose records the suites look up. */
export const OTHER = "22222222-2222-4222-8222-222222222222";

const OUTSIDER = "00000000-0000-4000-8000-0000000000a1";

/** The user who holds only the suite's read permission, in `OTHER`. */
export const READER = "00000000-0000-4000-8000-0000000000b1";

/** The user who holds every permission in `OTHER`. */
export const HOLDER = "00000000-0000-4000-8000-0000000000c1";

/** Migrating and seeding PGlite in process takes several seconds, once per file. */
export const BOOT = { timeout: 120_000 };

/**
 * A `prelude` for blocks that write Storage policies or buckets: PGlite has no
 * Storage schema, so this holds the columns the modules read.
 */
export const STORAGE = `create schema if not exists storage;
create table if not exists storage.buckets (
  id text primary key,
  name text not null,
  public boolean default false,
  file_size_limit bigint,
  allowed_mime_types text[]
);
create table if not exists storage.objects (
  id uuid primary key default gen_random_uuid(),
  bucket_id text references storage.buckets (id),
  name text not null,
  owner uuid,
  metadata jsonb,
  version text
);
alter table storage.objects enable row level security;`;

/**
 * A `setup` statement: runs `insert`, an insert of one row in `OTHER`, and
 * records the row's id as `kind`. `$<kind>` in `insert` is the id of a kind
 * recorded before.
 */
export function seed(kind: string, insert: string): string {
  const bound = insert.replaceAll(
    /\$(\w+)/gu,
    (_, other: string) =>
      `(select id from public.foreign_ids where kind = '${other}')`,
  );

  return `  with row as (
    ${bound}
    returning id
  )
  insert into public.foreign_ids select '${kind}', id from row;`;
}

/** What a block's suite renders, seeds and calls. */
export interface ForeignRecordsSuite {
  readonly blocks: readonly string[];
  readonly layout?: BlockSqlLayout;
  /** SQL that runs before the rendered schema, such as tables a subject names. */
  readonly prelude?: string;
  /** PL/pgSQL declarations for `setup`. */
  readonly declare?: string;
  /**
   * PL/pgSQL that runs as the service role and inserts one record of each kind
   * in `OTHER` into `public.foreign_ids (kind, id)`.
   */
  readonly setup: string;
  /** The permission the reader holds in `OTHER`. */
  readonly read: string;
  /**
   * The calls per record kind. `$id` is the record's id, and `$<kind>` the id
   * of another seeded kind.
   */
  readonly calls: Readonly<Record<string, readonly string[]>>;
  /** Functions that return for a missing id instead of raising. */
  readonly returns?: ReadonlySet<string>;
  /**
   * The answer a missing id gets, as a LIKE pattern, for the functions that
   * don't answer it with a `*_NOT_FOUND` hint.
   */
  readonly missing?: Readonly<Record<string, string>>;
  /** Functions a reader may call, which the forbidden check skips. */
  readonly reads?: ReadonlySet<string>;
  /**
   * Functions whose own rule lets the reader through, such as a picker on a
   * list or a customer on their order: the reader must get neither the missing
   * answer nor a 42501.
   */
  readonly admits?: ReadonlySet<string>;
  /** The answer a reader without the write permission gets, as a LIKE pattern. */
  readonly forbidden: string;
  /**
   * Also check that a caller with every permission in `OTHER` gets neither the
   * missing answer nor a 42501, so the new checks let the holder through.
   */
  readonly holder?: boolean;
  /**
   * Functions the holder check skips: their answer for the holder can't be told
   * from a missing id's, such as a list that is empty either way.
   */
  readonly unheld?: ReadonlySet<string>;
  /**
   * Record kinds that callers in every organization may read, such as a
   * system-wide definition: the outsider's answer must differ from a missing
   * id's. It may still be a 42501 when only the service may change the record.
   */
  readonly shared?: ReadonlySet<string>;
}

// The outsider holds every permission in the first organization and none in the
// other; the reader holds the suite's read permission in the other one only.
const stub = (
  read: string,
): string => `create or replace function better_supabase.member_can(member uuid, tenant uuid, permission text)
returns boolean language sql stable as $$
  select (member = '${OUTSIDER}' and tenant = '${TENANT}')
    or (member = '${HOLDER}' and tenant = '${OTHER}')
    or (member = '${READER}' and tenant = '${OTHER}' and permission = '${read}')
$$;

-- What a call answers: its SQLSTATE, hint and message, or that it returned.
create function public.answer(call text) returns text language plpgsql as $$
declare
  v_state text;
  v_hint text;
  v_message text;
begin
  execute 'select ' || call;
  return 'returned';
exception when others then
  get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint, v_message = message_text;
  return v_state || ' ' || coalesce(v_hint, '') || ' ' || v_message;
end $$;

-- What a call answers, as answer() does, with the value it returned; whatever
-- it changed is rolled back, so the holder's calls leave the records as they are.
create function public.attempt(call text) returns text language plpgsql as $$
declare
  v_value text;
  v_state text;
  v_hint text;
  v_message text;
begin
  begin
    execute 'select (' || call || ')::text' into v_value;
    raise exception using errcode = 'BSB00', message = coalesce(v_value, 'null');
  exception when sqlstate 'BSB00' then
    return 'returned ' || sqlerrm;
  end;
exception when others then
  get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint, v_message = message_text;
  return v_state || ' ' || coalesce(v_hint, '') || ' ' || v_message;
end $$;

create table public.foreign_ids (kind text primary key, id uuid not null);`;

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const signIn = (user: string): string => `
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', '${user}')::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

const nameOf = (call: string): string => call.slice(0, call.indexOf("("));

const foreignId = (kind: string): string =>
  `(select id from public.foreign_ids where kind = '${kind}')`;

/**
 * `call` as text for `answer`, with record id SQL `id` and the other kinds
 * bound.
 */
const bind = (call: string, id: string): string =>
  `better_supabase.${call
    .replaceAll("'", "''")
    .replaceAll("$id", `''' || ${id} || '''::uuid`)
    .replaceAll(
      /\$(\w+)/gu,
      (_, kind: string) => `''' || ${foreignId(kind)} || '''::uuid`,
    )}`;

const asUser = (user: string, checks: readonly string[]): string => `do $$
declare
  v_foreign text;
  v_missing text;
  v_answer text;
  v_gone uuid;
begin
${signIn(user)}
${checks.join("\n")}
end $$;`;

/** The databases the suites of this file share, by the blocks they render. */
const BOOTS = new Map<string, Promise<Boot>>();

/** A migrated database and the block SQL it was migrated with. */
interface Boot {
  readonly connection: PgliteConnection;
  readonly rendered: ReturnType<typeof renderBlocks>;
}

/** How many suites of this file use each database and haven't finished. */
const USERS = new Map<string, number>();

/** A database with the suite's blocks migrated, before any suite's records. */
async function bootFor(suite: ForeignRecordsSuite): Promise<Boot> {
  const lite = await getLite();

  if (!lite) {
    throw new Error("@supabase/lite is a devDependency of these tests");
  }

  const connection = await lite.createPgliteConnection();

  await new lite.App({
    connection,
    auth: {
      enabled: true,
      jwt_secret: "x".repeat(32),
      publishable_key: "sb_publishable_test",
      secret_key: "sb_secret_test",
    },
  }).init();

  // PGlite has no btree_gist, pg_jsonschema or pgmq, so their extensions, and
  // the gist exclusions and indexes over uuid columns that need btree_gist,
  // are left out. The checks under test don't depend on them.
  const rendered = renderBlocks(suite.blocks, suite.layout);

  const schema = rendered
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(
          /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

  await migrateLite(connection, [
    `${ROLES}\n${suite.prelude ?? ""}`,
    ...schema,
  ]);

  return { connection, rendered };
}

/**
 * Registers, in the calling `describe` (give it `BOOT`), the tests that another
 * organization's record answers like an id that doesn't exist, that a reader
 * without the write permission gets `suite.forbidden`, and, with
 * `suite.holder`, that a caller with every permission in that organization gets
 * neither the missing answer nor a 42501.
 */
export function foreignRecordTests(suite: ForeignRecordsSuite): void {
  const returns = suite.returns ?? new Set<string>();
  const reads = suite.reads ?? new Set<string>();
  const unheld = suite.unheld ?? new Set<string>();
  const admits = suite.admits ?? new Set<string>();
  const shared = suite.shared ?? new Set<string>();

  const hides = (kind: string, call: string): string => `
  -- A message may name the id it was called with, as the same text.
  v_gone := gen_random_uuid();
  v_foreign := replace(public.answer('${bind(call, foreignId(kind))}'), ${foreignId(kind)}::text, '<id>');
  v_missing := replace(public.answer('${bind(call, "v_gone")}'), v_gone::text, '<id>');
  if v_foreign is distinct from v_missing
      or v_missing not like '${returns.has(nameOf(call)) ? "returned" : (suite.missing?.[nameOf(call)] ?? "P0002 %_NOT_FOUND %")}' then
    raise exception '${nameOf(call)}: another organization''s ${kind} answered "%", a missing one "%"', v_foreign, v_missing;
  end if;`;

  const passes = (kind: string, call: string, who = "holder"): string => `
  v_answer := public.attempt('${bind(call, foreignId(kind))}');
  v_missing := public.attempt('${bind(call, "gen_random_uuid()")}');
  if v_answer = v_missing or v_answer like '42501 %' then
    raise exception '${nameOf(call)}: the ${who} got "%" for the ${kind}, a missing one "%"', v_answer, v_missing;
  end if;`;

  const shows = (kind: string, call: string): string => `
  v_answer := public.attempt('${bind(call, foreignId(kind))}');
  v_missing := public.attempt('${bind(call, "gen_random_uuid()")}');
  if v_answer = v_missing then
    raise exception '${nameOf(call)}: the outsider got the missing answer "%" for the shared ${kind}', v_answer;
  end if;`;

  const forbids = (kind: string, call: string): string => `
  v_answer := public.answer('${bind(call, foreignId(kind))}');
  if v_answer not like '${suite.forbidden}' then
    raise exception '${nameOf(call)}: a reader got "%"', v_answer;
  end if;`;

  // The suites of a file that render the same blocks share one database. Each
  // suite runs in its own transaction, rolled back after its last test, and
  // each test in a savepoint rolled back after it, so neither a suite's
  // records nor a failed test reach the next one.
  const key = JSON.stringify([suite.blocks, suite.layout, suite.prelude]);
  const users = (USERS.get(key) ?? 0) + 1;

  USERS.set(key, users);

  let connection: PgliteConnection | undefined;

  const run = async (sql: string): Promise<void> => {
    await connection?.driver.exec("savepoint foreign_records_test");

    try {
      await connection?.driver.exec(sql);
    } finally {
      await connection?.driver.exec(
        "rollback to savepoint foreign_records_test",
      );
    }
  };

  beforeAll(async () => {
    let boot = BOOTS.get(key);

    if (boot === undefined) {
      boot = bootFor(suite);
      BOOTS.set(key, boot);
    }

    const shared = await boot;
    const { rendered } = shared;

    connection = shared.connection;

    // A suite that needs pg_jsonschema's validator stubs it in `prelude`.
    const data = rendered
      .filter((file) => file.kind === "data")
      .map((file) =>
        file.contents.replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        ),
      );

    const setup = `do $$
declare
${suite.declare ?? ""}
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
${suite.setup}
end $$;`;

    await connection.driver.exec("begin");

    for (const sql of [...data, stub(suite.read), setup]) {
      await connection.driver.exec(sql);
    }
  }, BOOT.timeout);

  afterAll(async () => {
    await connection?.driver.exec("rollback");

    const left = (USERS.get(key) ?? 1) - 1;

    USERS.set(key, left);

    if (left === 0) {
      BOOTS.delete(key);
      await connection?.close();
    }
  });

  const kinds = Object.entries(suite.calls);

  it.each(kinds)(
    "answers a caller who can't read the organization's %s as if it didn't exist",
    async (kind, calls) => {
      await run(
        asUser(
          OUTSIDER,
          calls.map((call) =>
            shared.has(kind) ? shows(kind, call) : hides(kind, call),
          ),
        ),
      );

      expect(connection).toBeDefined();
    },
  );

  it.each(kinds)(
    "refuses a reader without the write permission on a %s",
    async (kind, calls) => {
      await run(
        asUser(
          READER,
          calls
            .filter((call) => !reads.has(nameOf(call)))
            .map((call) =>
              admits.has(nameOf(call))
                ? passes(kind, call, "reader")
                : forbids(kind, call),
            ),
        ),
      );

      expect(connection).toBeDefined();
    },
  );

  if (suite.holder !== true) {
    return;
  }

  it.each(kinds)(
    "lets the holder of every permission past the checks on a %s",
    async (kind, calls) => {
      await run(
        asUser(
          HOLDER,
          calls
            .filter((call) => !unheld.has(nameOf(call)))
            .map((call) => passes(kind, call)),
        ),
      );

      expect(connection).toBeDefined();
    },
  );
}
