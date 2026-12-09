import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.suppliers (id uuid primary key, organization_id uuid not null);`;

/**
 * Lite migrates and seeds PGlite in process; booting takes a second or more, so
 * each layout boots once, before its tests.
 */
const BOOT = { timeout: 120_000 };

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

/** The schema and data files of a layout, ready for `boot`. */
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

/**
 * A product, variant and location in the first organization, as the service
 * role. `code` keeps the codes apart where tests share a database.
 */
const setupOf = (code = ""): string => `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${TENANT}', null, 'Tee${code}', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE${code}', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_location := (better_supabase.upsert_location('${TENANT}', null, 'WH${code}', 'Warehouse', 'warehouse') ->> 'id')::uuid;`;

const SETUP = setupOf();

/** A PGlite database with the files of `layout` migrated and seeded. */
async function boot(layout: BlockSqlLayout): Promise<PgliteConnection> {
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

  const { schema, data } = filesOf(layout);

  await migrateLite(connection, [ROLES, ...schema]);

  for (const sql of data) {
    await connection.driver.exec(sql);
  }

  return connection;
}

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

  it("grants clear_reorder_supplier to the service role only, with no api wrapper", () => {
    const sql = renderBlocks(["catalog", "inventory", "outbox"], {
      modules: { inventory: { api: { schema: "api" } } },
      subjects: SUBJECTS,
    })
      .filter((file) => file.module === "inventory")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toMatch(
      /grant execute on function "better_supabase"\."clear_reorder_supplier"\(text, text, uuid\) to "?service_role"?;/u,
    );
    expect(sql).not.toMatch(
      /grant execute on function "better_supabase"\."clear_reorder_supplier"\([^)]*\) to [^;]*authenticated/u,
    );
    expect(sql).not.toContain(
      'create or replace function "api"."clear_reorder_supplier"',
    );
    expect(sql).toContain(
      'create or replace function "api"."clear_level_reorder"',
    );
  });

  it("checks a supplier of a registered record type in its organization", () => {
    const schema = sqlOf(layoutOf({}), "schema");

    expect(schema).toContain("INVENTORY_SUPPLIER_NOT_FOUND");
    expect(schema).toContain("clear_reorder_supplier");
  });
});

describe("reorder checks in Postgres", BOOT, () => {
  // One database per layout: with the checks, without them (shared by the
  // supplier tests), and without them for the test that adds them later.
  let withChecks: PgliteConnection | undefined;
  let variant: PgliteConnection | undefined;
  let before: PgliteConnection | undefined;

  const run = async (
    connection: PgliteConnection | undefined,
    statements: readonly string[],
  ): Promise<void> => {
    for (const sql of statements) {
      await connection?.driver.exec(sql);
    }
  };

  beforeAll(async () => {
    withChecks = await boot(checked);
    variant = await boot(layoutOf({ reorder: "variant" }));
    before = await boot(layoutOf({ reorder: "variant" }));
  }, BOOT.timeout);

  afterAll(async () => {
    for (const connection of [withChecks, variant, before]) {
      await connection?.close();
    }
  });

  it("refuses a setting the checks break, at a level and variant-wide", async () => {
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

    await run(withChecks, [check]);

    expect(withChecks).toBeDefined();
  });

  it("keeps a check not valid while a row breaks it, and validates it once fixed", async () => {
    // The install before the option: a level whose maximum is under its point.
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

    await run(before, [
      bad,
      ...statements,
      validation,
      verify,
      validation,
      verifyFixed,
    ]);

    expect(before).toBeDefined();
  });

  it("checks the supplier, and clears settings only in the caller's organization", async () => {
    const supplier = "33333333-3333-4333-8333-333333333333";
    const foreign = "44444444-4444-4444-8444-444444444444";

    // The manager …a1 holds inventory.manage in the first tenant, …c1 in the
    // other one.
    const stub = `create or replace function better_supabase.member_can(member uuid, tenant uuid, permission text)
returns boolean language sql stable as $$
  select permission in ('inventory.manage', 'inventory.read')
    and ((member = '00000000-0000-4000-8000-0000000000a1' and tenant = '${TENANT}')
      or (member = '00000000-0000-4000-8000-0000000000c1' and tenant = '${OTHER}'))
$$;
insert into public.suppliers values ('${supplier}', '${TENANT}'), ('${foreign}', '${OTHER}');`;

    const check = `do $$
${DECLARE}
begin
${SETUP}
  ${refuses(`better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', '${foreign}')`, "INVENTORY_SUPPLIER_NOT_FOUND")}
  ${refuses("better_supabase.set_reorder_supplier(v_variant, null, 'supplier', gen_random_uuid()::text)", "INVENTORY_SUPPLIER_NOT_FOUND")}
  ${refuses("better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', 'not-a-uuid')", "INVENTORY_SUPPLIER_NOT_FOUND")}
  perform better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', '${supplier}');
  perform better_supabase.set_reorder_quantity(v_variant, null, 4);
  perform better_supabase.set_reorder_point(v_variant, v_location, 3);

  -- Another organization's manager gets the answer of a record that doesn't exist.
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000c1"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000c1', true);
  ${refuses("better_supabase.clear_level_reorder(v_variant, v_location)", "INVENTORY_LOCATION_NOT_FOUND")}
  ${refuses("better_supabase.clear_level_reorder(v_variant, gen_random_uuid())", "INVENTORY_LOCATION_NOT_FOUND")}
  ${refuses("better_supabase.clear_variant_reorder(v_variant)", "INVENTORY_VARIANT_NOT_FOUND")}
  ${refuses("better_supabase.clear_variant_reorder(gen_random_uuid())", "INVENTORY_VARIANT_NOT_FOUND")}

  -- The manager clears a level, which keeps its stock, and the variant-wide row.
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000a1"}', true);
  perform set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a1', true);
  if not better_supabase.clear_level_reorder(v_variant, v_location) then
    raise exception 'the level was not cleared';
  end if;
  if (select reorder_point is not null or reorder_supplier_id is not null from better_supabase.stock_levels where variant_id = v_variant) then
    raise exception 'the level kept its setting';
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
end $$;`;

    await run(variant, [stub, check]);

    expect(variant).toBeDefined();
  });

  it("clears a deleted supplier from a definer trigger, only in its organization", async () => {
    // The supplier test before this one runs on the same database.
    const supplier = "55555555-5555-4555-8555-555555555555";

    // The app's trigger: security definer, so it runs clear_reorder_supplier
    // whatever the deleting session's role, scoped to the deleted row's
    // organization.
    const app = `create function public.clear_deleted_supplier() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform better_supabase.clear_reorder_supplier('supplier', old.id::text, old.organization_id);
  return old;
end;
$$;
create trigger suppliers_clear_reorder after delete on public.suppliers
for each row execute function public.clear_deleted_supplier();
grant select, delete on public.suppliers to authenticated;
insert into public.suppliers values ('${supplier}', '${TENANT}');`;

    const check = `do $$
${DECLARE}
  v_other_product uuid;
  v_other_variant uuid;
  v_other_location uuid;
  v_state text;
begin
${setupOf("-T")}
  v_other_product := (better_supabase.upsert_product('${OTHER}', null, 'Cap', null, null, 'physical') ->> 'id')::uuid;
  v_other_variant := (better_supabase.upsert_variant(v_other_product, null, 'CAP', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_other_location := (better_supabase.upsert_location('${OTHER}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  perform better_supabase.set_reorder_supplier(v_variant, v_location, 'supplier', '${supplier}');
  perform better_supabase.set_reorder_supplier(v_variant, null, 'supplier', '${supplier}');
  -- A type outside config.recordTypes, with the same id in both organizations.
  perform better_supabase.set_reorder_supplier(v_other_variant, v_other_location, 'vendor', 'v-1');
  perform better_supabase.set_reorder_supplier(v_variant, null, 'vendor', 'v-1');

  -- A signed-in session can't execute it at all: Postgres refuses the call.
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000a1"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  set local role authenticated;
  begin
    perform better_supabase.clear_reorder_supplier('vendor', 'v-1', null);
    raise exception 'a signed-in session cleared a supplier';
  exception when insufficient_privilege then
    get stacked diagnostics v_hint = pg_exception_hint, v_message = message_text;
    if v_hint <> '' or v_message not like 'permission denied for function%' then
      raise exception 'refused by the function body: % (%)', v_message, v_hint;
    end if;
  end;

  -- Deleting the supplier as that session runs the definer trigger.
  delete from public.suppliers where id = '${supplier}';
  reset role;
  if exists (select 1 from better_supabase.stock_levels where variant_id = v_variant and reorder_supplier_type = 'supplier')
    or exists (select 1 from better_supabase.stock_reorder_settings where variant_id = v_variant and reorder_supplier_type = 'supplier') then
    raise exception 'the trigger left the deleted supplier';
  end if;

  -- The tenant argument leaves another organization's rows with the same id.
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  if better_supabase.clear_reorder_supplier('vendor', 'v-1', '${TENANT}') <> 1 then
    raise exception 'the tenant clear changed another count';
  end if;
  select reorder_supplier_id into v_state from better_supabase.stock_levels where variant_id = v_other_variant;
  if v_state is distinct from 'v-1' then
    raise exception 'the tenant clear reached the other organization';
  end if;
  if better_supabase.clear_reorder_supplier('vendor', 'v-1') <> 1 then
    raise exception 'the unscoped clear missed the other organization';
  end if;
end $$;`;

    await run(variant, [app, check]);

    expect(variant).toBeDefined();
  });
});
