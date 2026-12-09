import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const OUTSIDER = "00000000-0000-4000-8000-0000000000a1";
const READER = "00000000-0000-4000-8000-0000000000b1";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.suppliers (id uuid primary key, organization_id uuid not null);`;

/** Migrating and seeding PGlite in process takes several seconds, once per file. */
const BOOT = { timeout: 120_000 };

/** Every function a signed-in caller reaches with a record id, called on `$id`. */
const CALLS: Readonly<Record<string, readonly string[]>> = {
  location: [
    "set_location_active($id, false)",
    "delete_location($id)",
    "set_location_address($id, '{}'::jsonb)",
    "adjust_stock(v.variant, $id, 1, 'receipt', null)",
    "count_stock(v.variant, $id, 1, null)",
    "reserve_stock(v.variant, $id, 1, 'cart', 'c-2', null)",
    "upsert_bin($id, null, 'B1', 'Bin', false, true)",
    "set_reorder_point(v.variant, $id, 5)",
    "set_reorder_quantity(v.variant, $id, 5)",
    "set_reorder_maximum(v.variant, $id, 5)",
    "set_reorder_supplier(v.variant, $id, 'supplier', null)",
    "clear_level_reorder(v.variant, $id)",
    "stock_detail(v.variant, $id)",
    "pick_serials(v.variant, $id, 1)",
  ],
  variant: [
    "set_reorder_point($id, null, 5)",
    "set_reorder_quantity($id, null, 5)",
    "clear_variant_reorder($id)",
    "set_stock_item($id, null, null, null, null, null, null)",
    "upsert_lot($id, 'L1', null)",
    "stock_valuation($id)",
  ],
  allocation: [
    "fulfill_allocation($id, 1)",
    "restore_allocation($id, 1)",
    "release_allocation($id)",
    "transfer_allocation($id, 'order', 'o-2')",
  ],
  count: [
    "record_count_line($id, '{}'::jsonb)",
    "post_stock_count($id)",
    "cancel_stock_count($id)",
  ],
  reservation: ["commit_reservation($id)", "release_reservation($id)"],
  transfer: [
    "ship_transfer($id)",
    "receive_transfer($id)",
    "cancel_transfer($id)",
  ],
  purchase_order: [
    "place_purchase_order($id)",
    "receive_purchase_order($id, '[]'::jsonb)",
    "cancel_purchase_order_quantity($id, '[]'::jsonb)",
    "cancel_purchase_order($id)",
    "purchase_order_tax_lines($id)",
  ],
  requisition: [
    "decide_purchase_requisition($id, true)",
    "get_purchase_requisition($id)",
    "purchase_order_from_requisitions(array[$id])",
  ],
};

/** Functions that only read, so a reader of the organization may call them. */
const READS = new Set([
  "stock_detail",
  "pick_serials",
  "stock_valuation",
  "purchase_order_tax_lines",
  "get_purchase_requisition",
]);

const nameOf = (call: string): string => call.slice(0, call.indexOf("("));

/** The schema and data files of the inventory block, ready for `liteStack`. */
function files(): { readonly schema: string[]; readonly data: string[] } {
  const rendered = renderBlocks(["catalog", "inventory", "outbox"], {
    modules: { inventory: { options: { reorder: "variant" } } },
    subjects: {
      supplier: { table: "public.suppliers", tenant: "organization_id" },
    },
  });

  return {
    schema: rendered
      .filter((file) => file.kind === "schema")
      .map((file) =>
        file.contents.replaceAll(
          /^create extension[^;]*btree_gist[^;]*;$/gimu,
          "",
        ),
      ),
    data: rendered
      .filter((file) => file.kind === "data")
      .map((f) => f.contents),
  };
}

// The outsider holds every permission in the first organization and none in the
// other; the reader holds inventory.read in the other organization only.
const STUB = `create or replace function better_supabase.member_can(member uuid, tenant uuid, permission text)
returns boolean language sql stable as $$
  select (member = '${OUTSIDER}' and tenant = '${TENANT}')
    or (member = '${READER}' and tenant = '${OTHER}' and permission = 'inventory.read')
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

create table public.foreign_ids (kind text primary key, id uuid not null);`;

// One record of each kind in the other organization.
const SETUP = `do $$
declare
  v_product uuid;
  v_variant uuid;
  v_location uuid;
  v_to uuid;
  v_po uuid;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v_product := (better_supabase.upsert_product('${OTHER}', null, 'Tee', null, null, 'physical') ->> 'id')::uuid;
  v_variant := (better_supabase.upsert_variant(v_product, null, 'TEE', '{}'::uuid[], null, null, null, true, false) ->> 'id')::uuid;
  v_location := (better_supabase.upsert_location('${OTHER}', null, 'WH', 'Warehouse', 'warehouse') ->> 'id')::uuid;
  v_to := (better_supabase.upsert_location('${OTHER}', null, 'ST', 'Store', 'store') ->> 'id')::uuid;
  perform better_supabase.adjust_stock(v_variant, v_location, 10, 'receipt', null);
  v_po := (better_supabase.upsert_purchase_order('${OTHER}', null, v_location, null, null, 'EUR', null,
    jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1, 'unitCost', '1')), null) ->> 'id')::uuid;
  insert into public.foreign_ids values
    ('variant', v_variant),
    ('location', v_location),
    ('allocation', (better_supabase.allocate_stock('${OTHER}', v_variant, v_location, 1, 'quote', 'q-1', 'l-1') ->> 'id')::uuid),
    ('count', (better_supabase.open_stock_count('${OTHER}', v_location) ->> 'id')::uuid),
    ('reservation', (better_supabase.reserve_stock(v_variant, v_location, 1, 'cart', 'c-1', null) ->> 'id')::uuid),
    ('transfer', (better_supabase.create_transfer('${OTHER}', v_location, v_to,
      jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1)), null) ->> 'id')::uuid),
    ('purchase_order', v_po),
    ('requisition', (better_supabase.request_purchase('${OTHER}', v_location,
      jsonb_build_array(jsonb_build_object('variantId', v_variant, 'quantity', 1))) ->> 'id')::uuid);
end $$;`;

const signIn = (user: string): string => `
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', '${user}')::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

/**
 * The call `call` on record id SQL `id`, with `v.variant` bound to the other
 * variant.
 */
const bind = (call: string, id: string): string =>
  `better_supabase.${call
    .replaceAll("'", "''")
    .replaceAll("$id", `''' || ${id} || '''::uuid`)
    .replaceAll("v.variant", "''' || v_variant || '''::uuid")}`;

/** A PL/pgSQL block that runs `checks` as `user`, with the other variant bound. */
const asUser = (user: string, checks: readonly string[]): string => `do $$
declare
  v_variant uuid := (select id from public.foreign_ids where kind = 'variant');
  v_foreign text;
  v_missing text;
  v_answer text;
begin
${signIn(user)}
${checks.join("\n")}
end $$;`;

const foreignId = (kind: string): string =>
  `(select id from public.foreign_ids where kind = '${kind}')`;

/** Fails unless another organization's record and a random id answer alike. */
const hides = (kind: string, call: string): string => `
  v_foreign := public.answer('${bind(call, foreignId(kind))}');
  v_missing := public.answer('${bind(call, "gen_random_uuid()")}');
  if v_foreign is distinct from v_missing
      or v_missing not like (case when '${nameOf(call)}' in ('delete_location', 'release_reservation') then 'returned' else 'P0002 INVENTORY_%_NOT_FOUND %' end) then
    raise exception '${nameOf(call)}: another organization''s ${kind} answered "%", a missing one "%"', v_foreign, v_missing;
  end if;`;

/** Fails unless a reader of the organization gets INVENTORY_FORBIDDEN. */
const forbids = (kind: string, call: string): string => `
  v_answer := public.answer('${bind(call, foreignId(kind))}');
  if v_answer not like '42501 INVENTORY_FORBIDDEN %' then
    raise exception '${nameOf(call)}: a reader got "%"', v_answer;
  end if;`;

describe("inventory records of another organization", BOOT, () => {
  let connection: PgliteConnection | undefined;

  const run = async (sql: string): Promise<void> => {
    await connection?.driver.exec(sql);
  };

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const { schema, data } = files();

    await migrateLite(connection, [ROLES, ...schema]);

    for (const sql of [...data, STUB, SETUP]) {
      await connection.driver.exec(sql);
    }
  }, BOOT.timeout);

  afterAll(async () => {
    await connection?.close();
  });

  const kinds = Object.entries(CALLS);

  it.each(kinds)(
    "answers a caller who can't read the organization's %s as if it didn't exist",
    async (kind, calls) => {
      await run(
        asUser(
          OUTSIDER,
          calls.map((call) => hides(kind, call)),
        ),
      );

      expect(connection).toBeDefined();
    },
  );

  it.each(kinds)(
    "answers a reader without the write permission on a %s with INVENTORY_FORBIDDEN",
    async (kind, calls) => {
      await run(
        asUser(
          READER,
          calls
            .filter((call) => !READS.has(nameOf(call)))
            .map((call) => forbids(kind, call)),
        ),
      );

      expect(connection).toBeDefined();
    },
  );
});
