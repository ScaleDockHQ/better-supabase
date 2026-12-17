import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { fail, SERVICE_CALLER } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("FORBIDDEN", message, "42501");

/**
 * B12 & B13 extensions on `contracts`:
 *
 * - Coverage payer, split, cap, deductible, usage_limit, component_scope
 * - `coverage_decisions`, `decide_coverage`, `redecide_coverage`
 * - `contract_assets` (covered asset set for B13)
 */
export function contractsCoverageDecisionsSql(ctx: BlockSqlContext): string {
  const contracts = ctx.table("contracts");
  const tc = ctx.col("contracts", "tenant");
  const coverages = `${ctx.schema}.contract_coverages`;
  const decisions = `${ctx.schema}.coverage_decisions`;
  const contractAssets = `${ctx.schema}.contract_assets`;
  const manage = ctx.permission("manage", OPERATIONS["contracts.manage"]);

  return `
-- B12 & B13: coverage payer/split/cap/deductible, coverage_decisions, contract_assets
alter table ${coverages}
  add column if not exists payer_type text,
  add column if not exists payer_id text,
  add column if not exists split_bps integer check (split_bps is null or (split_bps >= 0 and split_bps <= 10000)),
  add column if not exists cap_amount numeric,
  add column if not exists deductible_amount numeric,
  add column if not exists usage_limit numeric,
  add column if not exists component_scope text;

create table if not exists ${contractAssets} (
  id uuid primary key default gen_random_uuid(),
  ${tc} uuid not null,
  contract_id uuid not null references ${contracts}(id) on delete cascade,
  asset_id uuid not null,
  created_at timestamptz not null default now(),
  unique (contract_id, asset_id)
);

alter table ${contractAssets} enable row level security;

create table if not exists ${decisions} (
  id uuid primary key default gen_random_uuid(),
  ${tc} uuid not null,
  work_line_type text not null,
  work_line_id uuid not null,
  coverage_id uuid references ${coverages}(id) on delete set null,
  payer_type text not null,
  payer_id text not null,
  amount numeric not null,
  currency text not null default 'EUR',
  overridden_by uuid,
  override_reason text,
  decided_at timestamptz not null default now()
);

alter table ${decisions} enable row level security;

create or replace function ${ctx.fn("decide_coverage")}(
  tenant uuid,
  work_line_type text,
  work_line_id uuid,
  coverage_id uuid,
  payer_type text,
  payer_id text,
  amount numeric,
  currency text default 'EUR'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  _id uuid;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("decide_coverage.tenant", manage)}) then
    ${forbidden("not allowed to decide coverage")}
  end if;
  insert into ${decisions} (
    ${tc}, work_line_type, work_line_id, coverage_id,
    payer_type, payer_id, amount, currency
  ) values (
    tenant, work_line_type, work_line_id, coverage_id,
    payer_type, payer_id, amount, coalesce(currency, 'EUR')
  )
  returning id into _id;
  return _id;
end;
$$;

create or replace function ${ctx.fn("redecide_coverage")}(
  decision uuid,
  reason text,
  new_payer_type text default null,
  new_payer_id text default null,
  new_amount numeric default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row ${decisions}%rowtype;
begin
  select * into _row from ${decisions} where id = decision;
  if not found then
    raise exception 'Coverage decision not found' using errcode = 'P0002', hint = 'NOT_FOUND';
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can(`_row.${tc}`, manage)}) then
    ${forbidden("not allowed to redecide coverage")}
  end if;
  update ${decisions}
  set
    payer_type = coalesce(new_payer_type, payer_type),
    payer_id = coalesce(new_payer_id, payer_id),
    amount = coalesce(new_amount, amount),
    overridden_by = auth.uid(),
    override_reason = reason,
    decided_at = now()
  where id = decision
  returning * into _row;
  return to_jsonb(_row);
end;
$$;
`;
}

export function contractsCoverageDecisionsContract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "decide_coverage",
      args: ["{id}", "text", "uuid", "uuid", "text", "text", "numeric", "text"],
      returns: "uuid",
    },
    {
      name: "redecide_coverage",
      args: ["uuid", "text", "text", "text", "numeric"],
      returns: "jsonb",
    },
  ];
}
