import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  fail,
  lockTable,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The mandate states, in the order a mandate moves through them. */
const STATUSES = ["pending", "active", "revoked", "completed"] as const;

/** The payload keys of every `payment_mandate.*` event. */
export const MANDATE_PAYLOAD = [
  "organizationId",
  "id",
  "payerType",
  "payerId",
  "reference",
  "status",
  "collections",
  "retryAttempts",
  "nextRetryOn",
  "requestDue",
] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** The `payment_mandates` table, its policy and its indexes. */
export function mandateTable(ctx: BlockSqlContext): string {
  const mandates = ctx.table("mandates");
  const payments = ctx.table("payments");
  const x = (column: string): string => ctx.col("mandates", column);
  const p = (column: string): string => ctx.col("payments", column);
  const read = ctx.permission("read", moduleOperations("payments").read);

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("mandates").name}_${suffix}`);

  return `
-- A SEPA direct debit mandate the tenant keeps for a payer (a registered
-- subject): the unique mandate reference (MndtId), the day the debtor signed,
-- the debtor's account, how many collections were made under it, and its
-- revocation. capture_id is the small online payment that captured it:
-- the mandate is pending until that payment succeeds. The retry columns hold
-- the policy after a reversal (storno): retry_after_days days after it, at
-- most retry_max_attempts times, then request_due asks for a payment request.
create table if not exists ${mandates} (
  ${x("id")} uuid primary key default gen_random_uuid(),
  ${x("tenant")} ${ctx.idType} not null,
  ${x("payerType")} text not null,
  ${x("payerId")} text not null,
  ${x("provider")} text check (${x("provider")} is null or length(${x("provider")}) between 1 and 40),
  ${x("reference")} text not null check (length(${x("reference")}) between 1 and 35
    and ${x("reference")} ~ '^[A-Za-z0-9/?:().,''+-]+$' and ${x("reference")} !~ '^/|/$|//'),
  ${x("scheme")} text not null default 'sepa_core' check (${x("scheme")} in ('sepa_core', 'sepa_b2b')),
  ${x("signedOn")} date not null,
  ${x("debtorName")} text not null check (length(${x("debtorName")}) between 1 and 70),
  ${x("debtorIban")} text not null check (${x("debtorIban")} ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  ${x("debtorBic")} text check (${x("debtorBic")} is null or ${x("debtorBic")} ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  ${x("oneOff")} boolean not null default false,
  ${x("status")} text not null default 'pending' check (${x("status")} in (${list(STATUSES)})),
  ${x("collections")} integer not null default 0 check (${x("collections")} >= 0),
  ${x("lastCollectedOn")} date,
  ${x("final")} boolean not null default false,
  ${x("firstPayment")} uuid references ${payments} (${p("id")}) on delete set null,
  ${x("activatedAt")} timestamptz,
  ${x("revokedOn")} date,
  ${x("revokedReason")} text check (${x("revokedReason")} is null or length(${x("revokedReason")}) <= 1000),
  ${x("retryAfterDays")} integer not null default 3 check (${x("retryAfterDays")} >= 1 and ${x("retryAfterDays")} <= 60),
  ${x("retryMaxAttempts")} integer not null default 3 check (${x("retryMaxAttempts")} >= 0 and ${x("retryMaxAttempts")} <= 10),
  ${x("retryAttempts")} integer not null default 0 check (${x("retryAttempts")} >= 0),
  ${x("reversedOn")} date,
  ${x("nextRetryOn")} date,
  ${x("requestDue")} boolean not null default false,
  ${x("createdBy")} uuid,
  ${x("createdAt")} timestamptz not null default now(),
  ${x("updatedAt")} timestamptz not null default now(),
  unique (${x("tenant")}, ${x("reference")})
);
create index if not exists ${index("payer_idx")} on ${mandates} (${x("tenant")}, ${x("payerType")}, ${x("payerId")});
create index if not exists ${index("retry_idx")} on ${mandates} (${x("tenant")}, ${x("nextRetryOn")}) where ${x("nextRetryOn")} is not null;
create index if not exists ${index("capture_idx")} on ${mandates} (${x("firstPayment")}) where ${x("firstPayment")} is not null;
${lockTable(mandates, { read: true })}
drop policy if exists ${index("read")} on ${mandates};
${renderPolicy(makePolicy({ table: mandates, name: index("read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(x("tenant"), read) }), { target: mandates })}
`;
}

/**
 * What the payment functions need to activate a mandate when its payment
 * succeeds.
 */
function mandateJson(ctx: BlockSqlContext, row: string): string {
  const x = (column: string): string => ctx.col("mandates", column);

  return `jsonb_build_object('id', ${row}.${x("id")}, 'organizationId', ${row}.${x("tenant")}, 'payerType', ${row}.${x("payerType")},
      'payerId', ${row}.${x("payerId")}, 'provider', ${row}.${x("provider")}, 'reference', ${row}.${x("reference")},
      'scheme', ${row}.${x("scheme")}, 'signedOn', ${row}.${x("signedOn")}, 'debtorName', ${row}.${x("debtorName")},
      'debtorIban', ${row}.${x("debtorIban")}, 'debtorBic', ${row}.${x("debtorBic")}, 'oneOff', ${row}.${x("oneOff")},
      'status', ${row}.${x("status")},
      'sequence', case when ${row}.${x("oneOff")} then 'OOFF' when ${row}.${x("collections")} = 0 then 'FRST' else 'RCUR' end,
      'collections', ${row}.${x("collections")}, 'lastCollectedOn', ${row}.${x("lastCollectedOn")}, 'final', ${row}.${x("final")},
      'firstPaymentId', ${row}.${x("firstPayment")}, 'activatedAt', ${row}.${x("activatedAt")},
      'revokedOn', ${row}.${x("revokedOn")}, 'revokedReason', ${row}.${x("revokedReason")},
      'retryAfterDays', ${row}.${x("retryAfterDays")}, 'retryMaxAttempts', ${row}.${x("retryMaxAttempts")},
      'retryAttempts', ${row}.${x("retryAttempts")}, 'reversedOn', ${row}.${x("reversedOn")},
      'nextRetryOn', ${row}.${x("nextRetryOn")}, 'requestDue', ${row}.${x("requestDue")},
      'createdBy', ${row}.${x("createdBy")}, 'createdAt', ${row}.${x("createdAt")}, 'updatedAt', ${row}.${x("updatedAt")})`;
}

/** Records a `payment_mandate.*` event for the mandate row `row`. */
function mandateRecord(
  ctx: BlockSqlContext,
  type: string,
  row: string,
  summary?: string,
): string {
  const x = (column: string): string => ctx.col("mandates", column);

  return ctx.record({
    type,
    payload: `jsonb_build_object('organizationId', ${row}.${x("tenant")}, 'id', ${row}.${x("id")}, 'payerType', ${row}.${x("payerType")}, 'payerId', ${row}.${x("payerId")}, 'reference', ${row}.${x("reference")}, 'status', ${row}.${x("status")}, 'collections', ${row}.${x("collections")}, 'retryAttempts', ${row}.${x("retryAttempts")}, 'nextRetryOn', ${row}.${x("nextRetryOn")}, 'requestDue', ${row}.${x("requestDue")})`,
    subject: `'payment-mandates/' || ${row}.${x("id")}::text`,
    tenant: `${row}.${x("tenant")}`,
    audit:
      summary === undefined
        ? false
        : {
            category: "billing",
            targetType: "payment_mandate",
            recordId: `${row}.${x("id")}::text`,
            targetLabel: `${row}.${x("reference")}`,
            summary: `'${summary}'`,
          },
  });
}

/** The SQL that activates the pending mandate whose first payment is `v_row`. */
export function activateMandate(ctx: BlockSqlContext): string {
  const mandates = ctx.table("mandates");
  const x = (column: string): string => ctx.col("mandates", column);
  const p = (column: string): string => ctx.col("payments", column);

  return `
  if v_row.${p("status")} = 'succeeded' and v_old.${p("status")} is distinct from 'succeeded' then
    select * into v_mandate from ${mandates} m
      where m.${x("firstPayment")} = v_row.${p("id")} and m.${x("status")} = 'pending' for update;
    if found then
      update ${mandates} m set ${x("status")} = 'active', ${x("activatedAt")} = now(), ${x("updatedAt")} = now()
        where m.${x("id")} = v_mandate.${x("id")}
        returning * into v_mandate;
      ${mandateRecord(ctx, "payment_mandate.activated", "v_mandate", "activated a payment mandate")}
    end if;
  end if;`;
}

/** The mandate functions of the payments module. */
export function mandateFunctions(ctx: BlockSqlContext): string {
  const mandates = ctx.table("mandates");
  const payments = ctx.table("payments");
  const x = (column: string): string => ctx.col("mandates", column);
  const p = (column: string): string => ctx.col("payments", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const ops = moduleOperations("payments");
  const read = ctx.permission("read", ops.read);
  const write = ctx.permission("write", ops.write);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "PAYMENT_MANDATE_NOT_FOUND",
    "no such payment mandate you can change",
    "P0002",
  );

  return `
-- Saves a SEPA mandate for a payer (a registered subject). mandate:
-- { reference (default MND- and 16 characters), scheme (sepa_core, the
-- default, or sepa_b2b), signedOn (default today), debtorName, debtorIban,
-- debtorBic, oneOff, provider, activated (default false: the mandate waits for
-- its first online payment, see link_payment_mandate), retryAfterDays (3),
-- retryMaxAttempts (3) }. The reference is unique per tenant; saving the same
-- reference again for the same payer and account returns the mandate saved first.
-- @bsb-human-only
create or replace function ${fn("create_payment_mandate")}(tenant ${idType}, payer_type text, payer_id text, mandate jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_mandate jsonb := coalesce(create_payment_mandate.mandate, '{}'::jsonb);
  v_row ${mandates}%rowtype;
  v_reference text := coalesce(nullif(trim(v_mandate ->> 'reference'), ''), 'MND-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16)));
  v_iban text := upper(regexp_replace(coalesce(v_mandate ->> 'debtorIban', ''), '\\s', '', 'g'));
  v_bic text := nullif(upper(trim(v_mandate ->> 'debtorBic')), '');
  v_signed date;
  v_after integer;
  v_max integer;
  v_active boolean := coalesce((v_mandate ->> 'activated')::boolean, false);
begin
  if not ${can("create_payment_mandate.tenant", write)} then
    ${fail("PAYMENTS_FORBIDDEN", "not allowed to take payments")}
  end if;
  if create_payment_mandate.payer_type is null or create_payment_mandate.payer_id is null
    or not ${subjectInTenant(ctx, "create_payment_mandate.payer_type", "create_payment_mandate.payer_id", "create_payment_mandate.tenant")} then
    ${invalid("PAYMENT_SUBJECT_INVALID", "the payer is unknown or not in this organization")}
  end if;
  begin
    v_signed := coalesce((v_mandate ->> 'signedOn')::date, current_date);
    v_after := coalesce((v_mandate ->> 'retryAfterDays')::integer, 3);
    v_max := coalesce((v_mandate ->> 'retryMaxAttempts')::integer, 3);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      ${invalid("PAYMENT_MANDATE_INVALID", "signedOn is a date and the retry numbers are whole numbers")}
  end;
  if v_signed > current_date then
    ${invalid("PAYMENT_MANDATE_INVALID", "a mandate is signed on or before today")}
  end if;
  if v_after < 1 or v_after > 60 or v_max < 0 or v_max > 10 then
    ${invalid("PAYMENT_MANDATE_INVALID", "retryAfterDays is 1 to 60 and retryMaxAttempts 0 to 10")}
  end if;
  if coalesce(v_mandate ->> 'scheme', 'sepa_core') not in ('sepa_core', 'sepa_b2b')
    or v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or coalesce(trim(v_mandate ->> 'debtorName'), '') = ''
    or length(trim(v_mandate ->> 'debtorName')) > 70
    or (v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$')
    or length(v_reference) > 35 or v_reference !~ '^[A-Za-z0-9/?:().,''+-]+$' or v_reference ~ '^/|/$|//' then
    ${invalid("PAYMENT_MANDATE_INVALID", "a mandate has a scheme, a reference of at most 35 SEPA characters, the debtor's name and a valid IBAN")}
  end if;
  begin
    insert into ${mandates} (${x("tenant")}, ${x("payerType")}, ${x("payerId")}, ${x("provider")}, ${x("reference")}, ${x("scheme")},
      ${x("signedOn")}, ${x("debtorName")}, ${x("debtorIban")}, ${x("debtorBic")}, ${x("oneOff")}, ${x("status")}, ${x("activatedAt")},
      ${x("retryAfterDays")}, ${x("retryMaxAttempts")}, ${x("createdBy")})
    values (create_payment_mandate.tenant, create_payment_mandate.payer_type, create_payment_mandate.payer_id,
      nullif(trim(v_mandate ->> 'provider'), ''), v_reference, coalesce(v_mandate ->> 'scheme', 'sepa_core'),
      v_signed, trim(v_mandate ->> 'debtorName'), v_iban, v_bic, coalesce((v_mandate ->> 'oneOff')::boolean, false),
      case when v_active then 'active' else 'pending' end, case when v_active then now() end,
      v_after, v_max, auth.uid())
    returning * into v_row;
  exception
    when unique_violation then
      -- The same reference for the same payer and account is the same mandate.
      select * into v_row from ${mandates} y
        where y.${x("tenant")} = create_payment_mandate.tenant and y.${x("reference")} = v_reference
          and y.${x("payerType")} = create_payment_mandate.payer_type and y.${x("payerId")} = create_payment_mandate.payer_id
          and y.${x("debtorIban")} = v_iban;
      if found then
        return ${mandateJson(ctx, "v_row")};
      end if;
      ${conflict("PAYMENT_MANDATE_TAKEN", "this mandate reference is already used")}
  end;
  ${mandateRecord(ctx, "payment_mandate.created", "v_row", "created a payment mandate")}
  return ${mandateJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("create_payment_mandate")}(${idType}, text, text, jsonb)`)}

-- Names the online payment that captures a pending mandate. The mandate turns
-- active when that payment succeeds, or at once when it already has.
create or replace function ${fn("link_payment_mandate")}(mandate_id uuid, payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${mandates}%rowtype;
  v_payment ${payments}%rowtype;
begin
  select * into v_row from ${mandates} x where x.${x("id")} = link_payment_mandate.mandate_id for update;
  if not found or not ${can(`v_row.${x("tenant")}`, write)} then
    ${notFound}
  end if;
  ${loadRecordUnguarded(`select * into v_payment from ${payments} y where y.${p("id")} = link_payment_mandate.payment_id and y.${p("tenant")} = v_row.${x("tenant")};`, fail("PAYMENT_NOT_FOUND", "no such payment you can read", "P0002"), "parent record")}
  if v_row.${x("status")} <> 'pending' then
    ${conflict("PAYMENT_MANDATE_NOT_PENDING", "only a pending mandate waits for its first payment")}
  end if;
  if v_payment.${p("status")} in ('failed', 'cancelled') then
    ${conflict("PAYMENT_MANDATE_PAYMENT_ENDED", "the payment failed or was cancelled")}
  end if;
  update ${mandates} x set ${x("firstPayment")} = v_payment.${p("id")},
    ${x("provider")} = coalesce(x.${x("provider")}, v_payment.${p("provider")}),
    ${x("status")} = case when v_payment.${p("status")} = 'succeeded' then 'active' else x.${x("status")} end,
    ${x("activatedAt")} = case when v_payment.${p("status")} = 'succeeded' then now() else x.${x("activatedAt")} end,
    ${x("updatedAt")} = now()
  where x.${x("id")} = v_row.${x("id")}
  returning * into v_row;
  if v_row.${x("status")} = 'active' then
    ${mandateRecord(ctx, "payment_mandate.activated", "v_row", "activated a payment mandate")}
  end if;
  return ${mandateJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("link_payment_mandate")}(uuid, uuid)`)}

create or replace function ${fn("get_payment_mandate")}(mandate_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row ${mandates}%rowtype;
begin
  select * into v_row from ${mandates} x where x.${x("id")} = get_payment_mandate.mandate_id;
  if not found or not ${can(`v_row.${x("tenant")}`, read)} then
    ${notFound}
  end if;
  return ${mandateJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("get_payment_mandate")}(uuid)`)}

-- A tenant's mandates, newest first. filters is { payerType, payerId, status,
-- retryDueOn (a date: the mandates whose retry is due on or before it),
-- requestDue (true: those that wait for a payment request), limit }.
create or replace function ${fn("list_payment_mandates")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payment_mandates.filters, '{}'::jsonb);
  v_due date;
  v_limit integer;
begin
  if not ${can("list_payment_mandates.tenant", read)} then
    ${fail("PAYMENTS_FORBIDDEN", "not allowed to read payments")}
  end if;
  begin
    v_due := (v_filters ->> 'retryDueOn')::date;
    v_limit := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
  exception
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      ${invalid("PAYMENT_MANDATE_INVALID", "retryDueOn is a date and limit a whole number")}
  end;
  return coalesce((select jsonb_agg(${mandateJson(ctx, "s")} order by s.${x("createdAt")} desc, s.${x("id")})
    from (select * from ${mandates} x
      where x.${x("tenant")} = list_payment_mandates.tenant
        and (v_filters ->> 'payerType' is null or x.${x("payerType")} = v_filters ->> 'payerType')
        and (v_filters ->> 'payerId' is null or x.${x("payerId")} = v_filters ->> 'payerId')
        and (v_filters ->> 'status' is null or x.${x("status")} = v_filters ->> 'status')
        and (v_due is null or (x.${x("nextRetryOn")} is not null and x.${x("nextRetryOn")} <= v_due))
        and (coalesce((v_filters ->> 'requestDue')::boolean, false) = false or x.${x("requestDue")})
      order by x.${x("createdAt")} desc, x.${x("id")}
      limit v_limit) s), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_payment_mandates")}(${idType}, jsonb)`)}

-- Revokes a mandate from a day on (default today): no collection on or after
-- it, and no retry. A revoked or completed mandate is a conflict.
create or replace function ${fn("revoke_payment_mandate")}(mandate_id uuid, revoked_on date default null, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${mandates}%rowtype;
begin
  select * into v_row from ${mandates} x where x.${x("id")} = revoke_payment_mandate.mandate_id for update;
  if not found or not ${can(`v_row.${x("tenant")}`, write)} then
    ${notFound}
  end if;
  if v_row.${x("status")} in ('revoked', 'completed') then
    ${conflict("PAYMENT_MANDATE_ENDED", "the mandate is already revoked or completed")}
  end if;
  update ${mandates} x set ${x("status")} = 'revoked', ${x("revokedOn")} = coalesce(revoke_payment_mandate.revoked_on, current_date),
    ${x("revokedReason")} = left(nullif(trim(revoke_payment_mandate.reason), ''), 1000),
    ${x("nextRetryOn")} = null, ${x("requestDue")} = false, ${x("updatedAt")} = now()
  where x.${x("id")} = v_row.${x("id")}
  returning * into v_row;
  ${mandateRecord(ctx, "payment_mandate.revoked", "v_row", "revoked a payment mandate")}
  return ${mandateJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("revoke_payment_mandate")}(uuid, date, text)`)}

-- Counts a collection under an active mandate, as directDebitBatch does once
-- the bank accepts the file: the next sequence is RCUR, or the mandate
-- completes on a one-off or a final collection. A collection made while a
-- retry waits is that retry; any other collection starts the retry count over.
create or replace function ${fn("record_payment_mandate_collection")}(mandate_id uuid, collected_on date default null, final boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${mandates}%rowtype;
  v_on date := coalesce(record_payment_mandate_collection.collected_on, current_date);
  v_retry boolean;
  v_end boolean;
begin
  select * into v_row from ${mandates} x where x.${x("id")} = record_payment_mandate_collection.mandate_id for update;
  if not found or not ${can(`v_row.${x("tenant")}`, write)} then
    ${notFound}
  end if;
  if v_row.${x("status")} <> 'active' or (v_row.${x("revokedOn")} is not null and v_row.${x("revokedOn")} <= v_on) then
    ${conflict("PAYMENT_MANDATE_NOT_ACTIVE", "only an active mandate can be collected")}
  end if;
  v_retry := v_row.${x("nextRetryOn")} is not null or v_row.${x("requestDue")};
  v_end := v_row.${x("oneOff")} or coalesce(record_payment_mandate_collection.final, false);
  update ${mandates} x set ${x("collections")} = x.${x("collections")} + 1, ${x("lastCollectedOn")} = v_on,
    ${x("final")} = v_end and not x.${x("oneOff")}, ${x("status")} = case when v_end then 'completed' else x.${x("status")} end,
    ${x("retryAttempts")} = case when v_retry then x.${x("retryAttempts")} else 0 end,
    ${x("nextRetryOn")} = null, ${x("requestDue")} = false, ${x("updatedAt")} = now()
  where x.${x("id")} = v_row.${x("id")}
  returning * into v_row;
  ${mandateRecord(ctx, "payment_mandate.collected", "v_row")}
  return ${mandateJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("record_payment_mandate_collection")}(uuid, date, boolean)`)}

-- A collection came back (a storno). While retryable is true, the mandate is
-- active and fewer than retry_max_attempts retries were made, the next try is
-- retry_after_days after reversed_on (next_retry_on). Past that, or for a
-- reason a retry can't fix (retryable false: no mandate, closed account),
-- request_due is set: the payer is asked to pay online instead.
create or replace function ${fn("reverse_payment_mandate_collection")}(mandate_id uuid, reversed_on date default null, retryable boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${mandates}%rowtype;
  v_on date := coalesce(reverse_payment_mandate_collection.reversed_on, current_date);
  v_retry boolean;
begin
  select * into v_row from ${mandates} x where x.${x("id")} = reverse_payment_mandate_collection.mandate_id for update;
  if not found or not ${can(`v_row.${x("tenant")}`, write)} then
    ${notFound}
  end if;
  if v_row.${x("collections")} = 0 then
    ${conflict("PAYMENT_MANDATE_NOT_COLLECTED", "nothing was collected under this mandate")}
  end if;
  v_retry := coalesce(reverse_payment_mandate_collection.retryable, true) and v_row.${x("status")} = 'active'
    and v_row.${x("retryAttempts")} < v_row.${x("retryMaxAttempts")};
  update ${mandates} x set ${x("reversedOn")} = v_on,
    ${x("retryAttempts")} = case when v_retry then x.${x("retryAttempts")} + 1 else x.${x("retryAttempts")} end,
    ${x("nextRetryOn")} = case when v_retry then v_on + x.${x("retryAfterDays")} end,
    ${x("requestDue")} = not v_retry, ${x("updatedAt")} = now()
  where x.${x("id")} = v_row.${x("id")}
  returning * into v_row;
  ${mandateRecord(ctx, "payment_mandate.reversed", "v_row", "recorded a payment mandate reversal")}
  return ${mandateJson(ctx, "v_row")};
end;
$$;
${userGrant(`${fn("reverse_payment_mandate_collection")}(uuid, date, boolean)`)}
`;
}
