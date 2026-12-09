import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const FIRST = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const SECOND = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists app;
create table app.companies (id uuid primary key, tenant_id uuid not null, name text not null);`;

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const schemaOf = (modules: readonly string[]): readonly string[] =>
  renderBlocks(modules, {
    subjects: { company: { table: "app.companies", idType: "uuid" } },
  })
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

const ASSETS: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(["assets"])],
  seed: [
    `insert into app.companies values ('${FIRST}', '${TENANT}', 'First farm'), ('${SECOND}', '${TENANT}', 'Second farm');`,
  ],
};

const db = liteLayouts([ASSETS]);

// Runs body in a block with v_tractor, an asset of TENANT, and v_row, a jsonb.
const check = (body: string): string => `do $$
declare
  v_tractor uuid;
  v_loader uuid;
  v_copy uuid;
  v_row jsonb;
  v_history jsonb;
  v_state text;
  v_hint text;
begin
  insert into better_supabase.assets (tenant_id, kind, name, ownership)
  values ('${TENANT}', 'tractor', 'Tractor 1', 'stock')
  returning id into v_tractor;
${body}
end $$;`;

// Raises unless statement fails with hint.
const fails = (statement: string, hint: string): string => `
  begin
    ${statement};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % %: %', v_state, v_hint, sqlerrm;
    end if;
  end;`;

describe("asset ownership, parts and merges", () => {
  it("sells from stock, buys back and sells again with the owner history kept", async () => {
    await db.run(
      ASSETS,
      check(`
  v_row := better_supabase.transfer_asset(v_tractor, 'customer', 'company', '${FIRST}', 'Sold');
  if v_row ->> 'ownership' <> 'customer' or v_row ->> 'assigneeId' <> '${FIRST}' then
    raise exception 'first sale: %', v_row;
  end if;
  v_row := better_supabase.transfer_asset(v_tractor, 'trade_in', null, null, 'Bought back');
  if v_row ->> 'ownership' <> 'trade_in' or v_row ->> 'assigneeId' is not null then
    raise exception 'buy-back: %', v_row;
  end if;
  v_row := better_supabase.transfer_asset(v_tractor, 'customer', 'company', '${SECOND}');
  v_history := better_supabase.asset_assignment_history(v_tractor);
  -- One transaction has one now(), so the two assignments tie on assignedAt:
  -- check them by holder, not by position.
  if jsonb_array_length(v_history) <> 2
      or not exists (
        select 1 from jsonb_array_elements(v_history) e
        where e ->> 'assigneeId' = '${SECOND}' and e ->> 'releasedAt' is null and e ->> 'ownership' = 'customer'
      )
      or not exists (
        select 1 from jsonb_array_elements(v_history) e
        where e ->> 'assigneeId' = '${FIRST}' and e ->> 'releasedAt' is not null
          and e ->> 'ownership' = 'customer' and e ->> 'note' = 'Sold'
      ) then
    raise exception 'history: %', v_history;
  end if;`),
    );
  });

  it("refuses an owner for stock, an unknown ownership and a retired asset", async () => {
    await db.run(
      ASSETS,
      check(`
${fails(`perform better_supabase.transfer_asset(v_tractor, 'stock', 'company', '${FIRST}')`, "ASSETS_OWNERSHIP_INVALID")}
${fails("perform better_supabase.transfer_asset(v_tractor, 'borrowed')", "ASSETS_OWNERSHIP_INVALID")}
${fails(`perform better_supabase.transfer_asset(v_tractor, 'customer', 'company', null)`, "ASSETS_ASSIGNEE_INVALID")}
  update better_supabase.assets set status = 'retired' where id = v_tractor;
${fails(`perform better_supabase.transfer_asset(v_tractor, 'customer', 'company', '${FIRST}')`, "ASSETS_RETIRED")}`),
    );
  });

  it("fits a loader to a tractor, lists it as a part and refuses a cycle", async () => {
    await db.run(
      ASSETS,
      check(`
  insert into better_supabase.assets (tenant_id, kind, name)
  values ('${TENANT}', 'implement', 'Front loader')
  returning id into v_loader;
  v_row := better_supabase.set_asset_parent(v_loader, v_tractor);
  if v_row ->> 'parentId' <> v_tractor::text then
    raise exception 'parent: %', v_row;
  end if;
  v_row := better_supabase.get_asset(v_tractor);
  if jsonb_array_length(v_row -> 'parts') <> 1 or v_row -> 'parts' -> 0 ->> 'id' <> v_loader::text then
    raise exception 'parts: %', v_row -> 'parts';
  end if;
${fails("perform better_supabase.set_asset_parent(v_tractor, v_loader)", "ASSETS_PARENT_CYCLE")}
${fails("perform better_supabase.set_asset_parent(v_tractor, v_tractor)", "ASSETS_PARENT_CYCLE")}
  insert into better_supabase.assets (tenant_id, kind, name)
  values ('${OTHER}', 'tractor', 'Elsewhere');
${fails(`perform better_supabase.set_asset_parent(v_loader, (select id from better_supabase.assets where tenant_id = '${OTHER}'))`, "ASSETS_PARENT_NOT_FOUND")}
  v_row := better_supabase.set_asset_parent(v_loader, null);
  if v_row ->> 'parentId' is not null then
    raise exception 'detach: %', v_row;
  end if;`),
    );
  });

  it("moves the owner and the owner history to the company a merge keeps", async () => {
    await db.run(
      ASSETS,
      check(`
  perform better_supabase.transfer_asset(v_tractor, 'customer', 'company', '${SECOND}');
  perform better_supabase.assets_subject_merge('app.companies', '${FIRST}', '${SECOND}');
  v_row := better_supabase.get_asset(v_tractor);
  if v_row ->> 'assigneeId' <> '${FIRST}' then
    raise exception 'owner after merge: %', v_row;
  end if;
  if exists (select 1 from better_supabase.asset_assignments a where a.assignee_id = '${SECOND}') then
    raise exception 'an assignment still names the merged company';
  end if;`),
    );
  });

  it("dates a transfer in the past and refuses a future date", async () => {
    await db.run(
      ASSETS,
      check(`
  update better_supabase.asset_assignments set assigned_at = now() - interval '30 days';
  perform better_supabase.transfer_asset(v_tractor, 'customer', 'company', '${FIRST}', null, now() - interval '20 days');
  v_row := better_supabase.transfer_asset(v_tractor, 'customer', 'company', '${SECOND}', null, now() - interval '10 days');
  if not exists (
    select 1 from better_supabase.asset_assignments a
    where a.assignee_id = '${FIRST}' and a.released_at = a.assigned_at + interval '10 days'
  ) then
    raise exception 'backdated history: %', better_supabase.asset_assignment_history(v_tractor);
  end if;
${fails(`perform better_supabase.transfer_asset(v_tractor, 'stock', null, null, null, now() + interval '1 day')`, "ASSETS_TRANSFER_DATE_INVALID")}
${fails(`perform better_supabase.transfer_asset(v_tractor, 'stock', null, null, null, now() - interval '15 days')`, "ASSETS_TRANSFER_DATE_INVALID")}`),
    );
  });

  it("merges a duplicate with its parts and history and refuses a clash", async () => {
    await db.run(
      ASSETS,
      check(`
  insert into better_supabase.assets (tenant_id, kind, name)
  values ('${TENANT}', 'tractor', 'Tractor 1 (copy)')
  returning id into v_copy;
  insert into better_supabase.assets (tenant_id, kind, name, parent_id)
  values ('${TENANT}', 'implement', 'Front loader', v_copy)
  returning id into v_loader;
  perform better_supabase.transfer_asset(v_copy, 'customer', 'company', '${FIRST}', 'Sold');
  v_row := better_supabase.merge_assets(v_tractor, v_copy);
  if (v_row -> 'moved' ->> 'asset_assignments.asset_id')::int <> 1 or (v_row -> 'moved' ->> 'assets.parent_id')::int <> 1 then
    raise exception 'moved: %', v_row -> 'moved';
  end if;
  if exists (select 1 from better_supabase.assets where id = v_copy) then
    raise exception 'the duplicate is still there';
  end if;
  if (select parent_id from better_supabase.assets where id = v_loader) <> v_tractor
      or jsonb_array_length(better_supabase.asset_assignment_history(v_tractor)) <> 1 then
    raise exception 'after merge: %', better_supabase.get_asset(v_tractor);
  end if;
${fails("perform better_supabase.merge_assets(v_tractor, v_tractor)", "ASSETS_MERGE_SAME")}
  insert into better_supabase.assets (tenant_id, kind, name)
  values ('${TENANT}', 'tractor', 'Tractor 1 (again)')
  returning id into v_copy;
  insert into better_supabase.asset_due_checks (tenant_id, asset_id, check_type, interval_days)
  values ('${TENANT}', v_tractor, 'apk', 365), ('${TENANT}', v_copy, 'apk', 365);
${fails("perform better_supabase.merge_assets(v_tractor, v_copy)", "ASSETS_MERGE_CONFLICT")}
  if not exists (select 1 from better_supabase.assets where id = v_copy) then
    raise exception 'a refused merge deleted the duplicate';
  end if;`),
    );
  });
});
