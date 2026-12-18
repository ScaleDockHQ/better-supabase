import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { documentType } from "../document-type.ts";
import { flowLink } from "../links.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import {
  branchOnFound,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import {
  conflict,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { activateMandate } from "./payments-mandates.ts";
import {
  paymentListingsSql,
  paymentMethodReadDeleteSql,
  payoutEventBranchSql,
} from "./payments-payouts-sql.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The keys the payment reads return next to the extra columns. */
export const PAYMENT_RESERVED = ["fields", "accountReference"] as const;

const STATUSES =
  "('requires_action', 'processing', 'authorized', 'succeeded', 'failed', 'cancelled')";

const UUID =
  "'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'";

/** The payments module's functions. */
export function paymentsFunctions(ctx: BlockSqlContext): string {
  const accounts = ctx.table("accounts");
  const payments = ctx.table("payments");
  const refunds = ctx.table("refunds");
  const disputes = ctx.table("disputes");
  const methods = ctx.table("methods");
  const payouts = ctx.table("payouts");
  const events = ctx.table("providerEvents");
  const a = (column: string): string => ctx.col("accounts", column);
  const p = (column: string): string => ctx.col("payments", column);
  const r = (column: string): string => ctx.col("refunds", column);
  const d = (column: string): string => ctx.col("disputes", column);
  const m = (column: string): string => ctx.col("methods", column);
  const po = (column: string): string => ctx.col("payouts", column);
  const e = (column: string): string => ctx.col("providerEvents", column);
  const fn = (name: string): string => ctx.fn(name);

  const idType = ctx.idType;
  const extras = ctx.extraColumns("payments", PAYMENT_RESERVED);
  const extra = extraFieldsArg(extras);
  const ops = moduleOperations("payments");
  const read = ctx.permission("read", ops.read);
  const write = ctx.permission("write", ops.write);
  const manage = ctx.permission("manage", ops.manage);

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = (message: string): string =>
    fail("PAYMENTS_FORBIDDEN", message);

  const invalid = (code: string, message: string): string =>
    fail(code, message, "22023");

  const notFound = fail(
    "PAYMENT_NOT_FOUND",
    "no such payment you can read",
    "P0002",
  );

  const invoices = ctx.installed("invoices")
    ? {
        type: documentType(ctx.of("invoices"), "invoices", "invoice"),
        record: ctx.of("invoices").fn("record_invoice_payment"),
      }
    : undefined;

  const orders = ctx.installed("orders")
    ? {
        type: documentType(ctx.of("orders"), "orders", "order"),
        record: ctx.of("orders").fn("record_payment"),
      }
    : undefined;

  const accountJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${a("id")}, 'organizationId', ${row}.${a("tenant")}, 'provider', ${row}.${a("provider")},
      'reference', ${row}.${a("reference")}, 'status', ${row}.${a("status")}, 'capabilities', ${row}.${a("capabilities")},
      'isDefault', ${row}.${a("isDefault")}, 'credentialRef', ${row}.${a("credentialRef")},
      'createdAt', ${row}.${a("createdAt")}, 'updatedAt', ${row}.${a("updatedAt")})`;

  const paymentJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${p("id")}, 'organizationId', ${row}.${p("tenant")}, 'subjectType', ${row}.${p("subjectType")},
      'subjectId', ${row}.${p("subjectId")}, 'accountId', ${row}.${p("account")},
      'accountReference', (select y.${a("reference")} from ${accounts} y where y.${a("id")} = ${row}.${p("account")}),
      'provider', ${row}.${p("provider")}, 'reference', ${row}.${p("reference")}, 'idempotencyKey', ${row}.${p("idempotencyKey")},
      'amount', ${row}.${p("amount")}::text, 'currency', ${row}.${p("currency")}, 'captured', ${row}.${p("captured")}::text,
      'refunded', ${row}.${p("refunded")}::text, 'status', ${row}.${p("status")}, 'captureMethod', ${row}.${p("captureMethod")},
      'customer', ${row}.${p("customer")}, 'failureCode', ${row}.${p("failureCode")}, 'failureReason', ${row}.${p("failureReason")},
      'description', ${row}.${p("description")}, 'metadata', ${row}.${p("metadata")}, 'settledAt', ${row}.${p("settledAt")},
      'createdBy', ${row}.${p("createdBy")}, 'createdAt', ${row}.${p("createdAt")}, 'updatedAt', ${row}.${p("updatedAt")}${extraFieldsJson(row, extras)})`;

  const refundJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${r("id")}, 'organizationId', ${row}.${r("tenant")}, 'paymentId', ${row}.${r("payment")},
      'reference', ${row}.${r("reference")}, 'idempotencyKey', ${row}.${r("idempotencyKey")}, 'amount', ${row}.${r("amount")}::text,
      'currency', ${row}.${r("currency")}, 'status', ${row}.${r("status")}, 'reason', ${row}.${r("reason")},
      'settledAt', ${row}.${r("settledAt")}, 'createdBy', ${row}.${r("createdBy")}, 'createdAt', ${row}.${r("createdAt")},
      'updatedAt', ${row}.${r("updatedAt")})`;

  const disputeJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${d("id")}, 'organizationId', ${row}.${d("tenant")}, 'paymentId', ${row}.${d("payment")},
      'reference', ${row}.${d("reference")}, 'amount', ${row}.${d("amount")}::text, 'currency', ${row}.${d("currency")},
      'status', ${row}.${d("status")}, 'reason', ${row}.${d("reason")}, 'evidenceDueAt', ${row}.${d("evidenceDueAt")},
      'closedAt', ${row}.${d("closedAt")}, 'createdAt', ${row}.${d("createdAt")}, 'updatedAt', ${row}.${d("updatedAt")})`;

  const methodJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${m("id")}, 'organizationId', ${row}.${m("tenant")}, 'payerType', ${row}.${m("payerType")},
      'payerId', ${row}.${m("payerId")}, 'provider', ${row}.${m("provider")}, 'customer', ${row}.${m("customer")},
      'reference', ${row}.${m("reference")}, 'type', ${row}.${m("type")}, 'brand', ${row}.${m("brand")}, 'last4', ${row}.${m("last4")},
      'expires', ${row}.${m("expires")}, 'mandateReference', ${row}.${m("mandateReference")}, 'mandateStatus', ${row}.${m("mandateStatus")},
      'isDefault', ${row}.${m("isDefault")}, 'createdAt', ${row}.${m("createdAt")}, 'updatedAt', ${row}.${m("updatedAt")})`;

  const paymentRecord = (
    type: string,
    row: string,
    audit: boolean,
    key?: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${p("tenant")}, 'id', ${row}.${p("id")}, 'subjectType', ${row}.${p("subjectType")}, 'subjectId', ${row}.${p("subjectId")}, 'provider', ${row}.${p("provider")}, 'reference', ${row}.${p("reference")}, 'amount', ${row}.${p("amount")}::text, 'captured', ${row}.${p("captured")}::text, 'currency', ${row}.${p("currency")}, 'status', ${row}.${p("status")})`,
      subject: `'payments/' || ${row}.${p("id")}::text`,
      tenant: `${row}.${p("tenant")}`,
      ...(key === undefined
        ? {}
        : { key: `'${type}:' || ${row}.${p("id")}::text` }),
      audit: audit
        ? {
            category: "billing",
            targetType: "payment",
            recordId: `${row}.${p("id")}::text`,
            summary: "'opened a payment'",
          }
        : false,
    });

  const refundRecord = (type: string, row: string, keyed: boolean): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${r("tenant")}, 'id', ${row}.${r("id")}, 'paymentId', ${row}.${r("payment")}, 'amount', ${row}.${r("amount")}::text, 'currency', ${row}.${r("currency")}, 'status', ${row}.${r("status")})`,
      subject: `'payment-refunds/' || ${row}.${r("id")}::text`,
      tenant: `${row}.${r("tenant")}`,
      ...(keyed ? { key: `'${type}:' || ${row}.${r("id")}::text` } : {}),
      audit:
        type === "payment_refund.created"
          ? {
              category: "billing",
              targetType: "payment_refund",
              recordId: `${row}.${r("id")}::text`,
              summary: "'opened a refund'",
            }
          : false,
    });

  const disputeRecord = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${d("tenant")}, 'id', ${row}.${d("id")}, 'paymentId', ${row}.${d("payment")}, 'amount', ${row}.${d("amount")}::text, 'currency', ${row}.${d("currency")}, 'status', ${row}.${d("status")}, 'reason', ${row}.${d("reason")})`,
      subject: `'payment-disputes/' || ${row}.${d("id")}::text`,
      tenant: `${row}.${d("tenant")}`,
      ...(type === "payment_dispute.closed"
        ? { key: `'${type}:' || ${row}.${d("id")}::text` }
        : {}),
      audit: false,
    });

  const payoutJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${po("id")}, 'tenantId', ${row}.${po("tenant")}, 'accountId', ${row}.${po("account")}, 'provider', ${row}.${po("provider")}, 'reference', ${row}.${po("reference")}, 'amount', ${row}.${po("amount")}, 'currency', ${row}.${po("currency")}, 'status', ${row}.${po("status")}, 'arrivalDate', ${row}.${po("arrivalDate")}, 'failureCode', ${row}.${po("failureCode")}, 'failureReason', ${row}.${po("failureReason")}, 'createdAt', ${row}.${po("createdAt")}, 'updatedAt', ${row}.${po("updatedAt")})`;

  const payoutRecord = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${po("tenant")}, 'id', ${row}.${po("id")}, 'accountId', ${row}.${po("account")}, 'provider', ${row}.${po("provider")}, 'reference', ${row}.${po("reference")}, 'amount', ${row}.${po("amount")}::text, 'currency', ${row}.${po("currency")}, 'status', ${row}.${po("status")})`,
      subject: `'payment-payouts/' || ${row}.${po("id")}::text`,
      tenant: `${row}.${po("tenant")}`,
      audit: false,
    });

  const accountRecord = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${a("tenant")}, 'id', ${row}.${a("id")}, 'provider', ${row}.${a("provider")}, 'reference', ${row}.${a("reference")}, 'status', ${row}.${a("status")})`,
      subject: `'payment-accounts/' || ${row}.${a("id")}::text`,
      tenant: `${row}.${a("tenant")}`,
      audit: {
        category: "configuration",
        targetType: "payment_account",
        recordId: `${row}.${a("id")}::text`,
        targetLabel: `${row}.${a("reference")}`,
        summary:
          type === "payment_account.created"
            ? "'connected a payment account'"
            : "'updated a payment account'",
      },
    });

  const methodRecord = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${m("tenant")}, 'id', ${row}.${m("id")}, 'payerType', ${row}.${m("payerType")}, 'payerId', ${row}.${m("payerId")}, 'provider', ${row}.${m("provider")}, 'type', ${row}.${m("type")})`,
      subject: `'payment-methods/' || ${row}.${m("id")}::text`,
      tenant: `${row}.${m("tenant")}`,
      audit: {
        category: "billing",
        targetType: "payment_method",
        recordId: `${row}.${m("id")}::text`,
        summary:
          type === "payment_method.created"
            ? "'saved a payment method'"
            : "'deleted a payment method'",
      },
    });

  // Records a succeeded payment v_row on its payable: an invoice payment, or
  // an order's payment. Only the service role settles, so a webhook does it.
  const settlePayment = `
  if v_row.${p("status")} = 'succeeded' and v_row.${p("settledAt")} is null and v_row.${p("captured")} > 0 and ${SERVICE_CALLER} then
    v_settle := false;${
      invoices
        ? `
    if v_row.${p("subjectType")} = ${sqlString(invoices.type)} and v_row.${p("subjectId")} ~ ${UUID} then
      perform ${invoices.record}(v_row.${p("subjectId")}::uuid, v_row.${p("captured")}, v_row.${p("currency")}::text, now(),
        v_row.${p("provider")}, coalesce(v_row.${p("reference")}, v_row.${p("id")}::text));
      v_settle := true;
    end if;`
        : ""
    }${
      orders
        ? `
    if v_row.${p("subjectType")} = ${sqlString(orders.type)} and v_row.${p("subjectId")} ~ ${UUID} then
      perform ${orders.record}(v_row.${p("subjectId")}::uuid, v_row.${p("provider")}, coalesce(v_row.${p("reference")}, v_row.${p("id")}::text),
        'succeeded', v_row.${p("currency")}::text, v_row.${p("amount")}, v_row.${p("captured")}, v_row.${p("refunded")});
      v_settle := true;
    end if;`
        : ""
    }
    if v_settle then
      update ${payments} x set ${p("settledAt")} = now() where x.${p("id")} = v_row.${p("id")} returning * into v_row;
    end if;
  end if;`;

  // Records a succeeded refund v_refund of the settled payment v_row on its
  // payable, once.
  const settleRefund = `
  if v_refund.${r("status")} = 'succeeded' and v_refund.${r("settledAt")} is null and v_row.${p("settledAt")} is not null and ${SERVICE_CALLER} then
    v_settle := false;${
      invoices
        ? `
    if v_row.${p("subjectType")} = ${sqlString(invoices.type)} then
      perform ${invoices.record}(v_row.${p("subjectId")}::uuid, -v_refund.${r("amount")}, v_row.${p("currency")}::text, now(),
        v_row.${p("provider")}, 'refund:' || coalesce(v_refund.${r("reference")}, v_refund.${r("id")}::text));
      v_settle := true;
    end if;`
        : ""
    }${
      orders
        ? `
    if v_row.${p("subjectType")} = ${sqlString(orders.type)} then
      perform ${orders.record}(v_row.${p("subjectId")}::uuid, v_row.${p("provider")}, coalesce(v_row.${p("reference")}, v_row.${p("id")}::text),
        'succeeded', v_row.${p("currency")}::text, v_row.${p("amount")}, v_row.${p("captured")}, v_row.${p("refunded")});
      v_settle := true;
    end if;`
        : ""
    }
    if v_settle then
      update ${refunds} x set ${r("settledAt")} = now() where x.${r("id")} = v_refund.${r("id")} returning * into v_refund;
    end if;
  end if;`;

  const paymentKeys = [
    { expr: `x.${p("createdAt")}`, dir: "desc", type: "timestamptz" },
    { expr: `x.${p("id")}`, dir: "asc", type: "uuid" },
  ] as const;

  const paymentList = {
    name: "list_payments",
    from: payments,
    alias: "x",
    where: [
      `x.${p("tenant")} = list_payments.tenant`,
      filterAny("status", `x.${p("status")}`),
      filterAny("provider", `x.${p("provider")}`),
      filterAny("subjectType", `x.${p("subjectType")}`),
      filterAny("subjectId", `x.${p("subjectId")}`),
      `(v_search is null or x.${p("reference")} ilike v_search or x.${p("description")} ilike v_search)`,
    ],
    keys: paymentKeys,
    sorts: { createdAt: paymentKeys },
    facets: { status: `x.${p("status")}`, provider: `x.${p("provider")}` },
    rowJson: paymentJson("x"),
    defaultLimit: 100,
    maxLimit: 1000,
    invalid: (message: string) => fail("PAYMENT_INVALID", message, "22023"),
  } as const;

  const payoutCtx = {
    idType,
    fn,
    can,
    read,
    write,
    forbidden,
    accounts,
    payouts,
    disputes,
    methods,
    a,
    d,
    m,
    po,
    disputeJson,
    methodJson,
    methodRecord,
    payoutJson,
    payoutRecord,
  };

  return `
-- Connects or updates a tenant's provider account, such as a Stripe Connect
-- account: reference is the provider's account id, credential_ref names a
-- key in the credentials block for a tenant that brings its own. The first
-- account of a provider, or one with is_default, is the one payments use.
create or replace function ${fn("save_payment_account")}(tenant ${idType}, provider text, reference text, status text default 'pending',
  capabilities jsonb default null, is_default boolean default null, credential_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${accounts}%rowtype;
  v_old ${accounts}%rowtype;
  v_default boolean;
begin
  if not ${can("save_payment_account.tenant", manage)} then
    ${forbidden("not allowed to manage payments")}
  end if;
  if coalesce(trim(save_payment_account.provider), '') = '' or coalesce(trim(save_payment_account.reference), '') = '' then
    ${invalid("PAYMENT_ACCOUNT_INVALID", "an account has a provider and the provider's account id")}
  end if;
  if coalesce(save_payment_account.status, 'pending') not in ('pending', 'active', 'restricted', 'disabled') then
    ${invalid("PAYMENT_ACCOUNT_INVALID", "status is pending, active, restricted or disabled")}
  end if;
  if save_payment_account.capabilities is not null and jsonb_typeof(save_payment_account.capabilities) <> 'object' then
    ${invalid("PAYMENT_ACCOUNT_INVALID", "capabilities is an object")}
  end if;
  select * into v_old from ${accounts} x
    where x.${a("provider")} = save_payment_account.provider and x.${a("reference")} = save_payment_account.reference
    for update;
  if found and v_old.${a("tenant")} is distinct from save_payment_account.tenant then
    ${conflict("PAYMENT_ACCOUNT_TAKEN", "this provider account belongs to another organization")}
  end if;
  v_default := coalesce(save_payment_account.is_default, v_old.${a("isDefault")}, not exists (
    select 1 from ${accounts} y where y.${a("tenant")} = save_payment_account.tenant and y.${a("provider")} = save_payment_account.provider and y.${a("isDefault")}));
  if v_default then
    update ${accounts} x set ${a("isDefault")} = false, ${a("updatedAt")} = now()
      where x.${a("tenant")} = save_payment_account.tenant and x.${a("provider")} = save_payment_account.provider
        and x.${a("isDefault")} and x.${a("reference")} <> save_payment_account.reference;
  end if;
  insert into ${accounts} as x (${a("tenant")}, ${a("provider")}, ${a("reference")}, ${a("status")}, ${a("capabilities")}, ${a("isDefault")}, ${a("credentialRef")})
  values (save_payment_account.tenant, save_payment_account.provider, save_payment_account.reference, coalesce(save_payment_account.status, 'pending'),
    coalesce(save_payment_account.capabilities, '{}'::jsonb), v_default, nullif(trim(save_payment_account.credential_ref), ''))
  on conflict (${a("provider")}, ${a("reference")}) do update set
    ${a("status")} = excluded.${a("status")},
    ${a("capabilities")} = coalesce(save_payment_account.capabilities, x.${a("capabilities")}),
    ${a("isDefault")} = excluded.${a("isDefault")},
    ${a("credentialRef")} = coalesce(excluded.${a("credentialRef")}, x.${a("credentialRef")}),
    ${a("updatedAt")} = now()
  returning * into v_row;
  if v_old.${a("id")} is null then
    ${accountRecord("payment_account.created", "v_row")}
  elsif v_old.${a("status")} is distinct from v_row.${a("status")} or v_old.${a("capabilities")} is distinct from v_row.${a("capabilities")}
    or v_old.${a("isDefault")} is distinct from v_row.${a("isDefault")} or v_old.${a("credentialRef")} is distinct from v_row.${a("credentialRef")} then
    ${accountRecord("payment_account.updated", "v_row")}
  end if;
  return ${accountJson("v_row")};
end;
$$;
${userGrant(`${fn("save_payment_account")}(${idType}, text, text, text, jsonb, boolean, text)`)}

-- The tenant's provider accounts, the default ones first.
create or replace function ${fn("list_payment_accounts")}(tenant ${idType})
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${can("list_payment_accounts.tenant", read)} then
    ${forbidden("not allowed to read payments")}
  end if;
  return coalesce((select jsonb_agg(${accountJson("x")} order by x.${a("isDefault")} desc, x.${a("createdAt")})
    from ${accounts} x where x.${a("tenant")} = list_payment_accounts.tenant), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_payment_accounts")}(${idType})`)}

-- Opens a payment of amount (minor units) in currency for the payable record
-- subject_type/subject_id. The same idempotency_key returns the payment it
-- opened first, and refuses one for another record or amount. The account is
-- account_id, else the tenant's default account of the provider, else none
-- (the platform's own account). The TypeScript client then creates the
-- provider's payment and calls sync_payment.
${extra.drop(fn("open_payment"), `${idType}, text, text, bigint, text, text, text, uuid, text, text, text, jsonb`)}
create or replace function ${fn("open_payment")}(tenant ${idType}, subject_type text, subject_id text, amount bigint, currency text,
  idempotency_key text, provider text, account_id uuid default null, capture_method text default 'automatic',
  customer text default null, description text default null, metadata jsonb default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${payments}%rowtype;
  v_account uuid;
begin
  if not ${can("open_payment.tenant", write)} then
    ${forbidden("not allowed to take payments")}
  end if;
  if open_payment.amount is null or open_payment.amount <= 0 then
    ${invalid("PAYMENT_AMOUNT_INVALID", "an amount is more than zero minor units")}
  end if;
  if open_payment.currency is null or open_payment.currency !~ '^[A-Z]{3}$' then
    ${invalid("PAYMENT_AMOUNT_INVALID", "currency must be a three-letter currency code")}
  end if;
  if coalesce(trim(open_payment.idempotency_key), '') = '' or length(open_payment.idempotency_key) > 255 then
    ${invalid("PAYMENT_INVALID", "a payment has an idempotency key of 1 to 255 characters")}
  end if;
  if coalesce(trim(open_payment.provider), '') = '' then
    ${invalid("PAYMENT_INVALID", "a payment names its provider")}
  end if;
  if coalesce(open_payment.capture_method, 'automatic') not in ('automatic', 'manual') then
    ${invalid("PAYMENT_INVALID", "capture_method is automatic or manual")}
  end if;
  if open_payment.metadata is not null and jsonb_typeof(open_payment.metadata) <> 'object' then
    ${invalid("PAYMENT_INVALID", "metadata is an object")}
  end if;
  select * into v_row from ${payments} x
    where x.${p("tenant")} = open_payment.tenant and x.${p("idempotencyKey")} = open_payment.idempotency_key;
  if found then
    if v_row.${p("subjectType")} is distinct from open_payment.subject_type or v_row.${p("subjectId")} is distinct from open_payment.subject_id
      or v_row.${p("amount")} is distinct from open_payment.amount or v_row.${p("currency")} is distinct from open_payment.currency
      or v_row.${p("provider")} is distinct from open_payment.provider then
      ${conflict("PAYMENT_IDEMPOTENCY_CONFLICT", "this idempotency key opened a payment for another record or amount")}
    end if;
    return ${paymentJson("v_row")};
  end if;
  if open_payment.subject_type is null or open_payment.subject_id is null
    or not ${subjectInTenant(ctx, "open_payment.subject_type", "open_payment.subject_id", "open_payment.tenant")} then
    ${invalid("PAYMENT_SUBJECT_INVALID", "the payable record is unknown or not in this organization")}
  end if;
  if open_payment.account_id is not null then
    select x.${a("id")} into v_account from ${accounts} x
      where x.${a("id")} = open_payment.account_id and x.${a("tenant")} = open_payment.tenant
        and x.${a("provider")} = open_payment.provider and x.${a("status")} <> 'disabled';
    if v_account is null then
      ${invalid("PAYMENT_ACCOUNT_INVALID", "the account is unknown, disabled or of another provider")}
    end if;
  else
    select x.${a("id")} into v_account from ${accounts} x
      where x.${a("tenant")} = open_payment.tenant and x.${a("provider")} = open_payment.provider
        and x.${a("isDefault")} and x.${a("status")} <> 'disabled';
  end if;
  insert into ${payments} (${p("tenant")}, ${p("subjectType")}, ${p("subjectId")}, ${p("account")}, ${p("provider")}, ${p("idempotencyKey")},
    ${p("amount")}, ${p("currency")}, ${p("captureMethod")}, ${p("customer")}, ${p("description")}, ${p("metadata")}, ${p("createdBy")})
  values (open_payment.tenant, open_payment.subject_type, open_payment.subject_id, v_account, open_payment.provider, open_payment.idempotency_key,
    open_payment.amount, open_payment.currency, coalesce(open_payment.capture_method, 'automatic'), nullif(trim(open_payment.customer), ''),
    nullif(trim(open_payment.description), ''), coalesce(open_payment.metadata, '{}'::jsonb), auth.uid())
  returning * into v_row;${writeExtraColumns(payments, extras, "open_payment.fields", `x.${p("id")} = v_row.${p("id")}`, "v_row")}
  ${flowLink(ctx, {
    tenant: `v_row.${p("tenant")}`,
    from: { type: `v_row.${p("subjectType")}`, id: `v_row.${p("subjectId")}` },
    to: {
      type: sqlString(documentType(ctx, "payments", "payment")),
      id: `v_row.${p("id")}::text`,
    },
  })}
  ${paymentRecord("payment.created", "v_row", true)}
  return ${paymentJson("v_row")};
end;
$$;
${userGrant(`${fn("open_payment")}(${idType}, text, text, bigint, text, text, text, uuid, text, text, text, jsonb${extra.type})`)}

-- Mirrors what the provider reports for payment_id: its reference (set once),
-- status, captured and refunded amounts and why it failed. A succeeded or
-- cancelled payment keeps its status against a late event, and amounts only
-- grow. A succeeded payment on an invoice or an order is recorded there, once,
-- when the service role applies it. Internal: sync_payment and
-- apply_payment_event call it.
create or replace function ${fn("payment_apply")}(payment_id uuid, reference text, status text, captured bigint,
  refunded bigint, failure_code text, failure_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${payments}%rowtype;
  v_old ${payments}%rowtype;
  v_status text := case payment_apply.status when 'canceled' then 'cancelled' else payment_apply.status end;
  v_captured bigint;
  v_refunded bigint;
  v_settle boolean;
  v_mandate ${ctx.table("mandates")}%rowtype;
begin
  ${loadRecordUnguarded(`select * into v_old from ${payments} x where x.${p("id")} = payment_apply.payment_id for update;`, notFound, "internal function")}
  if v_status is not null and v_status not in ${STATUSES} then
    ${invalid("PAYMENT_STATUS_INVALID", "unknown payment status")}
  end if;
  if payment_apply.reference is not null and v_old.${p("reference")} is not null and v_old.${p("reference")} <> payment_apply.reference then
    ${conflict("PAYMENT_REFERENCE_CONFLICT", "the payment already has another provider reference")}
  end if;
  if coalesce(payment_apply.captured, 0) < 0 or coalesce(payment_apply.refunded, 0) < 0 or payment_apply.captured > v_old.${p("amount")} then
    ${invalid("PAYMENT_AMOUNT_INVALID", "captured is zero up to the amount, and refunded zero or more")}
  end if;
  if v_old.${p("status")} in ('succeeded', 'cancelled') or v_status is null then
    v_status := v_old.${p("status")};
  end if;
  -- Amounts only grow. A succeeded payment without a captured amount
  -- captured all of it.
  v_captured := greatest(v_old.${p("captured")}, coalesce(payment_apply.captured,
    case when v_status = 'succeeded' then v_old.${p("amount")} else 0 end));
  v_refunded := least(v_captured, greatest(v_old.${p("refunded")}, coalesce(payment_apply.refunded, 0)));
  update ${payments} x set
    ${p("reference")} = coalesce(x.${p("reference")}, nullif(trim(payment_apply.reference), '')),
    ${p("status")} = v_status,
    ${p("captured")} = v_captured,
    ${p("refunded")} = v_refunded,
    ${p("failureCode")} = case when v_status = 'failed' then left(payment_apply.failure_code, 100) when v_status = 'succeeded' then null else x.${p("failureCode")} end,
    ${p("failureReason")} = case when v_status = 'failed' then left(payment_apply.failure_reason, 100) when v_status = 'succeeded' then null else x.${p("failureReason")} end,
    ${p("updatedAt")} = now()
  where x.${p("id")} = v_old.${p("id")}
  returning * into v_row;
  if v_row.${p("status")} is distinct from v_old.${p("status")} then
    case v_row.${p("status")}
      when 'authorized' then
        ${paymentRecord("payment.authorized", "v_row", false, "key")}
      when 'succeeded' then
        ${paymentRecord("payment.succeeded", "v_row", false, "key")}
      when 'failed' then
        ${paymentRecord("payment.failed", "v_row", false)}
      when 'cancelled' then
        ${paymentRecord("payment.cancelled", "v_row", false, "key")}
      else
        null;
    end case;
  end if;${activateMandate(ctx)}${settlePayment}
  return ${paymentJson("v_row")} || jsonb_build_object('changed', v_row.${p("status")} is distinct from v_old.${p("status")});
end;
$$;
revoke execute on function ${fn("payment_apply")}(uuid, text, text, bigint, bigint, text, text) from public, anon, authenticated;

-- What the provider answered for a payment the caller opened: its reference,
-- status and amounts. Takes payments.write.
create or replace function ${fn("sync_payment")}(payment_id uuid, reference text, status text, captured bigint default null,
  refunded bigint default null, failure_code text default null, failure_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${idType};
begin
  select x.${p("tenant")} into v_tenant from ${payments} x where x.${p("id")} = sync_payment.payment_id;
  if not found or not ${can("v_tenant", write)} then
    ${notFound}
  end if;
  return ${fn("payment_apply")}(sync_payment.payment_id, sync_payment.reference, sync_payment.status, sync_payment.captured,
    sync_payment.refunded, sync_payment.failure_code, sync_payment.failure_reason);
end;
$$;
${userGrant(`${fn("sync_payment")}(uuid, text, text, bigint, bigint, text, text)`)}

create or replace function ${fn("get_payment")}(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row ${payments}%rowtype;
begin
  select * into v_row from ${payments} x where x.${p("id")} = get_payment.payment_id;
  if not found or not ${can(`v_row.${p("tenant")}`, read)} then
    ${notFound}
  end if;
  return ${paymentJson("v_row")};
end;
$$;
${userGrant(`${fn("get_payment")}(uuid)`)}

-- Payments, latest first. filters is { status, provider, subjectType,
-- subjectId (each a value or a list), search (the provider reference or the
-- description), sort, direction, facet, count, limit, after, paged, total,
-- totalCap } (ADR 0749).
create or replace function ${fn("list_payments")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_payments.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(paymentList)}
begin
  if not ${can("list_payments.tenant", read)} then
    ${forbidden("not allowed to read payments")}
  end if;
  ${listBody(paymentList)}
end;
$$;
${userGrant(`${fn("list_payments")}(${idType}, jsonb)`)}

-- Opens a refund of a succeeded payment: amount null refunds what is left
-- after the refunds so far and those still pending. The same
-- idempotency_key returns the refund it opened first. The TypeScript client
-- then asks the provider and calls sync_payment_refund.
-- @bsb-human-only
create or replace function ${fn("open_payment_refund")}(payment_id uuid, amount bigint default null, reason text default null,
  idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${payments}%rowtype;
  v_refund ${refunds}%rowtype;
  v_left bigint;
  v_amount bigint;
begin
  select * into v_row from ${payments} x where x.${p("id")} = open_payment_refund.payment_id for update;
  if not found or not ${can(`v_row.${p("tenant")}`, write)} then
    ${notFound}
  end if;
  if open_payment_refund.idempotency_key is not null then
    select * into v_refund from ${refunds} x
      where x.${r("tenant")} = v_row.${p("tenant")} and x.${r("idempotencyKey")} = open_payment_refund.idempotency_key;
    if found then
      if v_refund.${r("payment")} <> v_row.${p("id")} or (open_payment_refund.amount is not null and open_payment_refund.amount <> v_refund.${r("amount")}) then
        ${conflict("PAYMENT_IDEMPOTENCY_CONFLICT", "this idempotency key opened a refund of another payment or amount")}
      end if;
      return ${refundJson("v_refund")} || jsonb_build_object('provider', v_row.${p("provider")}, 'paymentReference', v_row.${p("reference")});
    end if;
  end if;
  if v_row.${p("status")} <> 'succeeded' or v_row.${p("reference")} is null then
    ${conflict("PAYMENT_NOT_REFUNDABLE", "only a succeeded payment can be refunded")}
  end if;
  v_left := v_row.${p("captured")} - v_row.${p("refunded")} - coalesce((select sum(y.${r("amount")}) from ${refunds} y
    where y.${r("payment")} = v_row.${p("id")} and y.${r("status")} = 'pending'), 0);
  v_amount := coalesce(open_payment_refund.amount, v_left);
  if v_amount <= 0 or v_amount > v_left then
    ${invalid("PAYMENT_REFUND_INVALID", "a refund is more than zero and at most what is left to refund")}
  end if;
  insert into ${refunds} (${r("tenant")}, ${r("payment")}, ${r("idempotencyKey")}, ${r("amount")}, ${r("currency")}, ${r("reason")}, ${r("createdBy")})
  values (v_row.${p("tenant")}, v_row.${p("id")}, coalesce(open_payment_refund.idempotency_key, gen_random_uuid()::text), v_amount,
    v_row.${p("currency")}, left(nullif(trim(open_payment_refund.reason), ''), 1000), auth.uid())
  returning * into v_refund;
  ${refundRecord("payment_refund.created", "v_refund", false)}
  return ${refundJson("v_refund")} || jsonb_build_object('provider', v_row.${p("provider")}, 'paymentReference', v_row.${p("reference")});
end;
$$;
${userGrant(`${fn("open_payment_refund")}(uuid, bigint, text, text)`)}

-- Mirrors the provider's answer for a refund: its reference (set once) and
-- status. A finished refund keeps its status. A succeeded refund adds to the
-- payment's refunded amount and, when the payment was recorded on an invoice
-- or an order, is recorded there too. Internal.
create or replace function ${fn("payment_refund_apply")}(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_refund ${refunds}%rowtype;
  v_old ${refunds}%rowtype;
  v_row ${payments}%rowtype;
  v_status text := case payment_refund_apply.status when 'canceled' then 'cancelled' else payment_refund_apply.status end;
  v_settle boolean;
begin
  ${loadRecordUnguarded(`select * into v_old from ${refunds} x where x.${r("id")} = payment_refund_apply.refund_id for update;`, fail("PAYMENT_REFUND_NOT_FOUND", "no such refund", "P0002"), "internal function")}
  if v_status not in ('pending', 'succeeded', 'failed', 'cancelled') then
    ${invalid("PAYMENT_STATUS_INVALID", "unknown refund status")}
  end if;
  if payment_refund_apply.reference is not null and v_old.${r("reference")} is not null and v_old.${r("reference")} <> payment_refund_apply.reference then
    ${conflict("PAYMENT_REFERENCE_CONFLICT", "the refund already has another provider reference")}
  end if;
  if v_old.${r("status")} <> 'pending' then
    v_status := v_old.${r("status")};
  end if;
  update ${refunds} x set ${r("reference")} = coalesce(x.${r("reference")}, nullif(trim(payment_refund_apply.reference), '')),
    ${r("status")} = v_status, ${r("updatedAt")} = now()
  where x.${r("id")} = v_old.${r("id")}
  returning * into v_refund;
  select * into v_row from ${payments} x where x.${p("id")} = v_refund.${r("payment")} for update;
  if v_refund.${r("status")} = 'succeeded' then
    update ${payments} x set ${p("refunded")} = least(x.${p("captured")}, greatest(x.${p("refunded")}, (select coalesce(sum(y.${r("amount")}), 0)
      from ${refunds} y where y.${r("payment")} = x.${p("id")} and y.${r("status")} = 'succeeded'))), ${p("updatedAt")} = now()
    where x.${p("id")} = v_row.${p("id")}
    returning * into v_row;
  end if;
  if v_refund.${r("status")} is distinct from v_old.${r("status")} then
    if v_refund.${r("status")} = 'succeeded' then
      ${refundRecord("payment_refund.succeeded", "v_refund", true)}
    elsif v_refund.${r("status")} in ('failed', 'cancelled') then
      ${refundRecord("payment_refund.failed", "v_refund", true)}
    end if;
  end if;${settleRefund}
  return ${refundJson("v_refund")};
end;
$$;
revoke execute on function ${fn("payment_refund_apply")}(uuid, text, text) from public, anon, authenticated;

create or replace function ${fn("sync_payment_refund")}(refund_id uuid, reference text, status text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${idType};
begin
  select x.${r("tenant")} into v_tenant from ${refunds} x where x.${r("id")} = sync_payment_refund.refund_id;
  if not found or not ${can("v_tenant", write)} then
    ${fail("PAYMENT_REFUND_NOT_FOUND", "no such refund", "P0002")}
  end if;
  return ${fn("payment_refund_apply")}(sync_payment_refund.refund_id, sync_payment_refund.reference, sync_payment_refund.status);
end;
$$;
${userGrant(`${fn("sync_payment_refund")}(uuid, text, text)`)}

create or replace function ${fn("list_payment_refunds")}(payment_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row ${payments}%rowtype;
begin
  select * into v_row from ${payments} x where x.${p("id")} = list_payment_refunds.payment_id;
  if not found or not ${can(`v_row.${p("tenant")}`, read)} then
    ${notFound}
  end if;
  return coalesce((select jsonb_agg(${refundJson("x")} order by x.${r("createdAt")}, x.${r("id")})
    from ${refunds} x where x.${r("payment")} = v_row.${p("id")}), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_payment_refunds")}(uuid)`)}

${paymentListingsSql(payoutCtx)}

-- Saves a payment method the provider holds for a payer (a registered
-- subject). method: { reference, type, customer, brand, last4, expires
-- (YYYY-MM), mandateReference, mandateStatus, isDefault }. Only references and
-- display fields: never a card number. The same provider reference updates.
create or replace function ${fn("save_payment_method")}(tenant ${idType}, payer_type text, payer_id text, provider text, method jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_method jsonb := coalesce(save_payment_method.method, '{}'::jsonb);
  v_row ${methods}%rowtype;
  v_old ${methods}%rowtype;
  v_default boolean;
begin
  if not ${can("save_payment_method.tenant", write)} then
    ${forbidden("not allowed to take payments")}
  end if;
  if save_payment_method.payer_type is null or save_payment_method.payer_id is null
    or not ${subjectInTenant(ctx, "save_payment_method.payer_type", "save_payment_method.payer_id", "save_payment_method.tenant")} then
    ${invalid("PAYMENT_SUBJECT_INVALID", "the payer is unknown or not in this organization")}
  end if;
  if coalesce(trim(save_payment_method.provider), '') = '' or coalesce(trim(v_method ->> 'reference'), '') = ''
    or coalesce(v_method ->> 'type', '') !~ '^[a-z][a-z0-9_]{0,39}$' then
    ${invalid("PAYMENT_METHOD_INVALID", "a method has a provider, the provider's reference and a type")}
  end if;
  if coalesce(v_method ->> 'last4', '0000') !~ '^[0-9A-Za-z]{4}$' or coalesce(v_method ->> 'expires', '2000-01') !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    or coalesce(v_method ->> 'mandateStatus', 'active') not in ('pending', 'active', 'inactive') then
    ${invalid("PAYMENT_METHOD_INVALID", "last4 is four characters, expires is YYYY-MM and a mandate is pending, active or inactive")}
  end if;
  select * into v_old from ${methods} x
    where x.${m("provider")} = save_payment_method.provider and x.${m("reference")} = v_method ->> 'reference' for update;
  if found and (v_old.${m("tenant")} is distinct from save_payment_method.tenant or v_old.${m("payerType")} is distinct from save_payment_method.payer_type
    or v_old.${m("payerId")} is distinct from save_payment_method.payer_id) then
    ${conflict("PAYMENT_METHOD_TAKEN", "this payment method is saved for another payer")}
  end if;
  v_default := coalesce((v_method ->> 'isDefault')::boolean, v_old.${m("isDefault")}, false);
  if v_default then
    update ${methods} x set ${m("isDefault")} = false, ${m("updatedAt")} = now()
      where x.${m("tenant")} = save_payment_method.tenant and x.${m("payerType")} = save_payment_method.payer_type
        and x.${m("payerId")} = save_payment_method.payer_id and x.${m("isDefault")} and x.${m("reference")} <> v_method ->> 'reference';
  end if;
  insert into ${methods} as x (${m("tenant")}, ${m("payerType")}, ${m("payerId")}, ${m("provider")}, ${m("customer")}, ${m("reference")}, ${m("type")},
    ${m("brand")}, ${m("last4")}, ${m("expires")}, ${m("mandateReference")}, ${m("mandateStatus")}, ${m("isDefault")}, ${m("createdBy")})
  values (save_payment_method.tenant, save_payment_method.payer_type, save_payment_method.payer_id, save_payment_method.provider,
    nullif(trim(v_method ->> 'customer'), ''), v_method ->> 'reference', v_method ->> 'type', nullif(trim(v_method ->> 'brand'), ''),
    v_method ->> 'last4', v_method ->> 'expires', nullif(trim(v_method ->> 'mandateReference'), ''), v_method ->> 'mandateStatus', v_default, auth.uid())
  on conflict (${m("provider")}, ${m("reference")}) do update set
    ${m("customer")} = excluded.${m("customer")}, ${m("type")} = excluded.${m("type")}, ${m("brand")} = excluded.${m("brand")},
    ${m("last4")} = excluded.${m("last4")}, ${m("expires")} = excluded.${m("expires")},
    ${m("mandateReference")} = excluded.${m("mandateReference")}, ${m("mandateStatus")} = excluded.${m("mandateStatus")},
    ${m("isDefault")} = excluded.${m("isDefault")}, ${m("updatedAt")} = now()
  returning * into v_row;
  if v_old.${m("id")} is null then
    ${methodRecord("payment_method.created", "v_row")}
  end if;
  return ${methodJson("v_row")};
end;
$$;
${userGrant(`${fn("save_payment_method")}(${idType}, text, text, text, jsonb)`)}

${paymentMethodReadDeleteSql(payoutCtx)}

-- Applies one provider webhook event, once per provider and event id: a
-- redelivery returns outcome duplicate and changes nothing. event: { id,
-- type, paymentId (the provider's), reference (the payment's id, which the
-- provider carries back), amount (minor units), refundId, failureCode,
-- failureReason, dispute: { id, status, reason, amount, evidenceDueAt },
-- account: { id, status, capabilities } }. Types: payment.requires_action,
-- payment.processing, payment.authorized, payment.succeeded,
-- payment.failed, payment.canceled, refund.succeeded, refund.failed,
-- dispute.created, dispute.updated, dispute.closed and account.updated;
-- others are ignored. Service role only: the webhook inbox worker calls it.
create or replace function ${fn("apply_payment_event")}(provider text, event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := apply_payment_event.event ->> 'id';
  v_type text := apply_payment_event.event ->> 'type';
  v_row ${payments}%rowtype;
  v_refund ${refunds}%rowtype;
  v_dispute ${disputes}%rowtype;
  v_old_dispute ${disputes}%rowtype;
  v_account ${accounts}%rowtype;
  v_old_account ${accounts}%rowtype;
  v_method ${methods}%rowtype;
  v_payout ${payouts}%rowtype;
  v_account_ref text := nullif(trim(apply_payment_event.event ->> 'accountId'), '');
  v_amount bigint;
  v_outcome text := 'applied';
  v_result jsonb;
begin
  if not ${SERVICE_CALLER} then
    ${forbidden("only the service role applies provider events")}
  end if;
  if coalesce(trim(apply_payment_event.provider), '') = '' or coalesce(v_id, '') = '' or coalesce(v_type, '') = '' then
    ${invalid("PAYMENT_EVENT_INVALID", "an event has a provider, an id and a type")}
  end if;
  begin
    v_amount := (apply_payment_event.event ->> 'amount')::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      ${invalid("PAYMENT_EVENT_INVALID", "amount is whole minor units")}
  end;
  ${requireTouched(
    `insert into ${events} (${e("provider")}, ${e("eventId")}, ${e("type")}, ${e("outcome")})
  values (apply_payment_event.provider, v_id, v_type, 'applied')
  on conflict do nothing;`,
    `return jsonb_build_object('outcome', 'duplicate', 'eventId', v_id, 'type', v_type);`,
  )}

  if v_type = 'account.updated' then
    ${branchOnFound(
      `select * into v_old_account from ${accounts} x
      where x.${a("provider")} = apply_payment_event.provider and x.${a("reference")} = apply_payment_event.event -> 'account' ->> 'id' for update;`,
      `v_outcome := 'ignored';`,
      `    else
      update ${accounts} x set
        ${a("status")} = case when apply_payment_event.event -> 'account' ->> 'status' in ('pending', 'active', 'restricted', 'disabled')
          then apply_payment_event.event -> 'account' ->> 'status' else x.${a("status")} end,
        ${a("capabilities")} = case when jsonb_typeof(apply_payment_event.event -> 'account' -> 'capabilities') = 'object'
          then apply_payment_event.event -> 'account' -> 'capabilities' else x.${a("capabilities")} end,
        ${a("updatedAt")} = now()
      where x.${a("id")} = v_old_account.${a("id")}
      returning * into v_account;
      if v_account.${a("status")} is distinct from v_old_account.${a("status")} or v_account.${a("capabilities")} is distinct from v_old_account.${a("capabilities")} then
        ${accountRecord("payment_account.updated", "v_account")}
      end if;
      v_result := ${accountJson("v_account")};
    end if;`,
      4,
    )}
  elsif v_type = 'mandate.updated' and coalesce(apply_payment_event.event -> 'mandate' ->> 'status', '') in ('pending', 'active', 'inactive') then
    if v_account_ref is not null then
      select * into v_account from ${accounts} x
        where x.${a("provider")} = apply_payment_event.provider and x.${a("reference")} = v_account_ref;
    end if;
    update ${methods} x set
      ${m("mandateReference")} = coalesce(nullif(trim(apply_payment_event.event -> 'mandate' ->> 'reference'), ''), x.${m("mandateReference")}),
      ${m("mandateStatus")} = apply_payment_event.event -> 'mandate' ->> 'status',
      ${m("updatedAt")} = now()
    where x.${m("provider")} = apply_payment_event.provider
      and (v_account_ref is null or x.${m("tenant")} = v_account.${a("tenant")})
      and (
        (coalesce(apply_payment_event.event -> 'mandate' ->> 'reference', '') <> '' and x.${m("mandateReference")} = apply_payment_event.event -> 'mandate' ->> 'reference')
        or (coalesce(apply_payment_event.event -> 'mandate' ->> 'paymentMethodId', '') <> '' and x.${m("reference")} = apply_payment_event.event -> 'mandate' ->> 'paymentMethodId')
      )
    returning * into v_method;
    if found then
      v_result := ${methodJson("v_method")};
    else
      v_outcome := 'ignored';
    end if;
  ${payoutEventBranchSql(payoutCtx)}
  else
    select * into v_row from ${payments} x
      where x.${p("provider")} = apply_payment_event.provider and x.${p("reference")} = apply_payment_event.event ->> 'paymentId'
        and (v_account_ref is null or exists (select 1 from ${accounts} a where a.${a("id")} = x.${p("account")} and a.${a("reference")} = v_account_ref));
    if not found and coalesce(apply_payment_event.event ->> 'reference', '') ~ ${UUID} then
      select * into v_row from ${payments} x
        where x.${p("id")} = (apply_payment_event.event ->> 'reference')::uuid and x.${p("provider")} = apply_payment_event.provider
          and (x.${p("reference")} is null or x.${p("reference")} = apply_payment_event.event ->> 'paymentId')
          and (v_account_ref is null or exists (select 1 from ${accounts} a where a.${a("id")} = x.${p("account")} and a.${a("reference")} = v_account_ref));
    end if;
    if v_row.${p("id")} is null then
      v_outcome := 'ignored';
    elsif v_type in ('payment.requires_action', 'payment.processing', 'payment.authorized', 'payment.succeeded', 'payment.failed', 'payment.canceled') then
      v_result := ${fn("payment_apply")}(v_row.${p("id")}, apply_payment_event.event ->> 'paymentId', substr(v_type, 9),
        case when v_type = 'payment.succeeded' then v_amount end, null,
        apply_payment_event.event ->> 'failureCode', apply_payment_event.event ->> 'failureReason');
    elsif v_type in ('refund.pending', 'refund.succeeded', 'refund.failed', 'refund.canceled') and coalesce(apply_payment_event.event ->> 'refundId', '') <> '' then
      v_refund := null;
      select * into v_refund from ${refunds} x
        where x.${r("payment")} = v_row.${p("id")} and x.${r("reference")} = apply_payment_event.event ->> 'refundId' for update;
      if v_refund.${r("id")} is null then
        -- Reconcile webhook-before-response races: bind an open pending refund
        -- row that has not stored its provider reference yet.
        select * into v_refund from ${refunds} x
          where x.${r("payment")} = v_row.${p("id")} and x.${r("reference")} is null
            and x.${r("status")} = 'pending' and (v_amount is null or x.${r("amount")} = v_amount)
          order by x.${r("createdAt")}, x.${r("id")} limit 1 for update;
      end if;
      if v_refund.${r("id")} is null then
        -- A refund made at the provider, such as from its dashboard.
        if coalesce(v_amount, 0) <= 0 then
          v_outcome := 'ignored';
        else
          insert into ${refunds} (${r("tenant")}, ${r("payment")}, ${r("reference")}, ${r("idempotencyKey")}, ${r("amount")}, ${r("currency")})
          values (v_row.${p("tenant")}, v_row.${p("id")}, apply_payment_event.event ->> 'refundId',
            left(apply_payment_event.provider || ':' || (apply_payment_event.event ->> 'refundId'), 255), v_amount, v_row.${p("currency")})
          returning * into v_refund;
          ${refundRecord("payment_refund.created", "v_refund", false)}
        end if;
      end if;
      if v_outcome = 'applied' then
        v_result := ${fn("payment_refund_apply")}(v_refund.${r("id")}, apply_payment_event.event ->> 'refundId', substr(v_type, 8));
      end if;
    elsif v_type in ('dispute.created', 'dispute.updated', 'dispute.closed') and coalesce(apply_payment_event.event -> 'dispute' ->> 'id', '') <> '' then
      select * into v_old_dispute from ${disputes} x
        where x.${d("payment")} = v_row.${p("id")} and x.${d("reference")} = apply_payment_event.event -> 'dispute' ->> 'id' for update;
      insert into ${disputes} as x (${d("tenant")}, ${d("payment")}, ${d("reference")}, ${d("amount")}, ${d("currency")}, ${d("status")}, ${d("reason")}, ${d("evidenceDueAt")}, ${d("closedAt")})
      values (v_row.${p("tenant")}, v_row.${p("id")}, apply_payment_event.event -> 'dispute' ->> 'id',
        coalesce(v_amount, v_row.${p("captured")}), v_row.${p("currency")},
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('needs_response', 'under_review', 'won', 'lost')
          then apply_payment_event.event -> 'dispute' ->> 'status' else 'needs_response' end,
        left(apply_payment_event.event -> 'dispute' ->> 'reason', 100),
        (apply_payment_event.event -> 'dispute' ->> 'evidenceDueAt')::timestamptz,
        case when apply_payment_event.event -> 'dispute' ->> 'status' in ('won', 'lost') then now() end)
      on conflict (${d("payment")}, ${d("reference")}) do update set
        ${d("status")} = case when x.${d("status")} in ('won', 'lost') then x.${d("status")} else excluded.${d("status")} end,
        ${d("amount")} = excluded.${d("amount")},
        ${d("reason")} = coalesce(excluded.${d("reason")}, x.${d("reason")}),
        ${d("evidenceDueAt")} = coalesce(excluded.${d("evidenceDueAt")}, x.${d("evidenceDueAt")}),
        ${d("closedAt")} = coalesce(x.${d("closedAt")}, excluded.${d("closedAt")}),
        ${d("updatedAt")} = now()
      returning * into v_dispute;
      if v_old_dispute.${d("id")} is null then
        ${disputeRecord("payment_dispute.created", "v_dispute")}
      end if;
      if v_dispute.${d("status")} in ('won', 'lost') and v_old_dispute.${d("status")} is distinct from v_dispute.${d("status")} then
        ${disputeRecord("payment_dispute.closed", "v_dispute")}
      elsif v_old_dispute.${d("id")} is not null and v_old_dispute.${d("status")} is distinct from v_dispute.${d("status")} then
        ${disputeRecord("payment_dispute.updated", "v_dispute")}
      end if;
      v_result := ${disputeJson("v_dispute")};
    else
      v_outcome := 'ignored';
    end if;
  end if;
  update ${events} x set ${e("outcome")} = v_outcome, ${e("payment")} = v_row.${p("id")}
  where x.${e("provider")} = apply_payment_event.provider and x.${e("eventId")} = v_id;
  return jsonb_build_object('outcome', v_outcome, 'eventId', v_id, 'type', v_type, 'paymentId', v_row.${p("id")}, 'result', v_result);
end;
$$;
${serviceGrant(`${fn("apply_payment_event")}(text, jsonb)`)}
`;
}
