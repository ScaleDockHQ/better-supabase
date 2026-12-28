import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { fail, lifecycleGrant, SERVICE_CALLER, userGrant } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("RENTAL_FORBIDDEN", message, "42501");

/**
 * Tables and functions for R2 (extras), R4 (`rental_handovers`), R7
 * (`public_rental_availability`) and R8 (`run_rental_due_events`).
 */
export function rentalsExtensionsSql(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const rentals = ctx.table("rentals");
  const r = (col: string): string => ctx.col("rentals", col);
  const tc = r("tenant");
  const manage = ctx.permission("manage", OPERATIONS["rentals.manage"]);
  const handovers = ctx.table("handovers");
  const extras = ctx.table("extras");

  return `
-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
create table if not exists ${extras} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  variant_id uuid not null,
  rule text not null default 'per_rental' check (rule in ('per_rental', 'per_unit', 'per_person_per_unit')),
  unit_price bigint not null default 0,
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table ${extras} enable row level security;
${lifecycleGrant(extras)}
create index if not exists bsb_${ctx.tableName("extras").name}_tenant_idx on ${extras} (${tc});

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
create table if not exists ${handovers} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  rental_id uuid not null,
  direction text not null check (direction in ('out', 'in')),
  meter numeric,
  fuel smallint,
  notes text,
  recorded_at timestamptz not null default now()
);
alter table ${handovers} enable row level security;
${lifecycleGrant(handovers)}
create index if not exists bsb_${ctx.tableName("handovers").name}_tenant_idx on ${handovers} (${tc});
create index if not exists bsb_${ctx.tableName("handovers").name}_idx on ${handovers} (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table ${rentals} add column if not exists pickup_reminded_at timestamptz;
alter table ${rentals} add column if not exists return_reminded_at timestamptz;
alter table ${rentals} add column if not exists overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function ${fn("public_rental_availability")}(
  tenant ${ctx.idType},
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from ${rentals} x
      where x.${r("tenant")} = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x.${r("asset")} = public_rental_availability.asset_id)
        and x.${r("status")}::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x.${r("startsAt")}, x.${r("endsAt")}, '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function ${fn("public_rental_availability")}(${ctx.idType}, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function ${fn("run_rental_due_events")}(tenant ${ctx.idType} default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if run_rental_due_events.tenant is null then
    if not ${SERVICE_CALLER} then
      ${forbidden("running rental due events across tenants requires service_role")}
    end if;
  elsif not (${SERVICE_CALLER} or ${ctx.scope.can("run_rental_due_events.tenant", manage)}) then
    ${forbidden("not allowed to run rental due events")}
  end if;
  for v_row in
    update ${rentals} x
      set overdue_emitted_at = now()
      where x.${r("status")}::text = 'checked_out'
        and x.${r("endsAt")} < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x.${r("tenant")} = run_rental_due_events.tenant)
      returning x.${r("id")} as id, x.${r("tenant")} as tenant
  loop
    v_count := v_count + 1;
    ${ctx.record({
      type: "rental.became_overdue",
      payload: `jsonb_build_object('organizationId', v_row.tenant, 'id', v_row.id)`,
      subject: `'rentals/' || v_row.id::text`,
      tenant: "v_row.tenant",
      key: `'rental.became_overdue:' || v_row.id::text`,
      audit: false,
    })}
  end loop;
  return v_count;
end;
$$;
${userGrant(`${fn("run_rental_due_events")}(${ctx.idType})`)}
`;
}

/** Contract entries for R7 and R8 rental functions. */
export const RENTALS_EXTENSIONS_CONTRACT: readonly BlockSqlContractFunction[] =
  [
    {
      name: "public_rental_availability",
      args: ["{id}", "uuid", "timestamptz", "timestamptz"],
      returns: "jsonb",
    },
    { name: "run_rental_due_events", args: ["{id}"], returns: "integer" },
  ];
