import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, lifecycleGrant, SERVICE_CALLER, userGrant } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("CONTRACT_FORBIDDEN", message, "42501");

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
  const coverages = ctx.table("coverages");
  const decisions = ctx.table("coverageDecisions");
  const contractAssets = ctx.table("contractAssets");
  const manage = ctx.permission("manage", OPERATIONS["contracts.manage"]);
  const read = ctx.permission("read", OPERATIONS["contracts.read"]);
  const v = (name: string): string => ctx.col("coverages", name);

  const missingDecision = fail(
    "CONTRACT_NOT_FOUND",
    "Coverage decision not found",
    "P0002",
  );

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
${lifecycleGrant(contractAssets)}
create index if not exists bsb_${ctx.tableName("contractAssets").name}_tenant_idx on ${contractAssets} (${tc});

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
${lifecycleGrant(decisions)}
create index if not exists bsb_${ctx.tableName("coverageDecisions").name}_tenant_idx on ${decisions} (${tc});
create index if not exists bsb_${ctx.tableName("coverageDecisions").name}_coverage_idx on ${decisions} (coverage_id);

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
  if decide_coverage.coverage_id is not null and not exists (
    select 1 from ${coverages} x
    where x.${v("id")} = decide_coverage.coverage_id and x.${v("tenant")} = decide_coverage.tenant
  ) then
    ${fail("COVERAGE_NOT_FOUND", "no such coverage", "P0002")}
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
${userGrant(`${ctx.fn("decide_coverage")}(uuid, text, uuid, uuid, text, text, numeric, text)`)}

-- Changes who pays and how much, so a person does it, as in decide_coverage.
-- @bsb-human-only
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
  ${loadRecord(
    `select * into _row from ${decisions} where id = decision;`,
    missingDecision,
    recordGuard({
      scope: ctx.scope,
      tenant: `_row.${tc}`,
      read,
      write: manage,
      missing: missingDecision,
      forbidden: forbidden("not allowed to redecide coverage"),
      service: SERVICE_CALLER,
    }),
  )}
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
${userGrant(`${ctx.fn("redecide_coverage")}(uuid, text, text, text, numeric)`)}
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
