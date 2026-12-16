import { describe, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const FIRST = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const SECOND = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";
const ELSEWHERE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";
const MEMBER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1";
const KEPT = "cccccccc-cccc-4ccc-8ccc-ccccccccccc1";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

const CUSTOMERS = `create table public.customers (
  id uuid primary key,
  organization_id uuid not null,
  name text not null
);`;

const files = (
  modules: AnyBlocksConfig,
  ownTables: Readonly<Record<string, string>> = {},
) => renderBlocks(["assets"], { modules, ownTables });

// PGlite has no btree_gist, pg_jsonschema or pgmq; the checks here don't use
// what needs them.
const sqlOf = (
  rendered: ReturnType<typeof files>,
  kind: "schema" | "data",
): readonly string[] =>
  rendered
    .filter((file) => file.kind === kind)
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

const OWNER = {
  type: "customer",
  references: "public.customers",
  tenant: "organization_id",
} as const;

// The block's own tables with a typed customer owner and review statuses.
const MANAGED_FILES = files({
  assets: { options: { owner: OWNER, statuses: ["pending", "declined"] } },
});

const MANAGED: LiteLayout = {
  migrations: [ROLES, CUSTOMERS, ...sqlOf(MANAGED_FILES, "schema")],
  seed: [
    `insert into public.customers values ('${FIRST}', '${TENANT}', 'First farm'), ('${SECOND}', '${TENANT}', 'Second farm'), ('${ELSEWHERE}', '${OTHER}', 'Other farm');`,
  ],
};

// The shape of an app that already has its asset table: a customer_id owner,
// enum statuses with a review flow, customer locations without a tree, no
// kind and no holder columns.
const APP = `
create type public.customer_asset_status as enum ('active', 'archived', 'pending', 'declined');
create type public.customer_asset_ownership as enum ('customer', 'stock', 'trade_in', 'loan', 'rental');
create type public.customer_location_kind as enum ('visit', 'billing', 'delivery');

create table public.customer_locations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  customer_id uuid not null references public.customers (id) on delete cascade,
  name text not null,
  kind public.customer_location_kind not null default 'visit',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.customer_assets (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  customer_id uuid references public.customers (id) on delete cascade,
  customer_location_id uuid references public.customer_locations (id) on delete set null,
  serial_number text,
  asset_tag text,
  name text,
  make text,
  model text,
  status public.customer_asset_status not null default 'active',
  ownership public.customer_asset_ownership not null default 'customer',
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (customer_id is not null or ownership <> 'customer')
);`;

const NULL_DEPRECIATION = Object.fromEntries(
  [
    "acquisitionCost",
    "currency",
    "acquiredOn",
    "usefulLifeMonths",
    "residualValue",
    "depreciationMethod",
    "depreciationRateBps",
    "disposedOn",
    "disposalAmount",
  ].map((column) => [column, null]),
);

const ADOPTED: AnyBlocksConfig = {
  assets: {
    tables: {
      assets: "public.customer_assets",
      locations: "public.customer_locations",
      // The app keeps none of these, so the module creates none of them.
      meterReadings: null,
      dueChecks: null,
      vehicles: null,
      identifiers: null,
      depreciations: null,
    },
    columns: {
      assets: {
        tenant: "organization_id",
        location: "customer_location_id",
        owner: "customer_id",
        tag: "asset_tag",
        serial: "serial_number",
        kind: null,
        assigneeType: null,
        assigneeId: null,
        modelYear: null,
        product: null,
        parent: null,
        latitude: null,
        longitude: null,
        metadata: null,
        retiredAt: null,
        ...NULL_DEPRECIATION,
      },
      locations: {
        tenant: "organization_id",
        parent: null,
        code: null,
        address: null,
        latitude: null,
        longitude: null,
        metadata: null,
        archivedAt: null,
      },
    },
    values: { assets: { status: { retired: "archived", maintenance: null } } },
    options: { owner: OWNER },
  },
};

const ADOPTED_FILES = files(ADOPTED, {
  "public.customer_assets": "app.sql",
  "public.customer_locations": "app.sql",
});

const OVER_APP: LiteLayout = {
  migrations: [ROLES, CUSTOMERS, APP, ...sqlOf(ADOPTED_FILES, "schema")],
  seed: [
    `insert into public.customers values ('${FIRST}', '${TENANT}', 'First farm'), ('${SECOND}', '${TENANT}', 'Second farm');
insert into public.customer_assets (id, organization_id, customer_id, name, ownership, created_at)
values ('${KEPT}', '${TENANT}', '${FIRST}', 'Existing tractor', 'customer', now() - interval '1 year');`,
    ...sqlOf(ADOPTED_FILES, "data"),
  ],
};

// The owner's name kept on each period, and the customer a member acts for
// reading and renaming its own assets, as in a customer portal.
const NAMED_FILES = files({
  assets: {
    options: {
      owner: { ...OWNER, name: "name" },
      ownerAccess: { owners: "public.my_customer_ids", update: true },
    },
  },
});

const MY_CUSTOMERS = `create function public.my_customer_ids() returns setof uuid
language sql stable as $$
  select '${FIRST}'::uuid where auth.uid() = '${MEMBER}'::uuid
$$;
grant usage on schema auth to authenticated;`;

const NAMED: LiteLayout = {
  migrations: [ROLES, CUSTOMERS, MY_CUSTOMERS, ...sqlOf(NAMED_FILES, "schema")],
  seed: [
    `insert into public.customers values ('${FIRST}', '${TENANT}', 'First farm'), ('${SECOND}', '${TENANT}', 'Second farm'), ('${ELSEWHERE}', '${OTHER}', 'Other farm');`,
  ],
};

const db = liteLayouts([MANAGED, OVER_APP, NAMED]);

// Runs body in a block with the variables the checks share.
const check = (body: string): string => `do $$
declare
  v_asset uuid;
  v_row jsonb;
  v_list jsonb;
  v_state text;
  v_hint text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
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

// The tractor came into stock 60 days ago, so later transfers can be dated.
const tractor = `
  perform set_config('bsb_assets.owner_at', (now() - interval '60 days')::text, true);
  insert into better_supabase.assets (tenant_id, kind, name, ownership)
  values ('${TENANT}', 'tractor', 'Tractor 1', 'stock')
  returning id into v_asset;
  perform set_config('bsb_assets.owner_at', '', true);`;

describe("assets with a typed owner", () => {
  it("keeps every owner of a machine sold, traded in and sold again", async () => {
    await db.run(
      MANAGED,
      check(`${tractor}
  perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${FIRST}', 'Sold', now() - interval '30 days');
  perform better_supabase.transfer_asset(v_asset, 'trade_in', null, null, 'Traded in', now() - interval '10 days');
  v_row := better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${SECOND}', 'Sold again');
  if v_row ->> 'ownerId' <> '${SECOND}' or v_row ->> 'ownership' <> 'customer' or v_row ->> 'assigneeId' is not null then
    raise exception 'after the second sale: %', v_row;
  end if;
  v_list := better_supabase.asset_ownership_history(v_asset);
  if jsonb_array_length(v_list) <> 4
    or v_list -> 0 ->> 'ownerId' <> '${SECOND}' or v_list -> 0 ->> 'endedAt' is not null
    or v_list -> 1 ->> 'ownership' <> 'trade_in' or v_list -> 1 ->> 'ownerId' is not null
    or v_list -> 2 ->> 'ownerId' <> '${FIRST}' or v_list -> 2 ->> 'note' <> 'Sold' or v_list -> 2 ->> 'ownerType' <> 'customer'
    or v_list -> 3 ->> 'ownership' <> 'stock'
    or (v_list -> 2 ->> 'endedAt')::timestamptz <> (v_list -> 1 ->> 'startedAt')::timestamptz then
    raise exception 'history: %', v_list;
  end if;
  v_list := better_supabase.assets_owned_by('${FIRST}', at => now() - interval '20 days');
  if jsonb_array_length(v_list) <> 1 or v_list -> 0 -> 'period' ->> 'ownership' <> 'customer' then
    raise exception 'owned 20 days ago: %', v_list;
  end if;
  if jsonb_array_length(better_supabase.assets_owned_by('${FIRST}')) <> 0
    or jsonb_array_length(better_supabase.assets_owned_by('${SECOND}', 'customer')) <> 1 then
    raise exception 'owned now';
  end if;`),
    );
  });

  it("refuses another organization's customer, another owner type and a date before the owner", async () => {
    await db.run(
      MANAGED,
      check(`${tractor}
${fails(`perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${ELSEWHERE}')`, "ASSETS_OWNER_NOT_FOUND")}
${fails(`perform better_supabase.transfer_asset(v_asset, 'customer', 'company', '${FIRST}')`, "ASSETS_OWNER_INVALID")}
${fails("perform better_supabase.transfer_asset(v_asset, 'customer')", "ASSETS_OWNER_INVALID")}
${fails(`perform better_supabase.transfer_asset(v_asset, 'stock', 'customer', '${FIRST}')`, "ASSETS_OWNERSHIP_INVALID")}
  perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${FIRST}');
${fails(`perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${SECOND}', null, now() - interval '1 day')`, "ASSETS_TRANSFER_DATE_INVALID")}`),
    );
  });

  it("opens a period when the app writes the owner column itself", async () => {
    await db.run(
      MANAGED,
      check(`${tractor}
  update better_supabase.assets set owner_id = '${FIRST}', ownership = 'customer' where id = v_asset;
  if (select count(*) from better_supabase.asset_ownerships o where o.asset_id = v_asset) <> 2
    or (select owner_id from better_supabase.asset_ownerships o where o.asset_id = v_asset and o.ended_at is null) <> '${FIRST}' then
    raise exception 'periods: %', better_supabase.asset_ownership_history(v_asset);
  end if;`),
    );
  });

  it("takes review statuses next to the built-in ones", async () => {
    await db.run(
      MANAGED,
      check(
        `${tractor}
  v_row := better_supabase.update_asset(v_asset, '{"status": "pending"}');
  if v_row ->> 'status' <> 'pending' then
    raise exception 'status: %', v_row;
  end if;
${fails("update better_supabase.assets set status = 'lost' where id = v_asset", "")}`.replace(
          "    if v_hint is distinct from '' then",
          "    if v_state <> '23514' then",
        ),
      ),
    );
  });

  it("lends equipment with a return date, conditions and an acknowledgement", async () => {
    await db.run(
      MANAGED,
      check(`${tractor}
  perform better_supabase.assign_asset(v_asset, 'party', '${MEMBER}', 'Field work', current_date + 14, 'Clean');
  v_row := better_supabase.acknowledge_asset_assignment(v_asset);
  if v_row ->> 'acknowledgedAt' is null or v_row ->> 'conditionOut' <> 'Clean'
    or (v_row ->> 'expectedReturnOn')::date <> current_date + 14 then
    raise exception 'acknowledged: %', v_row;
  end if;
  perform better_supabase.release_asset(v_asset, 'Scratched hood');
  v_list := better_supabase.asset_assignment_history(v_asset);
  if v_list -> 0 ->> 'conditionIn' <> 'Scratched hood' or v_list -> 0 ->> 'releasedAt' is null then
    raise exception 'returned: %', v_list;
  end if;
${fails("perform better_supabase.acknowledge_asset_assignment(v_asset)", "ASSETS_NOT_ASSIGNED")}`),
    );
  });
});

describe("assets with the owner's name and owner access", () => {
  it("records backdated periods with the owner's name and refuses overlaps", async () => {
    await db.run(
      NAMED,
      check(`${tractor}
  v_row := better_supabase.record_asset_ownership_period(v_asset, 'customer', now() - interval '2 years', now() - interval '1 year', '${SECOND}');
  if v_row ->> 'ownerName' <> 'Second farm' or v_row ->> 'ownerId' <> '${SECOND}' then
    raise exception 'recorded: %', v_row;
  end if;
  v_row := better_supabase.record_asset_ownership_period(v_asset, 'rental', now() - interval '300 days', now() - interval '200 days', owner_name => 'A former renter');
  if v_row ->> 'ownerName' <> 'A former renter' or v_row ->> 'ownerId' is not null then
    raise exception 'named: %', v_row;
  end if;
${fails("perform better_supabase.record_asset_ownership_period(v_asset, 'customer', now() - interval '18 months', now() - interval '6 months')", "ASSETS_OWNERSHIP_OVERLAP")}
${fails("perform better_supabase.record_asset_ownership_period(v_asset, 'customer', now() - interval '90 days', now() - interval '30 days')", "ASSETS_OWNERSHIP_OVERLAP")}
${fails("perform better_supabase.record_asset_ownership_period(v_asset, 'customer', now() - interval '1 day', now() + interval '1 day')", "ASSETS_TRANSFER_DATE_INVALID")}
  perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${FIRST}', 'Sold', now() - interval '30 days');
  delete from public.customers where id = '${FIRST}';
  -- The asset's owner column clears too, which opens a period without one.
  v_list := better_supabase.asset_ownership_history(v_asset);
  if jsonb_array_length(v_list) <> 5
    or v_list -> 1 ->> 'ownerId' is not null or v_list -> 1 ->> 'ownerName' <> 'First farm'
    or v_list -> 4 ->> 'ownerName' <> 'Second farm' then
    raise exception 'history: %', v_list;
  end if;`),
    );
  });

  it("lets the owner read and rename its own asset, and nothing else", async () => {
    await db.run(
      NAMED,
      check(`${tractor}
  perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${SECOND}', 'Sold to the second farm', now() - interval '30 days');
  perform better_supabase.transfer_asset(v_asset, 'customer', 'customer', '${FIRST}', 'Sold on');
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${MEMBER}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${MEMBER}', true);
  v_row := better_supabase.get_asset(v_asset);
  if v_row ->> 'id' <> v_asset::text then
    raise exception 'read: %', v_row;
  end if;
  v_row := better_supabase.update_asset(v_asset, '{"name": "My tractor"}');
  if v_row ->> 'name' <> 'My tractor' then
    raise exception 'renamed: %', v_row;
  end if;
  -- The owner reads only its own period: not the stock period, and not the
  -- former owner's period with its name and note.
  v_list := better_supabase.asset_ownership_history(v_asset);
  if jsonb_array_length(v_list) <> 1 or v_list -> 0 ->> 'ownerId' <> '${FIRST}' then
    raise exception 'history: %', v_list;
  end if;
  v_list := better_supabase.assets_owned_by('${SECOND}', at => now() - interval '10 days');
  if jsonb_array_length(v_list) <> 0 then
    raise exception 'owned by the former owner: %', v_list;
  end if;
  set local role authenticated;
  if (select count(*) from better_supabase.asset_ownerships y where y.asset_id = v_asset) <> 1
    or exists (select 1 from better_supabase.asset_ownerships y where y.owner_id = '${SECOND}') then
    raise exception 'periods through the table';
  end if;
  reset role;
${fails(`perform better_supabase.update_asset(v_asset, '{"status": "retired"}')`, "ASSETS_FORBIDDEN")}
${fails(`perform better_supabase.transfer_asset(v_asset, 'stock')`, "ASSETS_FORBIDDEN")}`),
    );
  });
});

describe("assets over an app's own asset table", () => {
  it("backfills the open period of the assets the app already has", async () => {
    await db.run(
      OVER_APP,
      check(`
  v_list := better_supabase.asset_ownership_history('${KEPT}');
  if jsonb_array_length(v_list) <> 1 or v_list -> 0 ->> 'ownerId' <> '${FIRST}' or v_list -> 0 ->> 'endedAt' is not null then
    raise exception 'backfill: %', v_list;
  end if;`),
    );
  });

  it("transfers through the customer column and keeps the history in step with app writes", async () => {
    await db.run(
      OVER_APP,
      check(`
  perform set_config('bsb_assets.owner_at', (now() - interval '20 days')::text, true);
  insert into public.customer_assets (organization_id, customer_id, name)
  values ('${TENANT}', '${FIRST}', 'Mower')
  returning id into v_asset;
  perform set_config('bsb_assets.owner_at', '', true);
  v_row := better_supabase.transfer_asset(v_asset, 'trade_in', null, null, 'Traded in', now() - interval '10 days');
  if v_row ->> 'ownership' <> 'trade_in' or v_row ->> 'ownerId' is not null or v_row ->> 'kind' is not null then
    raise exception 'trade-in: %', v_row;
  end if;
  update public.customer_assets set customer_id = '${SECOND}', ownership = 'customer' where id = v_asset;
  v_list := better_supabase.asset_ownership_history(v_asset);
  if jsonb_array_length(v_list) <> 3 or v_list -> 0 ->> 'ownerId' <> '${SECOND}' or v_list -> 1 ->> 'note' <> 'Traded in' then
    raise exception 'history: %', v_list;
  end if;`),
    );
  });

  it("maps retired to the app's archived status and keeps its review statuses", async () => {
    await db.run(
      OVER_APP,
      check(`
  insert into public.customer_assets (organization_id, name, ownership)
  values ('${TENANT}', 'Bike', 'stock')
  returning id into v_asset;
  v_row := better_supabase.update_asset(v_asset, '{"status": "pending"}');
  if v_row ->> 'status' <> 'pending' then
    raise exception 'pending: %', v_row;
  end if;
  v_row := better_supabase.update_asset(v_asset, '{"status": "retired"}');
  if v_row ->> 'status' <> 'retired' or (select status::text from public.customer_assets where id = v_asset) <> 'archived' then
    raise exception 'retired: %', v_row;
  end if;
  if to_regclass('better_supabase.asset_meter_readings') is not null
    or to_regclass('better_supabase.asset_due_checks') is not null
    or to_regclass('better_supabase.asset_vehicles') is not null
    or to_regclass('better_supabase.asset_vehicle_reports') is not null
    or to_regclass('better_supabase.asset_identifiers') is not null
    or to_regclass('better_supabase.asset_depreciations') is not null then
    raise exception 'an optional table mapped to null exists';
  end if;
${fails('perform better_supabase.update_asset(v_asset, \'{"kind": "bike"}\')', "ASSETS_KIND_UNSUPPORTED")}
${fails("perform better_supabase.transfer_asset(v_asset, 'stock')", "ASSETS_RETIRED")}`),
    );
  });

  it("assigns and lends without holder columns on the app's table", async () => {
    await db.run(
      OVER_APP,
      check(`
  perform better_supabase.assign_asset('${KEPT}', 'party', '${MEMBER}', expected_return_on => current_date + 7);
  v_row := better_supabase.get_asset('${KEPT}');
  if v_row ->> 'assigneeId' <> '${MEMBER}' or v_row -> 'locationPath' <> '[]'::jsonb then
    raise exception 'assigned: %', v_row;
  end if;
  v_row := better_supabase.release_asset('${KEPT}');
  if v_row ->> 'assigneeId' is not null then
    raise exception 'released: %', v_row;
  end if;`),
    );
  });

  it("names a customer location without a location tree", async () => {
    await db.run(
      OVER_APP,
      check(`
  insert into public.customer_locations (id, organization_id, customer_id, name)
  values ('dddddddd-dddd-4ddd-8ddd-ddddddddddd1', '${TENANT}', '${FIRST}', 'Yard');
  v_row := better_supabase.update_asset('${KEPT}', '{"locationId": "dddddddd-dddd-4ddd-8ddd-ddddddddddd1"}');
  if v_row ->> 'locationId' <> 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1' then
    raise exception 'location: %', v_row;
  end if;
  v_row := better_supabase.get_asset('${KEPT}');
  if v_row -> 'locationPath' -> 0 ->> 'name' <> 'Yard' then
    raise exception 'path: %', v_row;
  end if;
${fails(`perform better_supabase.create_asset_location('${TENANT}', 'visit', 'Shed', parent_id => 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1')`, "ASSETS_PARENT_UNSUPPORTED")}
${fails("perform better_supabase.archive_asset_location('dddddddd-dddd-4ddd-8ddd-ddddddddddd1')", "ASSETS_ARCHIVE_UNSUPPORTED")}`),
    );
  });
});
