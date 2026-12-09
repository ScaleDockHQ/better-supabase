import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.suppliers (id uuid primary key, organization_id uuid not null);`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

const SUBJECTS = {
  supplier: { table: "public.suppliers", tenant: "organization_id" },
};

const layoutOf = (options: Record<string, unknown>): BlockSqlLayout => ({
  modules: { inventory: { options } },
  subjects: SUBJECTS,
});

const checked = layoutOf({ reorder: "variant", reorderChecks: true });

const sqlOf = (layout: BlockSqlLayout, kind: "schema" | "data"): string =>
  renderBlocks(["catalog", "inventory", "outbox"], layout)
    .filter((file) => file.module === "inventory" && file.kind === kind)
    .map((file) => file.contents)
    .join("\n");

/** The schema and data files of a layout, ready for `liteStack`. */
function filesOf(layout: BlockSqlLayout): {
  readonly schema: readonly string[];
  readonly data: readonly string[];
} {
  const files = renderBlocks(["catalog", "inventory", "outbox"], layout);

  return {
    schema: files
      .filter((file) => file.kind === "schema")
      .map((file) =>
        file.contents.replaceAll(
          /^create extension[^;]*btree_gist[^;]*;$/gimu,
          "",
        ),
      ),
    data: files.filter((file) => file.kind === "data").map((f) => f.contents),
  };
}

/** PL/pgSQL that runs `call` and fails unless it raises with hint `hint`. */
const refuses = (call: string, hint: string): string => `
  v_hint := null;
  v_message := null;
  begin
    perform ${call};
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint, v_message = message_text;
  end;
  if v_hint is distinct from '${hint}' then
    raise exception '% gave % (%)', $q$${call}$q$, v_hint, v_message;
  end if;`;

const SETUP = `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_location := (better_supabase.upsert_location('${TENANT}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;`;

const DECLARE = `declare
  v_product uuid;
  v_variant uuid;
  v_location uuid;
  v_hint text;
  v_message text;`;

describe("reorder checks", () => {
  it("leaves the setters and tables as they were without options.reorderChecks", () => {
    const layout = layoutOf({ reorder: "variant" });

    expect(sqlOf(layout, "schema")).not.toContain("reorder_shape");
    expect(sqlOf(layout, "schema")).not.toContain("INVENTORY_REORDER_INVALID");
    expect(sqlOf(layout, "data")).not.toContain("validate constraint");
  });

  it("adds the checks not valid, and validates them in the data step", () => {
    const schema = sqlOf(checked, "schema");

    for (const name of [
      "bsb_stock_levels_reorder_shape",
      "bsb_stock_levels_reorder_max",
      "bsb_stock_reorder_settings_reorder_shape",
      "bsb_stock_reorder_settings_reorder_max",
    ]) {
      expect(schema).toMatch(
        new RegExp(
          `add constraint "?${name}"?\\n  check \\([^\\n]+\\) not valid;`,
        ),
      );
    }

    expect(sqlOf(checked, "data")).toContain(
      "validate constraint bsb_stock_levels_reorder_shape",
    );
  });

  it("checks a supplier of a registered record type in its organization", () => {
    const schema = sqlOf(layoutOf({}), "schema");

    expect(schema).toContain("INVENTORY_SUPPLIER_NOT_FOUND");
    expect(schema).toContain("clear_reorder_supplier");
  });
});

describe("reorder checks in Postgres", BOOT, () => {
  it("refuses a setting the checks break, at a level and variant-wide", async () => {
    const { schema, data } = filesOf(checked);

    const check = `do $$
${DECLARE}
begin
${SETUP}
  ${refuses("better_supabase.set_reorder_point(v_variant, v_location, 10)", "INVENTORY_REORDER_INVALID")}
  ${refuses("better_supabase.set_reorder_point(v_variant, null, 10)", "INVENTORY_REORDER_INVALID")}
  perform better_supabase.set_reorder_maximum(v_variant, v_location, 20);
  perform better_supabase.set_reorder_point(v_variant, v_location, 10);
  ${refuses("better_supabase.set_reorder_point(v_variant, v_location, 30)", "INVENTORY_REORDER_INVALID")}
  ${refuses("better_supabase.set_reorder_maximum(v_variant, v_location, 5)", "INVENTORY_REORDER_INVALID")}
  ${refuses("better_supabase.set_reorder_maximum(v_variant, v_location, null)", "INVENTORY_REORDER_INVALID")}
  perform better_supabase.set_reorder_quantity(v_variant, v_location, 4);
  perform better_supabase.set_reorder_maximum(v_variant, v_location, null);
  perform better_supabase.set_reorder_quantity(v_variant, null, 4);
  perform better_supabase.set_reorder_point(v_variant, null, 10);
  ${refuses("better_supabase.set_reorder_quantity(v_variant, null, null)", "INVENTORY_REORDER_INVALID")}
  -- Stock moves through a level that holds a valid setting.
  perform better_supabase.adjust_stock(v_variant, v_location, 3, 'receipt', null);
  if (select count(*) from pg_constraint where convalidated and conname in ('bsb_stock_levels_reorder_shape',
      'bsb_stock_levels_reorder_max', 'bsb_stock_reorder_settings_reorder_shape', 'bsb_stock_reorder_settings_reorder_max')) <> 4 then
    raise exception 'checks not validated on empty tables';
  end if;
end $$;`;

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [ROLES, ...schema],
      seed: [...data, check],
    });

    expect(stack.url).not.toBe("");
  });

  it("keeps a check not valid while a row breaks it, and validates it once fixed", async () => {
    // The install before the option: a level whose maximum is under its point.
    const before = filesOf(layoutOf({ reorder: "variant" }));
    const after = sqlOf(checked, "schema");

    const statements = [
      ...after.matchAll(
        /alter table [^;]*reorder_(?:shape|max)[^;]*not valid;/gu,
      ),
    ].map((match) => match[0]);

    expect(statements).toHaveLength(4);

    const bad = `do $$
${DECLARE}
begin
${SETUP}
  perform better_supabase.set_reorder_point(v_variant, v_location, 10);
  perform better_supabase.set_reorder_maximum(v_variant, v_location, 5);
end $$;`;

    const validated = (name: string): string =>
      `(select convalidated from pg_constraint where conname = '${name}')`;

    const verify = `do $$
begin
  if ${validated("bsb_stock_levels_reorder_max")} then
    raise exception 'a check over a breaking row was validated';
  end if;
  if not (${validated("bsb_stock_levels_reorder_shape")} and ${validated("bsb_stock_reorder_settings_reorder_max")}) then
    raise exception 'a check over no breaking row stayed not valid';
  end if;
  -- A not valid check still applies to new writes of the breaking row.
  begin
    update better_supabase.stock_levels set on_hand = on_hand where max_level = 5;
    raise exception 'the breaking row was written';
  exception when check_violation then
    null;
  end;
  update better_supabase.stock_levels set max_level = null, reorder_quantity = 5 where max_level = 5;
end $$;`;

    const verifyFixed = `do $$
begin
  if not (${validated("bsb_stock_levels_reorder_max")} and ${validated("bsb_stock_levels_reorder_shape")}) then
    raise exception 'the fixed checks stayed not valid';
  end if;
end $$;`;

    const validation = sqlOf(checked, "data");

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [ROLES, ...before.schema],
      seed: [
        ...before.data,
        bad,
        ...statements,
        validation,
        verify,
        validation,
        verifyFixed,
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("checks the supplier and clears settings with the manage permission", async () => {
    const { schema, data } = filesOf(layoutOf({ reorder: "variant" }));
    const supplier = "33333333-3333-4333-8333-333333333333";
    const foreign = "44444444-4444-4444-8444-444444444444";

    // The manager holds inventory.manage in the first tenant only.
    const stub = `create or replace function better_supabase.member_can(member uuid, tenant uuid, permission text)
returns boolean language sql stable as $$
  select member = '00000000-0000-4000-8000-0000000000a1' and tenant = '${TENANT}' and permission in ('inventory.manage', 'inventory.read')
$$;
insert into public.suppliers values ('${supplier}', '${TENANT}'), ('${foreign}', '${OTHER}');`;

    const check = `do $$
${DECLARE}
  v_cleared integer;
begin
${SETUP}
  ${refuses(`better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', '${foreign}')`, "INVENTORY_SUPPLIER_NOT_FOUND")}
  ${refuses(`better_supabase.set_reorder_supplier(v_variant, null, 'supplier', gen_random_uuid()::text)`, "INVENTORY_SUPPLIER_NOT_FOUND")}
  ${refuses("better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', 'not-a-uuid')", "INVENTORY_SUPPLIER_NOT_FOUND")}
  perform better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', '${supplier}');
  perform better_supabase.set_reorder_supplier(v_variant, null, 'supplier', '${supplier}');
  -- A type outside config.recordTypes has no table to check.
  perform better_supabase.set_reorder_point(v_variant, v_location, 3);

  -- A signed-in caller may clear only a supplier that is gone.
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000a1"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a1', true);
  ${refuses(`better_supabase.clear_reorder_supplier('supplier', '${supplier}')`, "INVENTORY_SUPPLIER_EXISTS")}
  ${refuses(`better_supabase.clear_reorder_supplier('vendor', 'v1')`, "INVENTORY_FORBIDDEN")}
  delete from public.suppliers where id = '${supplier}';
  v_cleared := better_supabase.clear_reorder_supplier('supplier', '${supplier}');
  if v_cleared <> 2 then
    raise exception 'cleared % settings', v_cleared;
  end if;

  -- Clearing a level keeps the level and its stock; clearing a variant-wide
  -- setting deletes its row.
  perform better_supabase.set_reorder_quantity(v_variant, null, 4);
  if not better_supabase.clear_level_reorder(v_variant, v_location) then
    raise exception 'the level was not cleared';
  end if;
  if (select reorder_point from better_supabase.stock_levels where variant_id = v_variant) is not null then
    raise exception 'the level kept its point';
  end if;
  if not better_supabase.clear_variant_reorder(v_variant) then
    raise exception 'no variant-wide setting to clear';
  end if;
  if exists (select 1 from better_supabase.stock_reorder_settings where variant_id = v_variant) then
    raise exception 'the variant-wide setting stayed';
  end if;
  if better_supabase.clear_variant_reorder(v_variant) then
    raise exception 'a second clear found a setting';
  end if;

  -- Another tenant's manager is refused.
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000c1"}', true);
  perform set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000c1', true);
  ${refuses("better_supabase.clear_level_reorder(v_variant, v_location)", "INVENTORY_FORBIDDEN")}
  ${refuses("better_supabase.clear_variant_reorder(v_variant)", "INVENTORY_FORBIDDEN")}
end $$;`;

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [ROLES, ...schema],
      seed: [...data, stub, check],
    });

    expect(stack.url).not.toBe("");
  });
});
