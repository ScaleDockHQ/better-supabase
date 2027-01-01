import type { BlocksConfig, SubjectsConfig } from "better-supabase/config";
import type { SqlClient } from "better-supabase/postgres";
import type { BlockSqlAccessProvider } from "better-supabase/sql";
import type { PoolClient, QueryResultRow } from "pg";

import { resolveConfig } from "better-supabase/config";
import { moduleLayout, renderBlocks } from "better-supabase/sql";
import { readdir, readFile } from "node:fs/promises";
import { DatabaseError, Pool } from "pg";

import config from "../better-supabase.config.ts";
import { largeAppProvider } from "./provider.ts";

const resolved = resolveConfig(config, process.cwd());

type Writable<T> = { -readonly [K in keyof T]: T[K] };

const provider = largeAppProvider();

// What `add` derives from config.authorization for the access module; the
// extra modules a test installs render against the same provider.
const accessProvider: Writable<BlockSqlAccessProvider> = {
  name: provider.name,
  scope: provider.tenantScope,
  scopes: provider.scopes.map((scope) => scope.name),
  idType: "uuid",
  functions: provider.functions,
};

if (provider.suspension) {
  accessProvider.suspension = provider.suspension;
}

if (provider.roleSources) {
  accessProvider.roleSources = provider.roleSources;
}

if (provider.operations) {
  accessProvider.operations = provider.operations;
}

// `pnpm env:local` writes it (the CLI picks the ports per checkout); without
// it the suites skip, like they do when the stack is down.
export const dbUrl: string | undefined = process.env["SUPABASE_DB_URL"];

export async function reachable(): Promise<boolean> {
  if (dbUrl === undefined) {
    return false;
  }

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

export const USERS = {
  owner: crypto.randomUUID(),
  admin: crypto.randomUUID(),
  member: crypto.randomUUID(),
  support: crypto.randomUUID(),
} as const;

export type Who = keyof typeof USERS;

export const email = (who: Who): string =>
  `${who}-${USERS[who]}@large_app.test`;

export const ROLES = {
  owner: "00000000-0000-4000-8000-00000000a001",
  admin: "00000000-0000-4000-8000-00000000a002",
  member: "00000000-0000-4000-8000-00000000a003",
  systemSupport: "00000000-0000-4000-8000-00000000a004",
} as const;

// Which permissions each role grants is the provider's, compiled into
// large_app.authz_role_grants(); the seed only creates the roles.
const SEED = `insert into large_app.roles (id, scope, key, name, system) values
  ('${ROLES.owner}', 'organization', 'owner', 'Owner', true),
  ('${ROLES.admin}', 'organization', 'admin', 'Admin', true),
  ('${ROLES.member}', 'organization', 'member', 'Member', true),
  ('${ROLES.systemSupport}', 'system', 'system-support', 'Support', true)`;

const SUPABASE = new URL("../supabase/", import.meta.url);

// Renames the root fixture's schema, then drops the triggers, event triggers
// and Realtime and Storage policies it attaches to tables in other schemas.
const SET_FIXTURE_ASIDE = `do $$
declare
  r record;
begin
  if to_regnamespace('better_supabase') is null then
    return;
  end if;
  alter schema better_supabase rename to better_supabase_fixture;
  -- First, because they fire on the drops below and look for the old schema.
  for r in
    select e.evtname
    from pg_event_trigger e
    join pg_proc p on p.oid = e.evtfoid
    where p.pronamespace = 'better_supabase_fixture'::regnamespace
  loop
    execute format('drop event trigger %I', r.evtname);
  end loop;
  for r in
    select t.tgname, t.tgrelid::regclass as tbl
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
    join pg_class c on c.oid = t.tgrelid
    where not t.tgisinternal
      and p.pronamespace = 'better_supabase_fixture'::regnamespace
      and c.relnamespace <> 'better_supabase_fixture'::regnamespace
  loop
    execute format('drop trigger %I on %s', r.tgname, r.tbl);
  end loop;
  for r in
    select schemaname, tablename, policyname from pg_policies
    where (schemaname, tablename) in (('realtime', 'messages'), ('storage', 'objects'))
      and left(policyname, 4) = 'bsb_'
  loop
    execute format('drop policy %I on %I.%I', r.policyname, r.schemaname, r.tablename);
  end loop;
end
$$`;

/** The app's own tables, as `add` finds them in its schema file. */
async function largeAppTables(): Promise<Record<string, string>> {
  const path = "schemas/000_large_app.sql";
  const text = await readFile(new URL(path, SUPABASE), "utf-8");

  // The file is one fixture the tests own: every table sits on a line that starts with
  // `create table <schema>.<name>`, so a line match is enough here.
  const tables = [
    ...text.matchAll(/^create table (?:if not exists )?(\w+)\.(\w+)/gmu),
  ].flatMap(([, schema, name]) =>
    schema !== undefined && resolved.schemas.includes(schema)
      ? [`${schema}.${name}`]
      : [],
  );

  return Object.fromEntries(tables.map((table) => [table, `supabase/${path}`]));
}

/** The files `upgrade` wrote in `dir`, in the order a reset applies them. */
async function generated(dir: string): Promise<string[]> {
  const url = new URL(`${dir}/`, SUPABASE);

  const names = (await readdir(url))
    .filter((name) => name.startsWith("900_better_supabase_"))
    // Module numbers run past 99, so 112 has to load after 19.
    .toSorted((a, b) => a.localeCompare(b, "en", { numeric: true }));

  return Promise.all(
    names.map((name) => readFile(new URL(name, url), "utf-8")),
  );
}

/**
 * The columns the blocks add to the app's own tables, which `upgrade` leaves in
 * `<table>.block-columns.sql` files next to the module files.
 */
async function blockColumns(dir: string): Promise<string[]> {
  const url = new URL(`${dir}/`, SUPABASE);

  const names = (await readdir(url))
    .filter((name) => name.endsWith(".block-columns.sql"))
    .toSorted();

  return Promise.all(
    names.map((name) => readFile(new URL(name, url), "utf-8")),
  );
}

/** A connection inside one transaction, acting as a user per call. */
export class Session {
  readonly client: PoolClient;

  constructor(client: PoolClient) {
    this.client = client;
  }

  async as(who: Who | "service"): Promise<void> {
    const claims =
      who === "service"
        ? { role: "service_role" }
        : { sub: USERS[who], role: "authenticated", email: email(who) };

    await this.client.query(
      "select set_config('request.jwt.claims', $1, true)",
      [JSON.stringify(claims)],
    );
  }

  async value<T>(sql: string, params: readonly unknown[] = []): Promise<T> {
    const { rows } = await this.client.query<{ value: T }>(
      `select ${sql} as value`,
      [...params],
    );

    return rows[0]!.value;
  }

  async rows<T extends QueryResultRow>(
    sql: string,
    params: readonly unknown[] = [],
  ): Promise<T[]> {
    return (await this.client.query<T>(sql, [...params])).rows;
  }

  /** The hint of the error `sql` raises, rolled back to a savepoint. */
  async hint(sql: string, params: readonly unknown[] = []): Promise<string> {
    await this.client.query("savepoint attempt");

    try {
      await this.client.query(`select ${sql}`, [...params]);
    } catch (error) {
      await this.client.query("rollback to savepoint attempt");

      if (!(error instanceof DatabaseError)) {
        throw error;
      }

      return error.hint ?? error.message;
    }

    await this.client.query("release savepoint attempt");

    return "no error";
  }

  /** `SqlClient` for the block transports; each call runs in a savepoint. */
  get sql(): SqlClient {
    const client = this.client;

    return {
      async queryRaw<T>(text: string, params: readonly unknown[] = []) {
        await client.query("savepoint call");

        try {
          const { rows } = await client.query(text, [...params]);
          await client.query("release savepoint call");

          // SAFETY: callers name the row shape of the query they send.
          return rows as T[];
        } catch (error) {
          await client.query("rollback to savepoint call");
          throw error;
        }
      },
    };
  }
}

/** More modules and subjects to install next to the app's own config. */
export interface Extra {
  readonly modules: readonly string[];
  readonly config?: BlocksConfig;
  readonly subjects?: SubjectsConfig;
  /** SQL an app schema file holds, run after the block files. */
  readonly appSql?: readonly string[];
  /** The columns that SQL adds to block tables, by `schema.table`. */
  readonly appColumns?: Readonly<
    Record<string, readonly { readonly name: string; readonly type: string }[]>
  >;
}

/**
 * Applies the files like the declarative sync does: a file that needs an object
 * a later file creates (the audit module's policies call
 * `member_organization_ids`, which memberships defines) waits until a pass
 * makes progress.
 */
async function applyInDependencyOrder(
  client: PoolClient,
  files: readonly string[],
): Promise<void> {
  // Undefined function, table, column and object.
  const missing = new Set(["42883", "42P01", "42703", "42704"]);
  let pending = [...files];

  while (pending.length > 0) {
    const waiting: string[] = [];
    let last: unknown;

    for (const file of pending) {
      await client.query("savepoint apply_file");

      try {
        await client.query(file);
        await client.query("release savepoint apply_file");
      } catch (error) {
        if (
          !(error instanceof DatabaseError) ||
          !missing.has(error.code ?? "")
        ) {
          throw error;
        }

        await client.query("rollback to savepoint apply_file");
        waiting.push(file);
        last = error;
      }
    }

    if (waiting.length === pending.length) {
      throw last;
    }

    pending = waiting;
  }
}

/**
 * Runs `body` against the app's tables with the block installed, then rolls
 * back.
 */
export async function withLargeApp(
  pool: Pool,
  body: (session: Session) => Promise<void>,
  extra?: Extra,
): Promise<void> {
  const fixture = await installFixture(pool, extra);

  try {
    await body(fixture.session);
  } finally {
    await fixture.end();
  }
}

/** One install that several tests of a file share. */
export interface FixtureInstall {
  readonly session: Session;
  /** Runs `body` in a savepoint and rolls back to it, keeping the install. */
  run(body: (session: Session) => Promise<void>): Promise<void>;
  /** Rolls the install back and releases the connection. */
  end(): Promise<void>;
}

/**
 * Installs the fixture in a transaction that stays open until `end`. The
 * install is most of a short test's time, so a file whose tests each need a
 * fresh install shares one in `beforeAll` and runs each test in a savepoint.
 */
export async function installFixture(
  pool: Pool,
  extra?: Extra,
): Promise<FixtureInstall> {
  const client = await pool.connect();
  const session = new Session(client);

  const end = async (): Promise<void> => {
    try {
      await client.query("rollback");
    } finally {
      client.release();
    }
  };

  try {
    await client.query("begin");
    // validation-recipes installs blocks on the same database; concurrent installs deadlock.
    await client.query(
      "select pg_advisory_xact_lock(hashtext('better-supabase:validation-install'))",
    );
    // The install creates triggers on auth.users, which needs its strongest
    // lock. Taking it before inserting users makes a concurrent sign-in wait
    // for this transaction instead of deadlocking with it.
    await client.query("lock table auth.users in access exclusive mode");
    // The stack holds the root fixture's blocks. Their triggers would outlive
    // this install on the tables both share and emit with the fixture's
    // config, so the app starts from an empty schema. Dropping the schema
    // locks each of its objects, more than Postgres' default lock table holds,
    // so it moves aside and only what it attaches elsewhere is dropped.
    await client.query(SET_FIXTURE_ASIDE);

    for (const who of ["owner", "admin", "member", "support"] as const) {
      await client.query(
        `insert into auth.users (id, email, aud, role, instance_id, email_confirmed_at, raw_user_meta_data)
         values ($1, $2, 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000', now(), $3)`,
        [USERS[who], email(who), { first_name: who, last_name: "Tester" }],
      );
    }

    // The extensions come first; the data migration repeats the data files,
    // which load after the module files below.
    const migrations = new URL("migrations/", SUPABASE);

    const extensions = (await readdir(migrations))
      .filter((name) => name.endsWith("_extensions.sql"))
      .toSorted();

    for (const name of extensions) {
      await client.query(await readFile(new URL(name, migrations), "utf-8"));
    }

    await client.query(
      await readFile(new URL("schemas/000_large_app.sql", SUPABASE), "utf-8"),
    );
    await client.query(SEED);
    await client.query(
      "insert into large_app.user_roles (user_id, role_id) values ($1, $2)",
      [USERS.support, ROLES.systemSupport],
    );

    await applyInDependencyOrder(client, [
      ...(await blockColumns("schemas")),
      ...(await generated("schemas")),
      ...(await generated("better-supabase-data")),
    ]);

    // An app runs this once when it adopts the profiles block; a user without
    // a profile counts as disabled.
    await client.query("select better_supabase.backfill_profiles()");

    if (extra !== undefined) {
      const base = moduleLayout(
        resolved,
        undefined,
        [],
        undefined,
        accessProvider,
        provider.permissions?.map((permission) => permission.key),
      );

      const layout: Writable<typeof base> = {
        ...base,
        modules: { ...base.modules, ...extra.config },
        ownTables: await largeAppTables(),
      };

      if (extra.subjects) {
        layout.subjects = extra.subjects;
      }

      if (extra.appColumns) {
        layout.appColumns = extra.appColumns;
      }

      for (const file of renderBlocks(extra.modules, {
        ...layout,
        rerunnable: true,
      })) {
        await client.query(file.contents);
      }

      for (const sql of extra.appSql ?? []) {
        await client.query(sql);
      }
    }

    await client.query(
      await readFile(
        new URL("schemas/990_large_app_policies.sql", SUPABASE),
        "utf-8",
      ),
    );
  } catch (error) {
    await end();
    throw error;
  }

  return {
    session,
    end,
    async run(body) {
      await client.query("savepoint fixture_test");

      try {
        await body(session);
      } finally {
        // Also undoes the claims and role the test set.
        await client.query("rollback to savepoint fixture_test");
      }
    },
  };
}
