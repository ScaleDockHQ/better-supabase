import { execFileSync } from "node:child_process";
import { readFileSync, statSync } from "node:fs";
import { Client } from "pg";

import type { CustomerPlan } from "./seed-scale-plan.ts";

import { localEndpoints, PAGE, pageBounds } from "./scale-run.ts";
import {
  BENCH_USER,
  benchCustomer,
  benchName,
  benchTenant,
  CUSTOMER_VOLUMES,
  renderStep,
} from "./seed-scale-plan.ts";

export function stack(): ReturnType<typeof localEndpoints> {
  if (!statSync(".git").isFile()) {
    throw new Error("Use a dedicated linked worktree for the scale benchmark.");
  }

  const branch = execFileSync("git", ["symbolic-ref", "HEAD"], {
    encoding: "utf-8",
  }).trim();

  const status = execFileSync(
    "node_modules/.bin/supabase",
    ["status", "--output-format", "json"],
    { encoding: "utf-8" },
  );

  return localEndpoints(status, process.cwd(), branch);
}

export async function openDatabase(url: string): Promise<Client> {
  const client = new Client({
    connectionString: url,
    connectionTimeoutMillis: 5000,
    statement_timeout: 600_000,
    lock_timeout: 5000,
  });

  await client.connect();

  try {
    const { rows } = await client.query<{ locked: boolean }>(
      "select pg_try_advisory_lock(hashtext('bsb-customer-benchmark')) as locked",
    );

    if (!rows[0]?.locked) {
      throw new Error("Another customer benchmark owns this stack.");
    }

    return client;
  } catch (error) {
    await client.end();
    throw error;
  }
}

const first = benchCustomer(1);
const last = benchCustomer(CUSTOMER_VOLUMES["10m"]);
const minOrg = benchTenant(1);
const maxOrg = benchTenant(1000);

async function clearFixture(db: Client) {
  const previous = await db.query<{ last: string | null }>(
    `
    select (select id from public.customers where id between $1 and $2 order by id desc limit 1) as last
    where not exists (
      select from public.customers where id between $1 and $2 and
        (metadata->>'source' is distinct from 'bsb-customer-benchmark' or organization_id not between $3 and $4)
    ) and not exists (
      select from public.organizations where id between $3 and $4 and slug not like 'bsb-customer-benchmark-%'
    ) and not exists (select from public.notes where customer_id between $1 and $2)
      and not exists (select from public.customer_tags where customer_id between $1 and $2)
      and not exists (select from public.locations where customer_id between $1 and $2)
  `,
    [first, last, minOrg, maxOrg],
  );

  const prior = previous.rows[0];

  if (!prior) {
    throw new Error(
      "Other fixture data occupies the benchmark range. Use a dedicated stack.",
    );
  }

  if (prior.last) {
    // Only the rows written during a trial have search documents. Remove those
    // with their normal triggers before deleting the untouched bulk fixture.
    await db.query(
      `delete from public.customers c using better_supabase.search_documents d
      where d.subject_type='customer' and d.subject_id=c.id::text
      and c.id between $1 and $2 and c.metadata->>'source'='bsb-customer-benchmark'`,
      [first, last],
    );
    const end = Number.parseInt(prior.last.slice(-12), 16);

    for (let n = 1; n <= end; n += 100_000) {
      await db.query("begin");
      await db.query(`alter table public.customers disable trigger bsb_search_customer_delete,
        disable trigger bsb_notifications_customer_cascade`);
      await db.query(
        `delete from public.customers where id between $1 and $2
        and metadata->>'source'='bsb-customer-benchmark' and organization_id between $3 and $4`,
        [
          benchCustomer(n),
          benchCustomer(Math.min(n + 99_999, end)),
          minOrg,
          maxOrg,
        ],
      );
      await db.query(`alter table public.customers enable trigger bsb_search_customer_delete,
        enable trigger bsb_notifications_customer_cascade`);
      await db.query("commit");
    }

    await db.query("vacuum public.customers");
  }
}

async function customerIndexes(db: Client) {
  const indexes = await db.query<{
    name: string;
    bytes: number;
    definition: string;
  }>(`
    select i.relname as name, pg_relation_size(i.oid)::float8 as bytes, pg_get_indexdef(i.oid) as definition
    from pg_index x join pg_class i on i.oid=x.indexrelid
    where x.indrelid='public.customers'::regclass and x.indisvalid and x.indisready order by i.relname`);

  for (const name of [
    "customers_pkey",
    "customers_organization_id_name_id_page_idx",
    "customers_name_trgm_idx",
  ]) {
    if (!indexes.rows.some((row) => row.name === name)) {
      throw new Error(`Missing ${name}.`);
    }
  }

  return indexes.rows;
}

interface Fixture {
  verifiedRows: number;
  searchIndex: Awaited<ReturnType<typeof prepareSearch>> | undefined;
  triggers: { name: string; enabled: boolean }[];
  indexes: Awaited<ReturnType<typeof customerIndexes>>;
}

async function prepareSearch(db: Client) {
  const installed = await db.query(
    "select 1 where to_regclass('customer_search.name_keys') is not null",
  );

  const start = performance.now();

  if (!installed.rowCount) {
    await db.query(
      readFileSync("supabase/seeds/scale/indexed-search.sql", "utf-8"),
    );
  }

  const installMs = installed.rowCount ? null : performance.now() - start;

  const index = await db.query<{ bytes: number }>(`
    select pg_total_relation_size('customer_search.name_keys')::float8 as bytes
    where (select relrowsecurity from pg_class where oid = 'customer_search.name_keys'::regclass)
      and (select count(*) = 2 from pg_trigger where tgrelid = 'public.customers'::regclass
        and tgname in ('refresh_customer_keys_insert','refresh_customer_keys_update') and tgenabled = 'O')
      and (select not prosecdef from pg_proc
        where oid = 'public.search_customer_names(uuid,text,integer)'::regprocedure)`);

  if (!index.rows[0]) {
    throw new Error(
      "Expected an invoker RPC, row security and enabled search triggers.",
    );
  }

  await db.query(
    readFileSync("supabase/seeds/scale/indexed-search.test.sql", "utf-8"),
  );

  return { bytes: index.rows[0].bytes, installMs };
}

export async function prepare(
  db: Client,
  plan: CustomerPlan,
  reuse: boolean,
  indexed = false,
): Promise<Fixture> {
  const state =
    await db.query(`select 1 from pg_class where oid='public.customers'::regclass
    and relrowsecurity and current_setting('session_replication_role')='origin'
    and not exists (select from pg_trigger where tgrelid='public.customers'::regclass and tgenabled<>'O')`);

  if (!state.rowCount) {
    throw new Error(
      "Customer benchmarks require RLS and the default trigger state.",
    );
  }

  await customerIndexes(db);

  if (!reuse) {
    await clearFixture(db);

    for (const step of plan.steps) {
      await db.query(
        renderStep(
          readFileSync(`supabase/seeds/scale/${step.file}`, "utf-8"),
          step,
        ),
      );
      console.error(`${step.area}: ${step.to}`);
    }
  }

  await db.query(
    "analyze public.organizations; analyze public.memberships; analyze public.customers",
  );

  const counts = await db.query<{ id: string; rows: number; owned: number }>(
    `
    select organization_id as id, count(*)::int as rows,
      count(*) filter (where id between $1 and $2 and metadata->>'source'='bsb-customer-benchmark')::int as owned
    from public.customers where organization_id between $3 and $4 or id between $1 and $5
    group by organization_id order by organization_id`,
    [first, benchCustomer(plan.rows), minOrg, maxOrg, last],
  );

  const memberships = await db.query(
    `select 1 from public.memberships where
    user_id=$1 and organization_id between $2 and $3`,
    [BENCH_USER, minOrg, benchTenant(plan.tenants)],
  );

  if (
    counts.rows.length !== plan.tenants ||
    memberships.rowCount !== plan.tenants ||
    counts.rows.some(
      (row, i) =>
        row.id !== benchTenant(i + 1) ||
        row.rows !== plan.perTenant ||
        row.owned !== plan.perTenant,
    )
  ) {
    throw new Error("Unexpected customer distribution or missing membership.");
  }

  const searchIndex = indexed ? await prepareSearch(db) : undefined;

  const triggers = await db.query<{ name: string; enabled: boolean }>(`
    select tgname as name, tgenabled in ('O','A') as enabled from pg_trigger
    where tgrelid='public.customers'::regclass and not tgisinternal`);

  if (
    triggers.rows.some((row) => !row.enabled) ||
    !triggers.rows.some((row) => row.name === "bsb_search_customer_update")
  ) {
    throw new Error("Expected enabled customer triggers.");
  }

  return {
    verifiedRows: counts.rows.reduce((total, row) => total + row.rows, 0),
    searchIndex,
    triggers: triggers.rows,
    indexes: await customerIndexes(db),
  };
}

type Resources = Record<string, string | number>;

export async function resources(db: Client): Promise<Resources | undefined> {
  const { rows } =
    await db.query<Resources>(`select version(), pg_database_size(current_database())::float8 as database_bytes,
    pg_table_size('public.customers')::float8 as table_bytes,
    pg_indexes_size('public.customers')::float8 as index_bytes,
    pg_total_relation_size('public.customers')::float8 as total_bytes,
    current_setting('shared_buffers') as shared_buffers, current_setting('work_mem') as work_mem,
    blks_read, blks_hit, temp_bytes, deadlocks, tup_inserted, tup_updated, tup_deleted
    from pg_stat_database where datname=current_database()`);

  return rows[0];
}

interface PgPlan {
  readonly Plan: {
    readonly "Node Type": string;
    readonly "Actual Rows": number;
  };
  readonly "Execution Time": number;
}

type Plans = Record<string, PgPlan | { timeoutMs: number }>;

export async function explain(
  db: Client,
  plan: CustomerPlan,
  indexed = false,
): Promise<Plans> {
  const org = benchTenant(plan.tenants);
  const { anchor, offset } = pageBounds(plan, plan.tenants);

  const select =
    "select id, organization_id, name, status from public.customers where organization_id=$1";

  const order = `order by name,id limit ${PAGE}`;
  const plans: Plans = {};
  await db.query(
    "begin read only; set local role authenticated; set local statement_timeout='60s'",
  );

  try {
    await db.query("select set_config('request.jwt.claims',$1,true)", [
      JSON.stringify({
        role: "authenticated",
        sub: BENCH_USER,
        tenant_id: org,
      }),
    ]);

    for (const [name, sql, params] of [
      ["page", `${select} ${order}`, [org]],
      ["deep", `${select} and name >= $2 ${order}`, [org, benchName(anchor)]],
      ["offset", `${select} ${order} offset $2`, [org, offset]],
      [
        "search",
        `${select} and name ilike $2 ${order}`,
        [org, `%${benchName(anchor)}%`],
      ],
      ...(indexed
        ? [
            [
              "searchIndexed",
              "select * from public.search_customer_names($1, $2, $3)",
              [org, benchName(anchor), PAGE],
            ] as const,
            [
              "searchCandidates",
              `select distinct k.customer_id from customer_search.name_keys k
               where k.organization_id = $1 and k.fragment = any(
                 array(select substr(lower($2), i, 7) from generate_series(1, 7) i)
               )`,
              [org, benchName(anchor)],
            ] as const,
          ]
        : []),
      [
        "count",
        "select count(*) from public.customers where organization_id=$1",
        [org],
      ],
    ] as const) {
      await db.query("savepoint measurement");

      try {
        const result = await db.query<{ "QUERY PLAN": [PgPlan] }>(
          `explain (analyze, buffers, settings, format json) ${sql}`,
          [...params],
        );

        plans[name] = result.rows[0]!["QUERY PLAN"][0];
      } catch (error) {
        if (!(
          error instanceof Error &&
          "code" in error &&
          error.code === "57014"
        )) {
          throw error;
        }

        await db.query("rollback to measurement");
        plans[name] = { timeoutMs: 60_000 };
      }
    }
  } finally {
    await db.query("rollback");
  }

  return plans;
}
