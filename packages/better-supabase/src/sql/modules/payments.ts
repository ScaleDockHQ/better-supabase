import type { PaymentsEvents } from "../../blocks/payments/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { statesCheck, statusEvent } from "../machines.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { extraFieldsArg, lockTable, schemaPreamble } from "../shared.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { paymentDocuments } from "./document-contributions.ts";
import { PAYMENT_RESERVED, paymentsFunctions } from "./payments-functions.ts";
import { PAYMENT_MACHINES } from "./payments-machines.ts";
import {
  MANDATE_PAYLOAD,
  mandateFunctions,
  mandateTable,
} from "./payments-mandates.ts";
import { moduleOperations } from "./permissions-model.ts";

const PAYMENT_PAYLOAD = [
  "organizationId",
  "id",
  "subjectType",
  "subjectId",
  "provider",
  "reference",
  "amount",
  "captured",
  "currency",
  "status",
] as const;

const REFUND_PAYLOAD = [
  "organizationId",
  "id",
  "paymentId",
  "amount",
  "currency",
  "status",
] as const;

const DISPUTE_PAYLOAD = [
  "organizationId",
  "id",
  "paymentId",
  "amount",
  "currency",
  "status",
  "reason",
] as const;

const ACCOUNT_PAYLOAD = [
  "organizationId",
  "id",
  "provider",
  "reference",
  "status",
] as const;

const METHOD_PAYLOAD = [
  "organizationId",
  "id",
  "payerType",
  "payerId",
  "provider",
  "type",
] as const;

const EVENTS: BlockSqlEvents<PaymentsEvents> = {
  "payment.created": { subject: "payments", payload: PAYMENT_PAYLOAD },
  "payment.authorized": {
    subject: "payments",
    payload: PAYMENT_PAYLOAD,
    retries: true,
  },
  "payment.succeeded": {
    subject: "payments",
    payload: PAYMENT_PAYLOAD,
    retries: true,
  },
  "payment.failed": { subject: "payments", payload: PAYMENT_PAYLOAD },
  "payment.cancelled": {
    subject: "payments",
    payload: PAYMENT_PAYLOAD,
    retries: true,
  },
  "payment_refund.created": {
    subject: "payment-refunds",
    payload: REFUND_PAYLOAD,
  },
  "payment_refund.succeeded": {
    subject: "payment-refunds",
    payload: REFUND_PAYLOAD,
    retries: true,
  },
  "payment_refund.failed": {
    subject: "payment-refunds",
    payload: REFUND_PAYLOAD,
    retries: true,
  },
  "payment_dispute.created": {
    subject: "payment-disputes",
    payload: DISPUTE_PAYLOAD,
  },
  "payment_dispute.updated": {
    subject: "payment-disputes",
    payload: DISPUTE_PAYLOAD,
  },
  "payment_dispute.closed": {
    subject: "payment-disputes",
    payload: DISPUTE_PAYLOAD,
    retries: true,
  },
  "payment_account.created": {
    subject: "payment-accounts",
    payload: ACCOUNT_PAYLOAD,
  },
  "payment_account.updated": {
    subject: "payment-accounts",
    payload: ACCOUNT_PAYLOAD,
  },
  "payment_method.created": {
    subject: "payment-methods",
    payload: METHOD_PAYLOAD,
  },
  "payment_method.deleted": {
    subject: "payment-methods",
    payload: METHOD_PAYLOAD,
  },
  "payment_mandate.created": {
    subject: "payment-mandates",
    payload: MANDATE_PAYLOAD,
  },
  "payment_mandate.activated": {
    subject: "payment-mandates",
    payload: MANDATE_PAYLOAD,
  },
  "payment_mandate.revoked": {
    subject: "payment-mandates",
    payload: MANDATE_PAYLOAD,
  },
  "payment_mandate.collected": {
    subject: "payment-mandates",
    payload: MANDATE_PAYLOAD,
  },
  "payment_mandate.reversed": {
    subject: "payment-mandates",
    payload: MANDATE_PAYLOAD,
  },
  "payment_payout.created": {
    subject: "payment-payouts",
    payload: [
      "organizationId",
      "id",
      "accountId",
      "provider",
      "reference",
      "amount",
      "currency",
      "status",
    ],
  },
  "payment_payout.updated": {
    subject: "payment-payouts",
    payload: [
      "organizationId",
      "id",
      "accountId",
      "provider",
      "reference",
      "amount",
      "currency",
      "status",
    ],
  },
  "payment_payout.paid": {
    subject: "payment-payouts",
    payload: [
      "organizationId",
      "id",
      "accountId",
      "provider",
      "reference",
      "amount",
      "currency",
      "status",
    ],
  },
  "payment_payout.failed": {
    subject: "payment-payouts",
    payload: [
      "organizationId",
      "id",
      "accountId",
      "provider",
      "reference",
      "amount",
      "currency",
      "status",
    ],
  },
  "payment_payout.cancelled": {
    subject: "payment-payouts",
    payload: [
      "organizationId",
      "id",
      "accountId",
      "provider",
      "reference",
      "amount",
      "currency",
      "status",
    ],
  },
  "payment_payout.status_changed": statusEvent("payment-payouts"),
  "payment.status_changed": statusEvent("payments"),
  "payment_refund.status_changed": statusEvent("payment-refunds"),
  "payment_dispute.status_changed": statusEvent("payment-disputes"),
  "payment_mandate.status_changed": statusEvent("payment-mandates"),
};

const NAMES: BlockSqlNames = {
  entities: {
    payment: { table: "payments", singular: "payment", primary: true },
    payment_refund: { table: "refunds", singular: "payment_refund" },
    payment_dispute: { table: "disputes", singular: "payment_dispute" },
    payment_account: { table: "accounts", singular: "payment_account" },
    payment_method: { table: "methods", singular: "payment_method" },
    payment_mandate: { table: "mandates", singular: "payment_mandate" },
    payment_payout: { table: "payouts", singular: "payment_payout" },
  },
  events: EVENTS,
  tables: {
    accounts: {
      name: "payment_accounts",
      app: {},
      lifecycle: {
        tenant: "tenant",
        export: true,
        credentials: ["credentialRef"],
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        provider: "provider",
        reference: "reference",
        status: "status",
        capabilities: "capabilities",
        isDefault: "is_default",
        credentialRef: "credential_ref",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    payments: {
      name: "payments",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        account: "account_id",
        provider: "provider",
        reference: "reference",
        idempotencyKey: "idempotency_key",
        amount: "amount",
        currency: "currency",
        captured: "captured",
        refunded: "refunded",
        status: "status",
        captureMethod: "capture_method",
        customer: "customer",
        failureCode: "failure_code",
        failureReason: "failure_reason",
        description: "description",
        metadata: "metadata",
        settledAt: "settled_at",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    refunds: {
      name: "payment_refunds",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        payment: "payment_id",
        reference: "reference",
        idempotencyKey: "idempotency_key",
        amount: "amount",
        currency: "currency",
        status: "status",
        reason: "reason",
        settledAt: "settled_at",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    disputes: {
      name: "payment_disputes",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        payment: "payment_id",
        reference: "reference",
        amount: "amount",
        currency: "currency",
        status: "status",
        reason: "reason",
        evidenceDueAt: "evidence_due_at",
        closedAt: "closed_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    payouts: {
      name: "payment_payouts",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        account: "account_id",
        provider: "provider",
        reference: "reference",
        amount: "amount",
        currency: "currency",
        status: "status",
        arrivalDate: "arrival_date",
        failureCode: "failure_code",
        failureReason: "failure_reason",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    methods: {
      name: "payment_methods",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        payerType: "payer_type",
        payerId: "payer_id",
        provider: "provider",
        customer: "customer",
        reference: "reference",
        type: "type",
        brand: "brand",
        last4: "last4",
        expires: "expires",
        mandateReference: "mandate_reference",
        mandateStatus: "mandate_status",
        isDefault: "is_default",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    mandates: {
      name: "payment_mandates",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        payerType: "payer_type",
        payerId: "payer_id",
        provider: "provider",
        reference: "reference",
        scheme: "scheme",
        signedOn: "signed_on",
        debtorName: "debtor_name",
        debtorIban: "debtor_iban",
        debtorBic: "debtor_bic",
        oneOff: "one_off",
        status: "status",
        collections: "collections",
        lastCollectedOn: "last_collected_on",
        final: "final",
        firstPayment: "capture_id",
        activatedAt: "activated_at",
        revokedOn: "revoked_on",
        revokedReason: "revoked_reason",
        retryAfterDays: "retry_after_days",
        retryMaxAttempts: "retry_max_attempts",
        retryAttempts: "retry_attempts",
        reversedOn: "reversed_on",
        nextRetryOn: "next_retry_on",
        requestDue: "request_due",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    providerEvents: {
      name: "payment_provider_events",
      app: {},
      columns: {
        provider: "provider",
        eventId: "event_id",
        type: "type",
        payment: "payment_id",
        outcome: "outcome",
        receivedAt: "received_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const accounts = ctx.table("accounts");
  const payments = ctx.table("payments");
  const refunds = ctx.table("refunds");
  const disputes = ctx.table("disputes");
  const methods = ctx.table("methods");
  const events = ctx.table("providerEvents");
  const a = (column: string): string => ctx.col("accounts", column);
  const p = (column: string): string => ctx.col("payments", column);
  const r = (column: string): string => ctx.col("refunds", column);
  const d = (column: string): string => ctx.col("disputes", column);
  const m = (column: string): string => ctx.col("methods", column);
  const e = (column: string): string => ctx.col("providerEvents", column);
  const ops = moduleOperations("payments");
  const read = ctx.permission("read", ops.read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  const currency = (column: string): string =>
    `${column} char(3) not null check (${column} ~ '^[A-Z]{3}$')`;

  return `
-- A tenant's account with a payment provider, such as a Stripe Connect
-- account. reference is the provider's account id, never a key: a tenant's
-- own API key lives in the credentials block and credential_ref names it.
create table if not exists ${accounts} (
  ${a("id")} uuid primary key default gen_random_uuid(),
  ${a("tenant")} ${ctx.idType} not null,
  ${a("provider")} text not null check (length(${a("provider")}) between 1 and 40),
  ${a("reference")} text not null check (length(${a("reference")}) between 1 and 255),
  ${a("status")} text not null default 'pending' check (${a("status")} in ('pending', 'active', 'restricted', 'disabled')),
  -- The provider's capabilities, such as { "card_payments": "active" }.
  ${a("capabilities")} jsonb not null default '{}'::jsonb,
  ${a("isDefault")} boolean not null default false,
  ${a("credentialRef")} text,
  ${a("createdAt")} timestamptz not null default now(),
  ${a("updatedAt")} timestamptz not null default now(),
  unique (${a("provider")}, ${a("reference")})
);
create index if not exists ${index("accounts", "tenant_idx")} on ${accounts} (${a("tenant")}, ${a("provider")});
create unique index if not exists ${index("accounts", "default_idx")} on ${accounts} (${a("tenant")}, ${a("provider")}) where ${a("isDefault")};
${lockTable(accounts, { read: true })}
${readPolicy("accounts", accounts, a("tenant"))}

-- A payment for a payable record (subject_type, subject_id): an invoice, an
-- order, a booking or any registered subject. A mirror of the provider's
-- payment: reference is its id, and status, captured and refunded follow its
-- webhooks. Money is minor units (ADR 0037). The client secret is never
-- stored.
create table if not exists ${payments} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("subjectType")} text not null,
  ${p("subjectId")} text not null,
  ${p("account")} uuid references ${accounts} (${a("id")}) on delete restrict,
  ${p("provider")} text not null check (length(${p("provider")}) between 1 and 40),
  ${p("reference")} text check (${p("reference")} is null or length(${p("reference")}) between 1 and 255),
  ${p("idempotencyKey")} text not null check (length(${p("idempotencyKey")}) between 1 and 255),
  ${p("amount")} bigint not null check (${p("amount")} > 0),
  ${currency(p("currency"))},
  ${p("captured")} bigint not null default 0 check (${p("captured")} >= 0),
  ${p("refunded")} bigint not null default 0 check (${p("refunded")} >= 0),
  ${p("status")} text not null default 'requires_action' check (${statesCheck(ctx, PAYMENT_MACHINES, "payments")}),
  ${p("captureMethod")} text not null default 'automatic' check (${p("captureMethod")} in ('automatic', 'manual')),
  ${p("customer")} text check (${p("customer")} is null or length(${p("customer")}) <= 255),
  ${p("failureCode")} text check (${p("failureCode")} is null or length(${p("failureCode")}) <= 100),
  ${p("failureReason")} text check (${p("failureReason")} is null or length(${p("failureReason")}) <= 100),
  ${p("description")} text check (${p("description")} is null or length(${p("description")}) <= 1000),
  ${p("metadata")} jsonb not null default '{}'::jsonb,
  -- When the payable's own block recorded the payment (an invoice payment,
  -- an order's paid total).
  ${p("settledAt")} timestamptz,
  ${p("createdBy")} uuid,
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now(),
  unique (${p("tenant")}, ${p("idempotencyKey")}),
  check (${p("refunded")} <= ${p("captured")})
);
create unique index if not exists ${index("payments", "reference_idx")} on ${payments} (${p("provider")}, ${p("reference")}) where ${p("reference")} is not null;
create index if not exists ${index("payments", "subject_idx")} on ${payments} (${p("tenant")}, ${p("subjectType")}, ${p("subjectId")});
create index if not exists ${index("payments", "tenant_idx")} on ${payments} (${p("tenant")}, ${p("status")}, ${p("createdAt")} desc);
create index if not exists ${index("payments", "account_idx")} on ${payments} (${p("account")}) where ${p("account")} is not null;
${lockTable(payments, { read: true })}
${readPolicy("payments", payments, p("tenant"))}

-- A refund of a payment. reference is the provider's refund id.
create table if not exists ${refunds} (
  ${r("id")} uuid primary key default gen_random_uuid(),
  ${r("tenant")} ${ctx.idType} not null,
  ${r("payment")} uuid not null references ${payments} (${p("id")}) on delete cascade,
  ${r("reference")} text check (${r("reference")} is null or length(${r("reference")}) between 1 and 255),
  ${r("idempotencyKey")} text not null check (length(${r("idempotencyKey")}) between 1 and 255),
  ${r("amount")} bigint not null check (${r("amount")} > 0),
  ${currency(r("currency"))},
  ${r("status")} text not null default 'pending' check (${statesCheck(ctx, PAYMENT_MACHINES, "refunds")}),
  ${r("reason")} text check (${r("reason")} is null or length(${r("reason")}) <= 1000),
  ${r("settledAt")} timestamptz,
  ${r("createdBy")} uuid,
  ${r("createdAt")} timestamptz not null default now(),
  ${r("updatedAt")} timestamptz not null default now(),
  unique (${r("tenant")}, ${r("idempotencyKey")})
);
create unique index if not exists ${index("refunds", "reference_idx")} on ${refunds} (${r("payment")}, ${r("reference")}) where ${r("reference")} is not null;
create index if not exists ${index("refunds", "parent_idx")} on ${refunds} (${r("payment")});
${lockTable(refunds, { read: true })}
${readPolicy("refunds", refunds, r("tenant"))}

-- A dispute (chargeback) the payer opened with their bank. reference is the
-- provider's dispute id.
create table if not exists ${disputes} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${ctx.idType} not null,
  ${d("payment")} uuid not null references ${payments} (${p("id")}) on delete cascade,
  ${d("reference")} text not null check (length(${d("reference")}) between 1 and 255),
  ${d("amount")} bigint not null check (${d("amount")} >= 0),
  ${currency(d("currency"))},
  ${d("status")} text not null default 'needs_response' check (${statesCheck(ctx, PAYMENT_MACHINES, "disputes")}),
  ${d("reason")} text check (${d("reason")} is null or length(${d("reason")}) <= 100),
  ${d("evidenceDueAt")} timestamptz,
  ${d("closedAt")} timestamptz,
  ${d("createdAt")} timestamptz not null default now(),
  ${d("updatedAt")} timestamptz not null default now(),
  unique (${d("payment")}, ${d("reference")})
);
create index if not exists ${index("disputes", "tenant_idx")} on ${disputes} (${d("tenant")}, ${d("status")});
${lockTable(disputes, { read: true })}
${readPolicy("disputes", disputes, d("tenant"))}

-- A payment method saved with the provider for a payer (a registered
-- subject): only the provider's reference and what a list shows (brand, last
-- four digits, expiry) and, for a debit, its mandate. Never card data.
create table if not exists ${methods} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${ctx.idType} not null,
  ${m("payerType")} text not null,
  ${m("payerId")} text not null,
  ${m("provider")} text not null check (length(${m("provider")}) between 1 and 40),
  ${m("customer")} text check (${m("customer")} is null or length(${m("customer")}) <= 255),
  ${m("reference")} text not null check (length(${m("reference")}) between 1 and 255),
  ${m("type")} text not null check (${m("type")} ~ '^[a-z][a-z0-9_]{0,39}$'),
  ${m("brand")} text check (${m("brand")} is null or length(${m("brand")}) <= 40),
  ${m("last4")} text check (${m("last4")} is null or ${m("last4")} ~ '^[0-9A-Za-z]{4}$'),
  ${m("expires")} text check (${m("expires")} is null or ${m("expires")} ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  ${m("mandateReference")} text check (${m("mandateReference")} is null or length(${m("mandateReference")}) <= 255),
  ${m("mandateStatus")} text check (${m("mandateStatus")} is null or ${m("mandateStatus")} in ('pending', 'active', 'inactive')),
  ${m("isDefault")} boolean not null default false,
  ${m("createdBy")} uuid,
  ${m("createdAt")} timestamptz not null default now(),
  ${m("updatedAt")} timestamptz not null default now(),
  unique (${m("provider")}, ${m("reference")})
);
create index if not exists ${index("methods", "payer_idx")} on ${methods} (${m("tenant")}, ${m("payerType")}, ${m("payerId")});
create unique index if not exists ${index("methods", "default_idx")} on ${methods} (${m("tenant")}, ${m("payerType")}, ${m("payerId")}) where ${m("isDefault")};
${lockTable(methods, { read: true })}
${readPolicy("methods", methods, m("tenant"))}

-- Provider webhook events applied once: a redelivered event id changes
-- nothing. Only the service role reads it.
create table if not exists ${events} (
  ${e("provider")} text not null,
  ${e("eventId")} text not null check (length(${e("eventId")}) between 1 and 255),
  ${e("type")} text not null,
  ${e("payment")} uuid references ${payments} (${p("id")}) on delete cascade,
  ${e("outcome")} text not null check (${e("outcome")} in ('applied', 'ignored')),
  ${e("receivedAt")} timestamptz not null default now(),
  primary key (${e("provider")}, ${e("eventId")})
);
create index if not exists ${index("providerEvents", "target_idx")} on ${events} (${e("payment")}) where ${e("payment")} is not null;
${lockTable(events)}

-- Provider payouts to a tenant's bank account (stored from payout.* webhooks;
-- bank-feed matching is handled separately by the outbound/banking layer).
create table if not exists ${ctx.table("payouts")} (
  ${ctx.col("payouts", "id")} uuid primary key default gen_random_uuid(),
  ${ctx.col("payouts", "tenant")} ${ctx.idType} not null,
  ${ctx.col("payouts", "account")} uuid references ${accounts} (${a("id")}) on delete set null,
  ${ctx.col("payouts", "provider")} text not null check (length(${ctx.col("payouts", "provider")}) between 1 and 40),
  ${ctx.col("payouts", "reference")} text not null check (length(${ctx.col("payouts", "reference")}) between 1 and 255),
  ${ctx.col("payouts", "amount")} bigint not null,
  ${currency(ctx.col("payouts", "currency"))},
  ${ctx.col("payouts", "status")} text not null default 'pending' check (${statesCheck(ctx, PAYMENT_MACHINES, "payouts")}),
  ${ctx.col("payouts", "arrivalDate")} date,
  ${ctx.col("payouts", "failureCode")} text check (${ctx.col("payouts", "failureCode")} is null or length(${ctx.col("payouts", "failureCode")}) <= 100),
  ${ctx.col("payouts", "failureReason")} text check (${ctx.col("payouts", "failureReason")} is null or length(${ctx.col("payouts", "failureReason")}) <= 1000),
  ${ctx.col("payouts", "createdAt")} timestamptz not null default now(),
  ${ctx.col("payouts", "updatedAt")} timestamptz not null default now(),
  unique (${ctx.col("payouts", "provider")}, ${ctx.col("payouts", "reference")})
);
create index if not exists ${index("payouts", "tenant_idx")} on ${ctx.table("payouts")} (${ctx.col("payouts", "tenant")}, ${ctx.col("payouts", "status")}, ${ctx.col("payouts", "createdAt")} desc);
create index if not exists ${index("payouts", "account_idx")} on ${ctx.table("payouts")} (${ctx.col("payouts", "account")});
${lockTable(ctx.table("payouts"), { read: true })}
${readPolicy("payouts", ctx.table("payouts"), ctx.col("payouts", "tenant"))}
${mandateTable(ctx)}`;
}

/** Moves a merged record's payments and a merged payer's saved methods. */
function subjectMerges(ctx: BlockSqlContext): string {
  const subjects = registeredSubjects(ctx.subjects, ctx.naming).map(
    (subject) =>
      [
        subject.type,
        { table: `${subject.schema}.${subject.table}`, extra: {} },
      ] as const,
  );

  return subjectMergeHandler(
    ctx,
    subjects,
    [
      moveSubjectRows(
        {
          table: ctx.table("payments"),
          type: ctx.col("payments", "subjectType"),
          id: ctx.col("payments", "subjectId"),
        },
        "v_type",
      ),
      moveSubjectRows(
        {
          table: ctx.table("methods"),
          type: ctx.col("methods", "payerType"),
          id: ctx.col("methods", "payerId"),
        },
        "v_type",
      ),
      moveSubjectRows(
        {
          table: ctx.table("mandates"),
          type: ctx.col("mandates", "payerType"),
          id: ctx.col("mandates", "payerId"),
        },
        "v_type",
      ),
    ].join("\n    "),
  );
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Payments: provider payments over any payable record. A tenant's provider
-- accounts (Stripe Connect), payments bound to a record with an idempotency
-- key and a mirror of the provider's status, refunds, disputes, saved methods
-- and mandates as provider references, and provider webhooks applied once.
-- A payment that succeeds on an invoice or an order is recorded there.
${tables(ctx)}${paymentsFunctions(ctx)}${mandateFunctions(ctx)}${subjectMerges(ctx)}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("payments", PAYMENT_RESERVED),
  ).contract;

  return [
    {
      name: "save_payment_account",
      args: ["{id}", "text", "text", "text", "jsonb", "boolean", "text"],
      returns: "jsonb",
    },
    { name: "list_payment_accounts", args: ["{id}"], returns: "jsonb" },
    {
      name: "open_payment",
      args: [
        "{id}",
        "text",
        "text",
        "bigint",
        "text",
        "text",
        "text",
        "uuid",
        "text",
        "text",
        "text",
        "jsonb",
        ...extra,
      ],
      returns: "jsonb",
    },
    {
      name: "sync_payment",
      args: ["uuid", "text", "text", "bigint", "bigint", "text", "text"],
      returns: "jsonb",
    },
    { name: "get_payment", args: ["uuid"], returns: "jsonb" },
    { name: "list_payments", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "open_payment_refund",
      args: ["uuid", "bigint", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "sync_payment_refund",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
    { name: "list_payment_refunds", args: ["uuid"], returns: "jsonb" },
    { name: "list_payment_disputes", args: ["{id}", "text"], returns: "jsonb" },
    { name: "list_payment_payouts", args: ["{id}", "text"], returns: "jsonb" },
    {
      name: "save_payment_method",
      args: ["{id}", "text", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "list_payment_methods",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    { name: "delete_payment_method", args: ["uuid"], returns: "jsonb" },
    {
      name: "create_payment_mandate",
      args: ["{id}", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    { name: "link_payment_mandate", args: ["uuid", "uuid"], returns: "jsonb" },
    { name: "get_payment_mandate", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_payment_mandates",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "revoke_payment_mandate",
      args: ["uuid", "date", "text"],
      returns: "jsonb",
    },
    {
      name: "record_payment_mandate_collection",
      args: ["uuid", "date", "boolean"],
      returns: "jsonb",
    },
    {
      name: "reverse_payment_mandate_collection",
      args: ["uuid", "date", "boolean"],
      returns: "jsonb",
    },
    { name: "apply_payment_event", args: ["text", "jsonb"], returns: "jsonb" },
  ];
}

export const PAYMENTS: BlockSqlDefinition = {
  contributes: { "document-links": paymentDocuments },
  name: "payments",
  scopes: ["tenant"],
  title: "Payments",
  description:
    "Provider payments over any payable record (an invoice, an order, a booking): each tenant's provider accounts such as Stripe Connect, payments with an idempotency key in bigint minor units mirroring the provider's status, refunds, disputes, saved methods and provider mandates as references only, SEPA mandates kept per payer with their sequence, revocation and a retry policy after a reversal, and provider webhooks applied once per event id. A payment that succeeds on an invoice or an order is recorded by that block.",
  requires: ["memberships", "permissions", "subjects"],
  integrates: ["document-links", "outbox", "audit", "invoices", "orders"],
  // document-links puts its cancel triggers on the payments table.
  before: "document-links",
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  internal: ["payment_apply", "payment_refund_apply"],
  machines: PAYMENT_MACHINES,
  build,
};
