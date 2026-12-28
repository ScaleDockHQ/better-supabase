import type { OwnerStatementsEvents } from "../../blocks/owner-statements/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { loadRecord, recordGuard } from "../record-guard.ts";
import {
  fail,
  lifecycleGrant,
  schemaPreamble,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("STATEMENT_FORBIDDEN", message, "42501");

const PAYLOAD = [
  "organizationId",
  "id",
  "ownerType",
  "ownerId",
  "periodStart",
  "periodEnd",
  "netAmount",
  "currency",
] as const;

const EVENTS: BlockSqlEvents<OwnerStatementsEvents> = {
  "owner_statement.created": { subject: "owner-statements", payload: PAYLOAD },
  "owner_statement.approved": { subject: "owner-statements", payload: PAYLOAD },
  "owner_statement.paid": { subject: "owner-statements", payload: PAYLOAD },
};

const tenantExport = { tenant: "tenant", export: true } as const;

const NAMES: BlockSqlNames = {
  entities: {
    owner_statement: {
      table: "statements",
      singular: "owner_statement",
      primary: true,
    },
  },
  events: EVENTS,
  options: [],
  tables: {
    agreements: {
      name: "owner_agreements",
      app: {},
      lifecycle: tenantExport,
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        ownerType: "owner_type",
        ownerId: "owner_id",
        feeBps: "fee_bps",
        period: "period",
        currency: "currency",
        active: "active",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    statements: {
      name: "owner_statements",
      app: {},
      lifecycle: tenantExport,
      columns: {
        id: "id",
        tenant: "tenant_id",
        ownerType: "owner_type",
        ownerId: "owner_id",
        periodStart: "period_start",
        periodEnd: "period_end",
        grossAmount: "gross_amount",
        feeAmount: "fee_amount",
        costAmount: "cost_amount",
        netAmount: "net_amount",
        currency: "currency",
        status: "status",
        approvedAt: "approved_at",
        paidAt: "paid_at",
        paymentKey: "payment_key",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    lines: {
      name: "owner_statement_lines",
      app: {},
      lifecycle: tenantExport,
      columns: {
        id: "id",
        tenant: "tenant_id",
        statement: "statement_id",
        asset: "asset_id",
        kind: "kind",
        description: "description",
        amount: "amount",
        sourceType: "source_type",
        sourceId: "source_id",
        createdAt: "created_at",
      },
    },
    costs: {
      name: "owner_costs",
      app: {},
      lifecycle: tenantExport,
      columns: {
        id: "id",
        tenant: "tenant_id",
        asset: "asset_id",
        description: "description",
        amount: "amount",
        incurredOn: "incurred_on",
        statement: "statement_id",
        createdAt: "created_at",
      },
    },
  },
};

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);
  const agreements = ctx.table("agreements");
  const tc = ctx.colName("agreements", "tenant");
  const statements = ctx.table("statements");
  const lines = ctx.table("lines");
  const costs = ctx.table("costs");

  const manage = ctx.permission(
    "manage",
    OPERATIONS["owner-statements.manage"],
  );

  const read = ctx.permission("read", OPERATIONS["owner-statements.read"]);

  return `${schemaPreamble(ctx)}
-- Periodic owner payout statements over leases and rentals (R9).
create table if not exists ${agreements} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  fee_bps integer not null default 0 check (fee_bps between 0 and 10000),
  period text not null default 'monthly' check (period in ('monthly', 'quarterly', 'annual')),
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (${tc}, asset_id)
);
${lifecycleGrant(agreements)}

create table if not exists ${costs} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  asset_id uuid not null,
  owner_type text not null,
  owner_id text not null,
  amount bigint not null,
  description text not null,
  occurred_on date not null default current_date,
  currency text not null default 'EUR',
  statement_id uuid,
  created_at timestamptz not null default now()
);
${lifecycleGrant(costs)}
create index if not exists bsb_${ctx.tableName("costs").name}_tenant_idx on ${costs} (${tc});

create table if not exists ${statements} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  owner_type text not null,
  owner_id text not null,
  period_start date not null,
  period_end date not null,
  gross_amount bigint not null default 0,
  fee_amount bigint not null default 0,
  cost_amount bigint not null default 0,
  net_amount bigint not null default 0,
  currency text not null default 'EUR',
  status text not null default 'draft' check (status in ('draft', 'approved', 'paid')),
  approved_at timestamptz,
  paid_at timestamptz,
  payment_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (${tc}, owner_type, owner_id, period_start, period_end)
);
${lifecycleGrant(statements)}

create table if not exists ${lines} (
  id uuid primary key default gen_random_uuid(),
  ${tc} ${ctx.idType} not null,
  statement_id uuid not null references ${statements}(id) on delete cascade,
  asset_id uuid,
  kind text not null check (kind in ('rent', 'fee', 'cost')),
  description text not null,
  amount bigint not null,
  source_type text,
  source_id text,
  created_at timestamptz not null default now()
);
${lifecycleGrant(lines)}
create index if not exists bsb_${ctx.tableName("lines").name}_tenant_idx on ${lines} (${tc});
create index if not exists bsb_${ctx.tableName("lines").name}_statement_idx on ${lines} (statement_id);

-- Creates or updates the owner management agreement for an asset (R9).
create or replace function ${fn("set_owner_agreement")}(
  tenant ${ctx.idType},
  asset_id uuid,
  owner_type text,
  owner_id text,
  fee_bps integer,
  period text default 'monthly',
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${agreements}%rowtype;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("set_owner_agreement.tenant", manage)}) then
    ${forbidden("not allowed to manage owner agreements")}
  end if;
  insert into ${agreements} (${tc}, asset_id, owner_type, owner_id, fee_bps, period, currency, active)
  values (set_owner_agreement.tenant, set_owner_agreement.asset_id, set_owner_agreement.owner_type, set_owner_agreement.owner_id, set_owner_agreement.fee_bps, set_owner_agreement.period, set_owner_agreement.currency, true)
  on conflict (${tc}, asset_id) do update
    set owner_type = excluded.owner_type,
        owner_id = excluded.owner_id,
        fee_bps = excluded.fee_bps,
        period = excluded.period,
        currency = excluded.currency,
        active = true,
        updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("set_owner_agreement")}(${ctx.idType}, uuid, text, text, integer, text, text)`)}

-- Records an owner-charged cost to be deducted on the next statement run (R9).
create or replace function ${fn("add_owner_cost")}(
  tenant ${ctx.idType},
  asset_id uuid,
  owner_type text,
  owner_id text,
  amount bigint,
  description text,
  occurred_on date default null,
  currency text default 'EUR'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${costs}%rowtype;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("add_owner_cost.tenant", manage)}) then
    ${forbidden("not allowed to record owner costs")}
  end if;
  insert into ${costs} (${tc}, asset_id, owner_type, owner_id, amount, description, occurred_on, currency)
  values (add_owner_cost.tenant, add_owner_cost.asset_id, add_owner_cost.owner_type, add_owner_cost.owner_id, add_owner_cost.amount, add_owner_cost.description, coalesce(add_owner_cost.occurred_on, current_date), add_owner_cost.currency)
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;
${userGrant(`${fn("add_owner_cost")}(${ctx.idType}, uuid, text, text, bigint, text, date, text)`)}

-- Generates one statement per owner for [period_start, period_end]; a second run adds nothing (R9).
create or replace function ${fn("run_owner_statements")}(
  tenant ${ctx.idType},
  period_start date,
  period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner record;
  v_stmt ${statements}%rowtype;
  v_gross bigint;
  v_fee bigint;
  v_cost bigint;
  v_net bigint;
  v_created integer := 0;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("run_owner_statements.tenant", manage)}) then
    ${forbidden("not allowed to run owner statements")}
  end if;
  for v_owner in
    select distinct owner_type, owner_id, currency
    from ${agreements}
    where ${tc} = run_owner_statements.tenant and active
  loop
    if exists (
      select 1 from ${statements}
      where ${tc} = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and period_start = run_owner_statements.period_start
        and period_end = run_owner_statements.period_end
    ) then
      continue;
    end if;
    v_gross := 0;
    v_fee := 0;
    select coalesce(sum(c.amount), 0) into v_cost
      from ${costs} c
      where c.${tc} = run_owner_statements.tenant
        and c.owner_type = v_owner.owner_type
        and c.owner_id = v_owner.owner_id
        and c.statement_id is null
        and c.occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_net := v_gross - v_fee - v_cost;
    insert into ${statements} (${tc}, owner_type, owner_id, period_start, period_end, gross_amount, fee_amount, cost_amount, net_amount, currency)
    values (run_owner_statements.tenant, v_owner.owner_type, v_owner.owner_id, run_owner_statements.period_start, run_owner_statements.period_end, v_gross, v_fee, v_cost, v_net, v_owner.currency)
    returning * into v_stmt;
    update ${costs} set statement_id = v_stmt.id
      where ${tc} = run_owner_statements.tenant
        and owner_type = v_owner.owner_type
        and owner_id = v_owner.owner_id
        and statement_id is null
        and occurred_on between run_owner_statements.period_start and run_owner_statements.period_end;
    v_created := v_created + 1;
    ${ctx.record({
      type: "owner_statement.created",
      payload: `jsonb_build_object('organizationId', v_stmt.${tc}, 'id', v_stmt.id, 'ownerType', v_stmt.owner_type, 'ownerId', v_stmt.owner_id, 'periodStart', v_stmt.period_start::text, 'periodEnd', v_stmt.period_end::text, 'netAmount', v_stmt.net_amount::text, 'currency', v_stmt.currency)`,
      subject: `'owner-statements/' || v_stmt.id::text`,
      tenant: `v_stmt.${tc}`,
      key: `'owner_statement.created:' || v_stmt.id::text`,
      audit: false,
    })}
  end loop;
  return jsonb_build_object('created', v_created);
end;
$$;
${userGrant(`${fn("run_owner_statements")}(${ctx.idType}, date, date)`)}

-- Approves a draft owner statement (R9).
create or replace function ${fn("approve_owner_statement")}(statement uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt ${statements}%rowtype;
begin
  ${loadRecord(
    `select * into v_stmt from ${statements} where id = approve_owner_statement.statement for update;`,
    fail("OWNER_STATEMENT_NOT_FOUND", "owner statement not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `v_stmt.${tc}`,
      read,
      write: manage,
      missing: fail(
        "OWNER_STATEMENT_NOT_FOUND",
        "owner statement not found",
        "P0002",
      ),
      forbidden: forbidden("not allowed to approve owner statements"),
      service: SERVICE_CALLER,
    }),
  )}
  if v_stmt.status = 'draft' then
    update ${statements} set status = 'approved', approved_at = now(), updated_at = now()
      where id = v_stmt.id returning * into v_stmt;
    ${ctx.record({
      type: "owner_statement.approved",
      payload: `jsonb_build_object('organizationId', v_stmt.${tc}, 'id', v_stmt.id, 'ownerType', v_stmt.owner_type, 'ownerId', v_stmt.owner_id, 'periodStart', v_stmt.period_start::text, 'periodEnd', v_stmt.period_end::text, 'netAmount', v_stmt.net_amount::text, 'currency', v_stmt.currency)`,
      subject: `'owner-statements/' || v_stmt.id::text`,
      tenant: `v_stmt.${tc}`,
      key: `'owner_statement.approved:' || v_stmt.id::text`,
      audit: false,
    })}
  end if;
  return to_jsonb(v_stmt);
end;
$$;
${userGrant(`${fn("approve_owner_statement")}(uuid)`)}

-- Marks an approved owner statement paid, idempotently by idempotency_key (R9).
-- @bsb-human-only
create or replace function ${fn("pay_owner_statement")}(statement uuid, idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_stmt ${statements}%rowtype;
begin
  ${loadRecord(
    `select * into v_stmt from ${statements} where id = pay_owner_statement.statement for update;`,
    fail("OWNER_STATEMENT_NOT_FOUND", "owner statement not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `v_stmt.${tc}`,
      read,
      write: manage,
      missing: fail(
        "OWNER_STATEMENT_NOT_FOUND",
        "owner statement not found",
        "P0002",
      ),
      forbidden: forbidden("not allowed to pay owner statements"),
      service: SERVICE_CALLER,
    }),
  )}
  if v_stmt.status = 'paid' then
    return to_jsonb(v_stmt);
  end if;
  update ${statements}
    set status = 'paid',
        paid_at = now(),
        payment_key = coalesce(pay_owner_statement.idempotency_key, payment_key),
        updated_at = now()
    where id = v_stmt.id
    returning * into v_stmt;
  ${ctx.record({
    type: "owner_statement.paid",
    payload: `jsonb_build_object('organizationId', v_stmt.${tc}, 'id', v_stmt.id, 'ownerType', v_stmt.owner_type, 'ownerId', v_stmt.owner_id, 'periodStart', v_stmt.period_start::text, 'periodEnd', v_stmt.period_end::text, 'netAmount', v_stmt.net_amount::text, 'currency', v_stmt.currency)`,
    subject: `'owner-statements/' || v_stmt.id::text`,
    tenant: `v_stmt.${tc}`,
    key: `'owner_statement.paid:' || v_stmt.id::text`,
    audit: false,
  })}
  return to_jsonb(v_stmt);
end;
$$;
${userGrant(`${fn("pay_owner_statement")}(uuid, text)`)}
`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "set_owner_agreement",
      args: ["{id}", "uuid", "text", "text", "integer", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "add_owner_cost",
      args: ["{id}", "uuid", "text", "text", "bigint", "text", "date", "text"],
      returns: "jsonb",
    },
    {
      name: "run_owner_statements",
      args: ["{id}", "date", "date"],
      returns: "jsonb",
    },
    { name: "approve_owner_statement", args: ["uuid"], returns: "jsonb" },
    { name: "pay_owner_statement", args: ["uuid", "text"], returns: "jsonb" },
  ];
}

export const OWNER_STATEMENTS: BlockSqlDefinition = {
  name: "owner-statements",
  scopes: ["tenant"],
  title: "Owner statements",
  description:
    "Periodic owner payout statements over leases and rentals: owner agreements with management fee in basis points, owner costs, idempotent statement runs per owner and period, approval and payout.",
  requires: ["memberships", "permissions", "assets"],
  integrates: ["leases", "rentals", "outbox"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
