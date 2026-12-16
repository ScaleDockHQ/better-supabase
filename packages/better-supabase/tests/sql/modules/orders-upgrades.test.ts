import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { moduleContext } from "../../../src/sql/module-context.ts";
import { SQL_MODULES, resolveBlocks } from "../../../src/sql/registry.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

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
create schema shop;
`;

/**
 * Puts the payments back to version 6, with a check of the app that sorts
 * first.
 */
const before = (table: string): string => `
alter table ${table} disable trigger all;
do $$
declare
  v_check name := (select conname from pg_constraint where conrelid = '${table}'::regclass and pg_get_constraintdef(oid) like '%requires_action%');
begin
  execute format('alter table ${table} drop constraint %I', v_check);
  execute format('alter table ${table} add constraint %I check (status in (''requires_action'', ''processing'', ''authorized'', ''succeeded'', ''failed'', ''canceled''))', v_check);
end;
$$;
alter table ${table} add column note text default 'changed their mind';
alter table ${table} add constraint a_note check (status <> 'canceled' or note is not null);
insert into ${table} (tenant_id, order_id, provider, reference, status, currency, amount)
select '${TENANT}', gen_random_uuid(), 'stripe', s, s, 'EUR', 100 from unnest(array['succeeded', 'canceled']) s;
alter table ${table} enable trigger all;`;

const after = (table: string): string => `
do $$
declare
  v_rows text := (select string_agg(status, ' ' order by status) from ${table});
  v_checks text := (select string_agg(conname || case when pg_get_constraintdef(oid) like '%''cancelled''%' then ' new' else ' old' end, ', ' order by conname)
    from pg_constraint where conrelid = '${table}'::regclass and pg_get_constraintdef(oid) ~ 'cancell?ed');
begin
  if v_rows <> 'cancelled succeeded' then
    raise exception 'payments: %', v_rows;
  end if;
  if v_checks !~ '^a_note old, [a-z_]+_status_check new$' then
    raise exception 'checks: %', v_checks;
  end if;
end;
$$;`;

describe("the orders upgrade from 6", { timeout: 60_000 }, () => {
  it.each([
    ["the block's own table", {}, "better_supabase.order_payments"],
    [
      "a renamed table in another schema",
      { orders: { schema: "shop", tables: { payments: "shop.settlements" } } },
      "shop.settlements",
    ],
  ] as const)(
    "renames the stored payments of %s and leaves a check of the app",
    async (_name, modules, table) => {
      const layout: BlockSqlLayout = {
        modules: {
          // PGlite has no pgmq.
          queue: { options: { backend: "table" } },
          ...modules,
        },
      };

      const installed = resolveBlocks(["orders"], layout).map(
        ({ name }) => name,
      );

      const files = renderBlocks(installed, layout);

      const sql = (kind: string): string[] =>
        files.filter((file) => file.kind === kind).map((file) => file.contents);

      const step =
        SQL_MODULES["orders"]?.upgrades
          ?.find(({ from }) => from === 6)
          ?.sql(moduleContext("orders", layout, installed)) ?? "";

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [ROLES, ...sql("schema")],
        // A second run finds nothing left to rename.
        seed: [
          ...sql("data"),
          before(table),
          step,
          after(table),
          step,
          after(table),
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
