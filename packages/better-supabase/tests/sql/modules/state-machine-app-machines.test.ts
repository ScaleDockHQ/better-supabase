import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { SubjectsConfig } from "../../../src/config/types/subjects.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";
import type { LiteStack } from "../../../src/testing/lite.ts";

import { recordedMachines } from "../../../src/sql/machine-events.ts";
import { resolveBlocks } from "../../../src/sql/registry.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const MOVES = {
  column: "status",
  initial: "draft",
  transitions: { draft: ["sent"], sent: ["accepted"], accepted: ["draft"] },
};

/**
 * Three machines of the app next to blocks that declare a status of their own:
 * `quote` on the quotes block's table, which only `recordTypes` names, `sale`
 * on the orders block's table under another name than the block's record, and
 * `invoice` on a table of the app although the invoices block has that record.
 */
const LAYOUT: BlockSqlLayout = {
  subjects: {
    quote: { table: "better_supabase.quotes", tenant: "tenant_id" },
  } satisfies SubjectsConfig,
  modules: {
    // PGlite has no pgmq.
    queue: { options: { backend: "table" } },
    "state-machine": {
      options: {
        machines: {
          quote: MOVES,
          sale: {
            table: "better_supabase.orders",
            column: "status",
            tenant: "tenant_id",
            initial: "draft",
            transitions: { draft: ["confirmed"], confirmed: ["draft"] },
          },
          invoice: {
            ...MOVES,
            table: "public.invoices",
            tenant: "organization_id",
          },
        },
      },
    },
  },
};

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.digest(data bytea, type text) returns bytea
language sql immutable as $$ select sha256(data) $$;
create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  status text not null default 'draft'
);
`;

const CHECK = `
do $$
declare
  v_quote uuid;
  v_events text;
  v_history text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_quote := (better_supabase.create_quote('${TENANT}', '{"title": "Hosting", "currency": "EUR"}'::jsonb, '[]'::jsonb) ->> 'id')::uuid;
  -- The app's machine lets an accepted quote go back to a draft, the block's doesn't.
  update better_supabase.quotes set status = 'sent' where id = v_quote;
  update better_supabase.quotes set status = 'accepted' where id = v_quote;
  update better_supabase.quotes set status = 'draft' where id = v_quote;
  insert into better_supabase.orders (tenant_id, number, sequence, currency, status) values ('${TENANT}', 'SO-1', 1, 'EUR', 'draft');
  update better_supabase.orders set status = 'confirmed';
  insert into public.invoices (organization_id) values ('${TENANT}');
  update public.invoices set status = 'sent';

  select string_agg(e.type || ' ' || (e.payload ->> 'from') || '>' || (e.payload ->> 'to'), ', ' order by e.position) into v_events
  from better_supabase.outbox_events e where e.type like '%.status_changed';
  if v_events is distinct from 'quote.status_changed draft>sent, quote.status_changed sent>accepted, quote.status_changed accepted>draft, '
    || 'sale.status_changed draft>confirmed, invoice.status_changed draft>sent' then
    raise exception 'events: %', v_events;
  end if;

  select string_agg(x.name || ' ' || x.n, ', ' order by x.name) into v_history
  from (select h.subject_type as name, count(*) as n from better_supabase.status_history h group by h.subject_type) x;
  if v_history is distinct from 'invoice 1, quote 3, sale 1' then
    raise exception 'history: %', v_history;
  end if;
end;
$$;`;

const RUN = `create function public.run_sql(body text) returns void
language plpgsql security definer as $$ begin execute body; end; $$;`;

/** Lite migrates and seeds PGlite in process. */
const BOOT = { timeout: 120_000 };

describe("an app's machine next to a block's own", BOOT, () => {
  let stack: LiteStack;

  beforeAll(async () => {
    const installed = resolveBlocks(
      ["quotes", "orders", "invoices", "state-machine", "outbox"],
      LAYOUT,
    ).map(({ name }) => name);

    const files = renderBlocks(installed, LAYOUT);

    // A machine on a block's table needs that table, so it goes last.
    const late = (text: string): number =>
      text.includes(`create table "better_supabase"."status_history"`) ? 1 : 0;

    const sql = (kind: string): string[] =>
      files.filter((file) => file.kind === kind).map((file) => file.contents);

    stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...sql("schema").toSorted((x, y) => late(x) - late(y)),
      ],
      seed: [...sql("data"), RUN],
    });
  }, BOOT.timeout);

  afterAll(() => stack.close());

  it("records each change once, and its own moves count", async () => {
    const { error } = await stack.admin.rpc("run_sql", { body: CHECK });

    expect(error).toBeNull();
  });

  const names = (layout: BlockSqlLayout): readonly string[] =>
    recordedMachines(layout, ["quotes", "contracts", "posts", "state-machine"])
      .names;

  const on = (table: string) => ({
    ...MOVES,
    table,
    tenant: "organization_id",
  });

  const machines = (
    tables: Readonly<Record<string, string>>,
    modules: BlockSqlLayout["modules"] = {},
  ): BlockSqlLayout => ({
    modules: {
      ...modules,
      "state-machine": {
        options: {
          machines: Object.fromEntries(
            Object.entries(tables).map(([name, table]) => [name, on(table)]),
          ),
        },
      },
    },
  });

  it("leaves an event to the block only for the table the block records", () => {
    expect(
      names(
        machines({
          quote: "better_supabase.quotes",
          contract: "better_supabase.contracts",
          post: "better_supabase.posts",
        }),
      ),
    ).toEqual([]);
    expect(
      names(
        machines({
          quote: "public.quotes",
          contract: "public.contracts",
          post: "posts",
        }),
      ),
    ).toEqual(["quote", "contract", "post"]);
  });

  it("records for a block the app writes itself", () => {
    const tables = { quote: "app.quotes", post: "app.posts" };

    expect(
      names(
        machines(tables, {
          quotes: { mode: "custom", tables: { quotes: "app.quotes" } },
          posts: { mode: "custom", tables: { posts: "app.posts" } },
        }),
      ),
    ).toEqual(["quote", "post"]);
  });

  it("records for an adopted table without the block's tenant column", () => {
    const modules = { quotes: { tables: { quotes: "public.offers" } } };
    const layout = machines({ quote: "public.offers" }, modules);

    expect(names(layout)).toEqual([]);
    expect(
      names({
        ...layout,
        ownTables: { "public.offers": "supabase/schemas/offers.sql" },
        ownColumns: { "public.offers": ["id", "organization_id", "status"] },
      }),
    ).toEqual(["quote"]);
  });
});
