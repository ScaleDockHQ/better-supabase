import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, lifecycleGrant, SERVICE_CALLER, userGrant } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("LEASE_FORBIDDEN", message, "42501");

/**
 * Tables and functions for R5 (lease indexations, parties, rent-free periods,
 * notice days) and R8 (`run_lease_due_events`).
 */
export function leasesExtensionsSql(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const leases = ctx.table("leases");
  const l = (col: string): string => ctx.col("leases", col);
  const tc = l("tenant");
  const manage = ctx.permission("manage", OPERATIONS["leases.manage"]);
  const indexations = ctx.table("indexations");
  const parties = ctx.table("parties");
  const rentFree = ctx.table("rentFreePeriods");

  return `
-- Lease indexation history, co-tenants/guarantors and rent-free periods (R5).
alter table ${leases} add column if not exists notice_days integer;
alter table ${leases} add column if not exists earliest_end_on date;
alter table ${leases} add column if not exists end_reminded_at timestamptz;

create table if not exists ${indexations} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  lease_id uuid not null,
  effective_on date not null,
  previous_rent bigint not null,
  new_rent bigint not null,
  note text,
  created_at timestamptz not null default now()
);
alter table ${indexations} enable row level security;
${lifecycleGrant(indexations)}
create unique index if not exists bsb_${ctx.tableName("indexations").name}_effective_idx on ${indexations} (lease_id, effective_on);
create index if not exists bsb_${ctx.tableName("indexations").name}_tenant_idx on ${indexations} (${tc});

create table if not exists ${parties} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  lease_id uuid not null,
  party_type text not null,
  party_id text not null,
  role text not null default 'co_tenant',
  created_at timestamptz not null default now()
);
alter table ${parties} enable row level security;
${lifecycleGrant(parties)}
create index if not exists bsb_${ctx.tableName("parties").name}_tenant_idx on ${parties} (${tc});

create table if not exists ${rentFree} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  lease_id uuid not null,
  starts_on date not null,
  ends_on date not null,
  reason text,
  created_at timestamptz not null default now(),
  check (ends_on > starts_on)
);
alter table ${rentFree} enable row level security;
${lifecycleGrant(rentFree)}
create index if not exists bsb_${ctx.tableName("rentFreePeriods").name}_tenant_idx on ${rentFree} (${tc});

-- Applies a rent indexation on effective_on and records history (R5).
create or replace function ${fn("index_lease")}(
  lease_id uuid,
  effective_on date,
  new_rent bigint,
  note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row record;
  v_idx ${indexations}%rowtype;
begin
  ${loadRecord(
    `select x.${l("id")} as id, x.${l("tenant")} as tenant, x.${l("rent")} as rent
    into v_row
    from ${leases} x
    where x.${l("id")} = index_lease.lease_id
    for update;`,
    fail("LEASES_NOT_FOUND", "lease not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: "v_row.tenant",
      read: ctx.permission("read", OPERATIONS["leases.read"]),
      write: manage,
      missing: fail("LEASES_NOT_FOUND", "lease not found", "P0002"),
      forbidden: forbidden("not allowed to index leases"),
      service: SERVICE_CALLER,
    }),
  )}
  insert into ${indexations} (${tc}, lease_id, effective_on, previous_rent, new_rent, note)
  values (v_row.tenant, v_row.id, index_lease.effective_on, v_row.rent, index_lease.new_rent, index_lease.note)
  on conflict (lease_id, effective_on) do update
    set new_rent = excluded.new_rent, note = excluded.note
  returning * into v_idx;
  update ${leases} set ${l("rent")} = index_lease.new_rent, ${l("updatedAt")} = now()
    where ${l("id")} = v_row.id;
  return to_jsonb(v_idx);
end;
$$;
${userGrant(`${fn("index_lease")}(uuid, date, bigint, text)`)}

-- Emits lease.end_reminded once per lease nearing its end date (R8).
create or replace function ${fn("run_lease_due_events")}(tenant ${ctx.idType} default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if run_lease_due_events.tenant is null then
    if not ${SERVICE_CALLER} then
      ${forbidden("running lease due events across tenants requires service_role")}
    end if;
  elsif not (${SERVICE_CALLER} or ${ctx.scope.can("run_lease_due_events.tenant", manage)}) then
    ${forbidden("not allowed to run lease due events")}
  end if;
  for v_row in
    update ${leases} x
      set end_reminded_at = now()
      where x.${l("status")}::text = 'active'
        and x.${l("endsOn")} is not null
        and x.${l("endsOn")} <= current_date + coalesce(x.notice_days, 30)
        and x.end_reminded_at is null
        and (run_lease_due_events.tenant is null or x.${l("tenant")} = run_lease_due_events.tenant)
      returning x.${l("id")} as id, x.${l("tenant")} as tenant
  loop
    v_count := v_count + 1;
    ${ctx.record({
      type: "lease.end_reminded",
      payload: `jsonb_build_object('organizationId', v_row.tenant, 'id', v_row.id)`,
      subject: `'leases/' || v_row.id::text`,
      tenant: "v_row.tenant",
      key: `'lease.end_reminded:' || v_row.id::text`,
      audit: false,
    })}
  end loop;
  return v_count;
end;
$$;
${userGrant(`${fn("run_lease_due_events")}(${ctx.idType})`)}
`;
}

/** Contract entries for R5 and R8 lease functions. */
export const LEASES_EXTENSIONS_CONTRACT: readonly BlockSqlContractFunction[] = [
  {
    name: "index_lease",
    args: ["uuid", "date", "bigint", "text"],
    returns: "jsonb",
  },
  { name: "run_lease_due_events", args: ["{id}"], returns: "integer" },
];
