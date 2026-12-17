import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { requireTouched } from "../record-guard.ts";
import {
  fail,
  lockTable,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { partnerPermission, partnerTenantRef } from "./partners-manage.ts";
import { OPERATIONS } from "./permissions-model.ts";

interface DiscountCaps {
  readonly partner: number | null;
  readonly platform: number | null;
}

interface ContractsConfig {
  readonly caps: DiscountCaps;
  readonly offerPermission: string;
  readonly acceptPermission: string;
  readonly metered: "auto" | "mixed" | "separate";
}

function offerAsPartner(ctx: BlockSqlContext): string {
  const tenant = partnerTenantRef(ctx);

  return `exists (
    select 1 from ${tenant.table} t
    where t.${tenant.column} = offer_billing_contract.tenant
      and t.partner_id is not null
      and ${ctx.of("partners").fn("partner_can")}(t.partner_id, ${partnerPermission(ctx.of("partners"), "contractOffer")})
  )`;
}

function bps(value: unknown, where: string): number | null {
  if (value === null) {
    return null;
  }

  if (
    typeof value !== "number" ||
    !Number.isInteger(value) ||
    value < 0 ||
    value > 10_000
  ) {
    throw new TypeError(`${where} must be an integer from 0 to 10000, or null`);
  }

  return value;
}

function contractsConfig(ctx: BlockSqlContext): ContractsConfig | undefined {
  const value = ctx.option("contracts");

  if (value === undefined) {
    return undefined;
  }

  if (!isRecord(value) || !isRecord(value["maxDiscountBps"])) {
    throw new TypeError(
      "blocks.billing.options.contracts.maxDiscountBps must be { partner, platform }",
    );
  }

  const caps = value["maxDiscountBps"];
  const metered = value["metered"];

  if (
    metered !== undefined &&
    metered !== "auto" &&
    metered !== "mixed" &&
    metered !== "separate"
  ) {
    throw new TypeError(
      "blocks.billing.options.contracts.metered must be auto, mixed or separate",
    );
  }

  return {
    caps: {
      partner: bps(
        caps["partner"],
        "blocks.billing.options.contracts.maxDiscountBps.partner",
      ),
      platform: bps(
        caps["platform"],
        "blocks.billing.options.contracts.maxDiscountBps.platform",
      ),
    },
    offerPermission:
      typeof value["offerPermission"] === "string"
        ? value["offerPermission"]
        : ctx.permissionKey(
            "offerContract",
            OPERATIONS["billing.offerContract"],
          ),
    acceptPermission:
      typeof value["acceptPermission"] === "string"
        ? value["acceptPermission"]
        : ctx.permissionKey(
            "acceptContract",
            OPERATIONS["billing.acceptContract"],
          ),
    metered: metered ?? "auto",
  };
}

function capLiteral(cap: number | null): string {
  return cap === null ? "null" : String(cap);
}

/**
 * Contract and partner-commission SQL. Empty unless
 * `blocks.billing.options.contracts` is set, so a billing install that does not
 * opt in generates nothing new.
 */
export function billingContractsSql(ctx: BlockSqlContext): string {
  const config = contractsConfig(ctx);

  if (config === undefined) {
    return "";
  }

  const schema = sqlIdent(ctx.schemaName);
  const contracts = `${schema}.billing_contracts`;
  const isPlatform = ctx.of("permissions").fn("is_platform");
  const offer = sqlString(config.offerPermission);
  const accept = sqlString(config.acceptPermission);
  const partners = ctx.installed("partners");

  const partnerCheck = partners ? offerAsPartner(ctx) : "false";

  const commission = partners && ctx.option("partnerCommission") !== undefined;

  const commissionSql = commission
    ? commissionTables(ctx, schema, contracts)
    : "";

  return `
create table if not exists ${contracts} (
  id uuid primary key default gen_random_uuid(),
  tenant ${ctx.idType} not null,
  partner uuid,
  plan text not null,
  package text not null,
  term_years integer not null check (term_years > 0),
  discount_bps integer not null check (discount_bps between 0 and 10000),
  list_unit_amount bigint not null,
  unit_amount bigint not null,
  currency text not null,
  commission_rates jsonb not null default '[]'::jsonb,
  starts_on date,
  ends_on date,
  status text not null default 'offered' check (status in ('offered', 'active', 'completed', 'canceled', 'withdrawn')),
  offered_by text not null check (offered_by in ('platform', 'partner')),
  accepted_by uuid,
  stripe_subscription_id text,
  stripe_schedule_id text,
  metered_mode text not null default 'none' check (metered_mode in ('mixed', 'separate', 'none'))
);
${lockTable(contracts)}

create or replace function ${schema}.billing_discount_within_cap(party text, discount_bps integer)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case party
    when 'partner' then ${capLiteral(config.caps.partner)} is null or discount_bps <= ${capLiteral(config.caps.partner)}
    when 'platform' then ${capLiteral(config.caps.platform)} is null or discount_bps <= ${capLiteral(config.caps.platform)}
    else false
  end
$$;

create or replace function ${schema}.billing_contracts_cap()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not ${schema}.billing_discount_within_cap(new.offered_by, new.discount_bps) then
    ${fail("BILLING_DISCOUNT_CAP", "The discount is above the cap for the offering party")}
  end if;
  return new;
end;
$$;

drop trigger if exists billing_contracts_cap on ${contracts};
create trigger billing_contracts_cap
  before insert or update of discount_bps, offered_by on ${contracts}
  for each row execute function ${schema}.billing_contracts_cap();

create or replace function ${schema}.offer_billing_contract(
  tenant ${ctx.idType},
  partner uuid,
  plan text,
  package text,
  term_years integer,
  discount_bps integer,
  list_unit_amount bigint,
  currency text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  party text;
  net bigint;
  rates jsonb := '[]'::jsonb;
  id uuid;
begin
  if ${SERVICE_CALLER} or ${isPlatform}(${offer}) then
    party := 'platform';
  elsif ${partnerCheck.replaceAll("assign_tenant_partner.tenant", "offer_billing_contract.tenant")} then
    party := 'partner';
  else
    ${fail("BILLING_FORBIDDEN", "Not allowed to offer a contract")}
  end if;
  if not ${schema}.billing_discount_within_cap(party, offer_billing_contract.discount_bps) then
    ${fail("BILLING_DISCOUNT_CAP", "The discount is above the cap for the offering party")}
  end if;
  net := offer_billing_contract.list_unit_amount
    - (offer_billing_contract.list_unit_amount * offer_billing_contract.discount_bps / 10000);
  ${
    commission
      ? `select coalesce(jsonb_agg(jsonb_build_object('year', r.year, 'rateBps', r.rate_bps) order by r.year), '[]'::jsonb)
  into rates
  from ${schema}.partner_commission_rates r
  where r.partner_id = offer_billing_contract.partner;`
      : ""
  }
  insert into ${contracts} (
    tenant, partner, plan, package, term_years, discount_bps, list_unit_amount, unit_amount, currency, commission_rates, offered_by
  ) values (
    offer_billing_contract.tenant, offer_billing_contract.partner, offer_billing_contract.plan,
    offer_billing_contract.package, offer_billing_contract.term_years, offer_billing_contract.discount_bps,
    offer_billing_contract.list_unit_amount, net, offer_billing_contract.currency, rates, party
  ) returning ${contracts}.id into id;
  return id;
end;
$$;

${userGrant(`${schema}.offer_billing_contract(${ctx.idType}, uuid, text, text, integer, integer, bigint, text)`)}

create or replace function ${schema}.accept_billing_contract(id uuid)
returns ${contracts}
language plpgsql
security definer
set search_path = ''
as $$
declare
  row ${contracts};
begin
  select * into row from ${contracts} c where c.id = accept_billing_contract.id for update;
  if not found or row.status <> 'offered' then
    ${fail("BILLING_CONTRACT_STATE", "Only an offered contract can be accepted")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "row.tenant", accept)}) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to accept this contract")}
  end if;
  return row;
end;
$$;

${userGrant(`${schema}.accept_billing_contract(uuid)`)}

create or replace function ${schema}.activate_billing_contract(
  id uuid,
  subscription text,
  schedule text,
  metered_mode text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not ${SERVICE_CALLER} then
    ${fail("BILLING_FORBIDDEN", "Only the service role activates a contract")}
  end if;
  if activate_billing_contract.metered_mode not in ('mixed', 'separate', 'none') then
    ${fail("BILLING_CONTRACT_STATE", "metered_mode must be mixed, separate or none")}
  end if;
  ${requireTouched(
    `update ${contracts} c
  set status = 'active',
      stripe_subscription_id = activate_billing_contract.subscription,
      stripe_schedule_id = activate_billing_contract.schedule,
      metered_mode = activate_billing_contract.metered_mode,
      starts_on = current_date,
      ends_on = (current_date + make_interval(years => c.term_years))::date
  where c.id = activate_billing_contract.id and c.status = 'offered';`,
    fail("BILLING_CONTRACT_STATE", "Only an offered contract can be activated"),
  )}
end;
$$;

${serviceGrant(`${schema}.activate_billing_contract(uuid, text, text, text)`)}

create or replace function ${schema}.withdraw_billing_contract(id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  ${requireTouched(
    `update ${contracts} c set status = 'withdrawn'
  where c.id = withdraw_billing_contract.id and c.status = 'offered'
    and (${SERVICE_CALLER} or ${isPlatform}(${offer}));`,
    fail("BILLING_CONTRACT_STATE", "Only an offered contract can be withdrawn"),
  )}
end;
$$;

${userGrant(`${schema}.withdraw_billing_contract(uuid)`)}

create or replace function ${schema}.cancel_billing_contract(id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  ${requireTouched(
    `update ${contracts} c set status = 'canceled'
  where c.id = cancel_billing_contract.id and c.status = 'active'
    and (${SERVICE_CALLER} or ${isPlatform}(${offer}));`,
    fail("BILLING_CONTRACT_STATE", "Only an active contract can be canceled"),
  )}
end;
$$;

${userGrant(`${schema}.cancel_billing_contract(uuid)`)}

create or replace function ${schema}.complete_billing_contracts()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  done integer;
begin
  if not ${SERVICE_CALLER} then
    ${fail("BILLING_FORBIDDEN", "Only the service role completes contracts")}
  end if;
  update ${contracts} set status = 'completed'
  where status = 'active' and ends_on is not null and ends_on < current_date;
  get diagnostics done = row_count;
  return done;
end;
$$;

${serviceGrant(`${schema}.complete_billing_contracts()`)}

create or replace function ${schema}.billing_contract_metered_mode(tenant ${ctx.idType})
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select c.metered_mode from ${contracts} c
  where c.tenant = billing_contract_metered_mode.tenant and c.status = 'active'
  order by c.starts_on desc nulls last
  limit 1
$$;

${userGrant(`${schema}.billing_contract_metered_mode(${ctx.idType})`)}

${commissionSql}
`;
}

function commissionTables(
  ctx: BlockSqlContext,
  schema: string,
  contracts: string,
): string {
  const value = ctx.option("partnerCommission");

  const statusPermission =
    isRecord(value) && typeof value["statusPermission"] === "string"
      ? value["statusPermission"]
      : ctx.permissionKey(
          "commissionStatus",
          OPERATIONS["billing.commissionStatus"],
        );

  const isPlatform = ctx.of("permissions").fn("is_platform");
  const rates = `${schema}.partner_commission_rates`;
  const entries = `${schema}.partner_commission_entries`;

  return `
create table if not exists ${rates} (
  partner_id uuid not null,
  year integer not null check (year > 0),
  rate_bps integer not null check (rate_bps between 0 and 10000),
  primary key (partner_id, year)
);
${lockTable(rates)}

create table if not exists ${entries} (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null,
  contract_id uuid not null references ${contracts} (id),
  document_id text not null,
  kind text not null check (kind in ('invoice', 'credit_note')),
  contract_year integer not null,
  base_amount bigint not null,
  amount bigint not null,
  currency text not null,
  rate_bps integer not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'paid')),
  unique (document_id, contract_id)
);
${lockTable(entries)}

create or replace function ${schema}.partner_commission_entries_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    ${fail("BILLING_COMMISSION_APPEND_ONLY", "Commission entries are append-only")}
  end if;
  if tg_op = 'UPDATE' then
    if current_setting('better_supabase.commission_status', true) is distinct from '1' then
      ${fail("BILLING_COMMISSION_APPEND_ONLY", "Commission status changes go through set_partner_commission_status")}
    end if;
    if (old.status, new.status) not in (('pending', 'approved'), ('approved', 'paid')) then
      ${fail("BILLING_COMMISSION_STATUS", "Commission status only moves forward")}
    end if;
    if new.document_id is distinct from old.document_id
      or new.amount is distinct from old.amount
      or new.contract_id is distinct from old.contract_id then
      ${fail("BILLING_COMMISSION_APPEND_ONLY", "Only the status of a commission entry can change")}
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists partner_commission_entries_guard on ${entries};
create trigger partner_commission_entries_guard
  before update or delete on ${entries}
  for each row execute function ${schema}.partner_commission_entries_guard();

create or replace function ${schema}.partner_commission_entries_for(partner uuid)
returns setof ${entries}
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.of("partners").fn("partner_can")}(partner, ${partnerPermission(ctx.of("partners"), "commissionRead")})) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to read this partner's commission")}
  end if;
  return query
    select * from ${entries} e
    where e.partner_id = partner_commission_entries_for.partner;
end;
$$;

${userGrant(`${schema}.partner_commission_entries_for(uuid)`)}

create or replace function ${schema}.set_partner_commission_status(id uuid, status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_updated bigint;
begin
  if not (${SERVICE_CALLER} or ${isPlatform}(${sqlString(statusPermission)})) then
    ${fail("BILLING_FORBIDDEN", "Not allowed to change a commission status")}
  end if;
  perform set_config('better_supabase.commission_status', '1', true);
  update ${entries} e set status = set_partner_commission_status.status where e.id = set_partner_commission_status.id;
  -- Read before the perform below, which sets found.
  get diagnostics v_updated = row_count;
  perform set_config('better_supabase.commission_status', '', true);
  if v_updated = 0 then
    ${fail("BILLING_COMMISSION_MISSING", "No such commission entry")}
  end if;
end;
$$;

${userGrant(`${schema}.set_partner_commission_status(uuid, text)`)}

create or replace function ${schema}.record_partner_commission(
  document_id text,
  kind text,
  contract uuid,
  period_start date,
  base_amount bigint,
  currency text,
  source_document text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  row ${contracts};
  year integer;
  rate integer;
  entry uuid;
begin
  if not ${SERVICE_CALLER} then
    ${fail("BILLING_FORBIDDEN", "Only the service role records commission")}
  end if;
  if record_partner_commission.kind not in ('invoice', 'credit_note') then
    ${fail("BILLING_COMMISSION_KIND", "kind must be invoice or credit_note")}
  end if;
  select * into row from ${contracts} c where c.id = record_partner_commission.contract;
  if not found or row.partner is null or row.starts_on is null then
    return null;
  end if;
  year := extract(year from age(record_partner_commission.period_start, row.starts_on))::integer + 1;
  if year < 1 or year > row.term_years then
    return null;
  end if;
  if record_partner_commission.kind = 'credit_note' then
    select e.rate_bps into rate
    from ${entries} e
    where e.contract_id = row.id
      and e.kind = 'invoice'
      and (record_partner_commission.source_document is null or e.document_id = record_partner_commission.source_document)
    order by e.document_id
    limit 1;
  else
    select (item ->> 'rateBps')::integer into rate
    from jsonb_array_elements(row.commission_rates) item
    where (item ->> 'year')::integer = year;
  end if;
  if rate is null then
    return null;
  end if;
  insert into ${entries} (
    partner_id, contract_id, document_id, kind, contract_year, base_amount, amount, currency, rate_bps
  ) values (
    row.partner, row.id, record_partner_commission.document_id, record_partner_commission.kind, year,
    record_partner_commission.base_amount,
    case when record_partner_commission.kind = 'credit_note' then -1 else 1 end
      * (record_partner_commission.base_amount * rate / 10000),
    record_partner_commission.currency, rate
  )
  on conflict (document_id, contract_id) do nothing
  returning id into entry;
  if entry is null then
    select e.id into entry from ${entries} e
    where e.document_id = record_partner_commission.document_id and e.contract_id = row.id;
  end if;
  return entry;
end;
$$;

${serviceGrant(`${schema}.record_partner_commission(text, text, uuid, date, bigint, text, text)`)}
`;
}
