import type { InvoicesEvents } from "../../blocks/invoices/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlTableSpec,
} from "../context.ts";
import type { CollectionHelpers } from "./invoices-collections.ts";
import type { InvoiceNames } from "./invoices-names.ts";
import type { BlockSqlOperations } from "./permissions-model.ts";

import {
  E_INVOICE_DELIVERY_STATES,
  E_INVOICE_DELIVERY_TRANSITIONS,
  E_INVOICE_REGISTRATION_STATES,
  E_INVOICE_RESPONSE_RANKS,
} from "../../blocks/invoices/e-delivery-states.ts";
import { hasLegalEntityColumn } from "../numbering-sql.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  actorApprovalForbidden,
  conflict,
  fail,
  raise,
  userGrant,
} from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

const INVOICE = [
  "organizationId",
  "invoiceId",
  "subjectType",
  "subjectId",
  "identifier",
] as const;

const DELIVERY = [
  ...INVOICE,
  "channel",
  "messageId",
  "status",
  "reason",
] as const;

/** The events a sent or received e-invoice records on its invoice. */
export const E_DELIVERY_EVENTS: BlockSqlEvents<InvoicesEvents> = {
  "invoice.e_invoice_sent": { subject: "invoices", payload: [...DELIVERY] },
  "invoice.e_invoice_delivered": {
    subject: "invoices",
    payload: [...DELIVERY],
  },
  "invoice.e_invoice_rejected": { subject: "invoices", payload: [...DELIVERY] },
  "invoice.e_invoice_received": { subject: "invoices", payload: [...DELIVERY] },
  "invoice.e_invoice_approved": { subject: "invoices", payload: [...DELIVERY] },
  "invoice.e_invoice_responded": {
    subject: "invoices",
    payload: [...DELIVERY, "responseCode", "direction"],
  },
};

/** How long an answer that is being sent keeps other answers out. */
const RESPONSE_LEASE = "interval '5 minutes'";

const sqlList = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/** The transition check, as a SQL condition over `v_from` and `v_to`. */
function transitionsSql(): string {
  return Object.entries(E_INVOICE_DELIVERY_TRANSITIONS)
    .filter(([, to]) => to.length > 0)
    .map(([from, to]) => `(v_from = '${from}' and v_to in (${sqlList(to)}))`)
    .join("\n    or ");
}

/**
 * How far a response code is, as a SQL expression over a code. In parentheses,
 * because a PL/pgSQL `if` ends at the first bare `then`.
 */
const rankSql = (code: string): string =>
  `(case ${code} ${Object.entries(E_INVOICE_RESPONSE_RANKS)
    .map(([key, rank]) => `when '${key}' then ${rank}`)
    .join(" ")} else 0 end)`;

/** What e-invoice delivery adds to the invoice names. */
export interface EDeliveryNames {
  /** `invoices.send`: sends invoices over a network and records deliveries. */
  readonly send: string;
}

export function eDeliveryNames(
  ctx: BlockSqlContext,
  keys: BlockSqlOperations<"invoices">,
): EDeliveryNames {
  return { send: ctx.permission("send", keys.send) };
}

/**
 * The `e_invoice_endpoints` table: the Peppol participant id (an EAS scheme and
 * an id) of an organization, a legal entity or a company.
 */
export const E_ENDPOINTS_TABLE: BlockSqlTableSpec = {
  name: "e_invoice_endpoints",
  app: {},
  optionalTable: true,
  lifecycle: { tenant: "tenant", export: true },
  columns: {
    id: "id",
    tenant: "tenant_id",
    partyKind: "party_kind",
    partyId: "party_id",
    scheme: "scheme",
    endpoint: "endpoint_id",
    registration: "registration",
    registrationChannel: "registration_channel",
    registrationReason: "registration_reason",
    createdAt: "created_at",
    updatedAt: "updated_at",
  },
};

/**
 * The `e_invoice_deliveries` table: one row per e-invoice a channel took from
 * the app or delivered to it, unique per channel and message id. A `ready` row
 * has no message id yet. `retention_required` turns on once a document crossed
 * the network (it has a message id) and never turns off: it is the hook the
 * data-lifecycle fiscal retention hold keys on, so a purge keeps these rows.
 */
export const E_DELIVERIES_TABLE: BlockSqlTableSpec = {
  name: "e_invoice_deliveries",
  app: {},
  optionalTable: true,
  lifecycle: {
    tenant: "tenant",
    export: true,
    fiscal: { parent: { table: "invoices", column: "invoice" } },
  },
  columns: {
    id: "id",
    tenant: "tenant_id",
    invoice: "invoice_id",
    direction: "direction",
    format: "format",
    channel: "channel",
    messageId: "message_id",
    state: "state",
    reason: "reason",
    responseCode: "response_code",
    pendingResponseCode: "pending_response_code",
    pendingResponseId: "pending_response_id",
    pendingResponseAt: "pending_response_at",
    documentHash: "document_hash",
    retentionRequired: "retention_required",
    createdAt: "created_at",
    updatedAt: "updated_at",
  },
};

/** Whether e-invoice delivery is on: both tables are there. */
function hasEDelivery(ctx: BlockSqlContext): boolean {
  return ctx.hasTable("eEndpoints") && ctx.hasTable("eDeliveries");
}

/** The endpoint and delivery tables with their indexes and read policies. */
export function eDeliveryTablesSql(
  ctx: BlockSqlContext,
  invoices: string,
  invoiceId: string,
  read: string,
): string {
  if (!hasEDelivery(ctx)) {
    return "";
  }

  const endpoints = ctx.table("eEndpoints");
  const deliveries = ctx.table("eDeliveries");
  const p = (column: string): string => ctx.col("eEndpoints", column);
  const d = (column: string): string => ctx.col("eDeliveries", column);

  const readPolicy = (name: string, tenant: string, target: string): string =>
    renderPolicy(
      makePolicy({
        table: target,
        name: ctx.naming.rename(name),
        command: "select",
        roles: ["authenticated"],
        using: ctx.scope.check(tenant, read),
      }),
      { target },
    );

  return `
create table if not exists ${endpoints} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("partyKind")} text not null check (${p("partyKind")} in ('organization', 'legal_entity', 'company')),
  ${p("partyId")} text not null check (length(${p("partyId")}) between 1 and 150),
  -- The Electronic Address Scheme code from the Peppol EAS list, such as 0106.
  ${p("scheme")} text not null check (${p("scheme")} ~ '^[0-9]{4}$'),
  ${p("endpoint")} text not null check (length(${p("endpoint")}) between 1 and 200),
  -- Where the party stands at its access point's SMP; null until it registers.
  ${p("registration")} text check (${p("registration")} is null or ${p("registration")} in (${sqlList(E_INVOICE_REGISTRATION_STATES)})),
  ${p("registrationChannel")} text check (${p("registrationChannel")} is null or length(${p("registrationChannel")}) between 1 and 100),
  ${p("registrationReason")} text check (${p("registrationReason")} is null or length(${p("registrationReason")}) <= 2000),
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now()
);
create unique index if not exists ${ctx.naming.rename("e_invoice_endpoints_party_key")} on ${endpoints} (${p("tenant")}, ${p("partyKind")}, ${p("partyId")});
create index if not exists ${ctx.naming.rename("e_invoice_endpoints_lookup_idx")} on ${endpoints} (${p("tenant")}, ${p("scheme")}, ${p("endpoint")});
${lockModuleTable(ctx, "eEndpoints", { read: true })}
${readPolicy("e_invoice_endpoints_read", p("tenant"), endpoints)}

create table if not exists ${deliveries} (
  ${d("id")} uuid primary key default gen_random_uuid(),
  ${d("tenant")} ${ctx.idType} not null,
  ${d("invoice")} uuid references ${invoices} (${invoiceId}) on delete set null,
  ${d("direction")} text not null check (${d("direction")} in ('outbound', 'inbound')),
  ${d("format")} text check (${d("format")} is null or length(${d("format")}) between 1 and 100),
  ${d("channel")} text not null check (length(${d("channel")}) between 1 and 100),
  ${d("messageId")} text check (${d("messageId")} is null or length(${d("messageId")}) between 1 and 300),
  ${d("state")} text not null check (${d("state")} in (${sqlList(E_INVOICE_DELIVERY_STATES)})),
  ${d("reason")} text check (${d("reason")} is null or length(${d("reason")}) <= 2000),
  -- The last invoice response (UNCL4343): the buyer's, or ours on an inbound one.
  ${d("responseCode")} text check (${d("responseCode")} is null or ${d("responseCode")} in (${sqlList(Object.keys(E_INVOICE_RESPONSE_RANKS))})),
  -- The answer of ours that is being sent, or whose sending failed (a null
  -- time). A retry sends it with the same id.
  ${d("pendingResponseCode")} text,
  ${d("pendingResponseId")} uuid,
  ${d("pendingResponseAt")} timestamptz,
  ${d("documentHash")} text check (${d("documentHash")} is null or ${d("documentHash")} ~ '^[0-9a-f]{64}$'),
  -- Kept for the fiscal retention period: set once the document has a message id.
  ${d("retentionRequired")} boolean not null default false,
  ${d("createdAt")} timestamptz not null default now(),
  ${d("updatedAt")} timestamptz not null default now(),
  -- Only a document not yet handed to a channel has no message id.
  constraint ${ctx.naming.rename("e_invoice_deliveries_message_check")} check (${d("messageId")} is not null or ${d("state")} = 'ready')
);
alter table ${deliveries} add column if not exists ${d("responseCode")} text check (${d("responseCode")} is null or ${d("responseCode")} in (${sqlList(Object.keys(E_INVOICE_RESPONSE_RANKS))}));
alter table ${deliveries} add column if not exists ${d("pendingResponseCode")} text;
alter table ${deliveries} add column if not exists ${d("pendingResponseId")} uuid;
alter table ${deliveries} add column if not exists ${d("pendingResponseAt")} timestamptz;
create unique index if not exists ${ctx.naming.rename("e_invoice_deliveries_message_key")} on ${deliveries} (${d("tenant")}, ${d("channel")}, ${d("messageId")});
create index if not exists ${ctx.naming.rename("e_invoice_deliveries_invoice_idx")} on ${deliveries} (${d("invoice")}, ${d("tenant")});
create index if not exists ${ctx.naming.rename("e_invoice_deliveries_state_idx")} on ${deliveries} (${d("tenant")}, ${d("direction")}, ${d("state")});
create index if not exists ${ctx.naming.rename("e_invoice_deliveries_channel_message_idx")} on ${deliveries} (${d("channel")}, ${d("messageId")});
${lockModuleTable(ctx, "eDeliveries", { read: true })}
${readPolicy("e_invoice_deliveries_read", d("tenant"), deliveries)}
`;
}

/**
 * Peppol participant ids and the delivery log: `set_invoice_e_endpoint`,
 * `e_invoice_endpoints`, `find_e_endpoint_party`, `record_e_invoice_delivery`,
 * `set_e_invoice_delivery_state` and `list_e_invoice_deliveries`.
 */
export function eDeliverySql(
  ctx: BlockSqlContext,
  n: InvoiceNames,
  h: CollectionHelpers,
): string {
  if (!hasEDelivery(ctx)) {
    return "";
  }

  const { fn, t } = n;
  const { i } = h;
  const endpoints = ctx.table("eEndpoints");
  const deliveries = ctx.table("eDeliveries");
  const p = (column: string): string => ctx.col("eEndpoints", column);
  const d = (column: string): string => ctx.col("eDeliveries", column);

  const allowed = (tenant: string, permission: string): string =>
    `(${n.service} or ${ctx.scope.can(tenant, permission)})`;

  const entity = hasLegalEntityColumn(ctx, "invoices")
    ? `v_row.legal_entity_id::text`
    : "null::text";

  const buyer = ctx.has("invoices", "companyId")
    ? `v_row.${i("companyId")}::text`
    : "null::text";

  const endpointJson = (alias: string): string =>
    `jsonb_build_object('scheme', ${alias}.${p("scheme")}, 'id', ${alias}.${p("endpoint")})`;

  const deliveryJson = (alias: string): string =>
    `jsonb_build_object('id', ${alias}.${d("id")}, 'organizationId', ${alias}.${d("tenant")}, 'invoiceId', ${alias}.${d("invoice")}, 'direction', ${alias}.${d("direction")}, 'format', ${alias}.${d("format")}, 'channel', ${alias}.${d("channel")}, 'messageId', ${alias}.${d("messageId")}, 'state', ${alias}.${d("state")}, 'reason', ${alias}.${d("reason")}, 'responseCode', ${alias}.${d("responseCode")}, 'documentHash', ${alias}.${d("documentHash")}, 'retentionRequired', ${alias}.${d("retentionRequired")}, 'createdAt', ${alias}.${d("createdAt")}, 'updatedAt', ${alias}.${d("updatedAt")})`;

  const registrationJson = (alias: string): string =>
    `jsonb_build_object('partyKind', ${alias}.${p("partyKind")}, 'partyId', ${alias}.${p("partyId")}, 'scheme', ${alias}.${p("scheme")}, 'id', ${alias}.${p("endpoint")}, 'registration', coalesce(${alias}.${p("registration")}, 'not_registered'), 'channel', ${alias}.${p("registrationChannel")}, 'reason', ${alias}.${p("registrationReason")}, 'updatedAt', ${alias}.${p("updatedAt")})`;

  const eventExtra = (alias: string): string =>
    `, 'channel', ${alias}.${d("channel")}, 'messageId', ${alias}.${d("messageId")}, 'status', ${alias}.${d("state")}, 'reason', ${alias}.${d("reason")}`;

  const codes = sqlList(Object.keys(E_INVOICE_RESPONSE_RANKS));
  const decisions = sqlList(["CA", "RE", "AP", "PD"]);

  /** Loads and locks `v_delivery` for a response code, or refuses. */
  const loadForResponse = (name: string): string =>
    `if v_code is null or v_code not in (${codes}) then
    ${fail("E_INVOICE_RESPONSE_INVALID", "a response code is AB, IP, UQ, CA, RE, AP or PD", "22023")}
  end if;
  select * into v_delivery from ${deliveries} x
  where x.${d("id")} = ${name}.delivery and ${allowed(`x.${d("tenant")}`, n.send)} for update;
  if v_delivery.${d("id")} is null then
    ${fail("E_INVOICE_DELIVERY_NOT_FOUND", "no such delivery you can update", "P0002")}
  end if;
  v_from := v_delivery.${d("state")};
  if v_from in ('ready', 'unmatched') then
    ${fail("E_INVOICE_DELIVERY_STATE", "only a document that was sent or received has a response", "55000")}
  end if;
  if v_delivery.${d("direction")} = 'inbound' and v_code in (${decisions}) then
    -- To accept or reject a supplier's invoice is a decision.
    ${actorApprovalForbidden()}
  end if;
  v_to := case
    when v_code = 'RE' then 'rejected'
    when v_code in ('CA', 'AP', 'PD') then 'approved'
    when v_from in ('queued', 'pending') then 'delivered'
    else v_from end;
  v_changes := not coalesce(v_code = v_delivery.${d("responseCode")}, false)
    and ${rankSql("v_code")} >= ${rankSql(`v_delivery.${d("responseCode")}`)}
    and not (v_from in ('approved', 'rejected') and (v_code in ('AB', 'IP', 'UQ') or v_to <> v_from));`;

  /** Refuses while another answer is on its way to the seller. */
  const refuseWhileSending = (other = ""): string =>
    `if v_delivery.${d("pendingResponseAt")} > now() - ${RESPONSE_LEASE}${other} then
    ${raise("the answer % is being sent to the seller", "PT409", "E_INVOICE_RESPONSE_PENDING", `v_delivery.${d("pendingResponseCode")}`)}
  end if;`;

  const noPending = `${d("pendingResponseCode")} = null, ${d("pendingResponseId")} = null, ${d("pendingResponseAt")} = null`;

  return `
-- Sets the Peppol participant id of an organization ('organization' with the
-- organization id), a legal entity or a company. A null scheme and endpoint
-- remove it. Needs invoices.manage.
create or replace function ${fn("set_invoice_e_endpoint")}(tenant ${ctx.idType}, party_kind text, party_id text, scheme text default null, endpoint_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${endpoints};
begin
  if not ${allowed("set_invoice_e_endpoint.tenant", n.manage)} then
    ${fail("INVOICE_FORBIDDEN", "not allowed to manage invoices in this organization", "42501")}
  end if;
  if set_invoice_e_endpoint.party_kind not in ('organization', 'legal_entity', 'company')
    or nullif(trim(set_invoice_e_endpoint.party_id), '') is null
    or length(set_invoice_e_endpoint.party_id) > 150 then
    ${fail("E_INVOICE_ENDPOINT_INVALID", "party_kind is organization, legal_entity or company, and party_id is a non-empty text of at most 150 characters", "22023")}
  end if;
  if set_invoice_e_endpoint.scheme is null and set_invoice_e_endpoint.endpoint_id is null then
    delete from ${endpoints} x
    where x.${p("tenant")} = set_invoice_e_endpoint.tenant
      and x.${p("partyKind")} = set_invoice_e_endpoint.party_kind
      and x.${p("partyId")} = set_invoice_e_endpoint.party_id;
    return null;
  end if;
  if set_invoice_e_endpoint.scheme !~ '^[0-9]{4}$'
    or nullif(trim(set_invoice_e_endpoint.endpoint_id), '') is null
    or length(set_invoice_e_endpoint.endpoint_id) > 200 then
    ${fail("E_INVOICE_ENDPOINT_INVALID", "an endpoint is a four-digit EAS scheme and a non-empty id of at most 200 characters", "22023")}
  end if;
  insert into ${endpoints} (${p("tenant")}, ${p("partyKind")}, ${p("partyId")}, ${p("scheme")}, ${p("endpoint")})
  values (set_invoice_e_endpoint.tenant, set_invoice_e_endpoint.party_kind, set_invoice_e_endpoint.party_id, set_invoice_e_endpoint.scheme, trim(set_invoice_e_endpoint.endpoint_id))
  on conflict (${p("tenant")}, ${p("partyKind")}, ${p("partyId")}) do update
    set ${p("scheme")} = excluded.${p("scheme")}, ${p("endpoint")} = excluded.${p("endpoint")}, ${p("updatedAt")} = now()
  returning * into v_row;
  return ${endpointJson("v_row")};
end;
$$;
${userGrant(`${fn("set_invoice_e_endpoint")}(${ctx.idType}, text, text, text, text)`)}

-- The Peppol participant ids of an invoice: the seller (its legal entity, else
-- the organization) and the buyer (its company). Each is null when none is set.
create or replace function ${fn("e_invoice_endpoints")}(invoice uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t("invoices")};
  v_seller jsonb;
  v_buyer jsonb;
begin
  select * into v_row from ${t("invoices")} x where x.${i("id")} = e_invoice_endpoints.invoice and ${h.can("x", n.read)};
  if v_row.${i("id")} is null then
    ${fail("INVOICE_NOT_FOUND", "no such invoice you can read", "P0002")}
  end if;
  select coalesce(
    (select ${endpointJson("e")} from ${endpoints} e where e.${p("tenant")} = v_row.${i("tenant")} and e.${p("partyKind")} = 'legal_entity' and e.${p("partyId")} = ${entity}),
    (select ${endpointJson("e")} from ${endpoints} e where e.${p("tenant")} = v_row.${i("tenant")} and e.${p("partyKind")} = 'organization' and e.${p("partyId")} = v_row.${i("tenant")}::text)
  ) into v_seller;
  select ${endpointJson("e")} into v_buyer from ${endpoints} e
  where e.${p("tenant")} = v_row.${i("tenant")} and e.${p("partyKind")} = 'company' and e.${p("partyId")} = ${buyer};
  return jsonb_build_object('seller', v_seller, 'buyer', v_buyer);
end;
$$;
${userGrant(`${fn("e_invoice_endpoints")}(uuid)`)}

-- The party that has a participant id: { organizationId, partyKind, partyId },
-- or null. A received document's supplier is found by it. A null tenant
-- searches every organization and needs the service role: a webhook finds the
-- organization a document was sent to by its receiver's participant id.
create or replace function ${fn("find_e_endpoint_party")}(tenant ${ctx.idType}, scheme text, endpoint_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${n.service} or (find_e_endpoint_party.tenant is not null and ${ctx.scope.can("find_e_endpoint_party.tenant", n.read)})) then
    ${fail("INVOICE_FORBIDDEN", "not allowed to read this organization's invoices", "42501")}
  end if;
  return (
    select jsonb_build_object('organizationId', e.${p("tenant")}, 'partyKind', e.${p("partyKind")}, 'partyId', e.${p("partyId")})
    from ${endpoints} e
    where (find_e_endpoint_party.tenant is null or e.${p("tenant")} = find_e_endpoint_party.tenant)
      and e.${p("scheme")} = find_e_endpoint_party.scheme
      and lower(e.${p("endpoint")}) = lower(find_e_endpoint_party.endpoint_id)
    order by case e.${p("partyKind")} when 'company' then 0 else 1 end, e.${p("createdAt")}
    limit 1
  );
end;
$$;
${userGrant(`${fn("find_e_endpoint_party")}(${ctx.idType}, text, text)`)}

-- Records a document a channel took from the app (outbound, queued by
-- default; ready without a message id before the hand-over) or delivered to it
-- (inbound, received with an invoice, else unmatched). A repeat of the same
-- channel and message id changes nothing and returns created = false. Needs
-- invoices.send. Returns { created, delivery }.
create or replace function ${fn("record_e_invoice_delivery")}(tenant ${ctx.idType}, direction text, channel text, message_id text default null, format text default null, state text default null, invoice uuid default null, reason text default null, document_hash text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t("invoices")};
  v_delivery ${deliveries};
  v_state text;
  v_created boolean := true;
begin
  if not ${allowed("record_e_invoice_delivery.tenant", n.send)} then
    ${fail("INVOICE_FORBIDDEN", "not allowed to send invoices in this organization", "42501")}
  end if;
  if record_e_invoice_delivery.direction not in ('outbound', 'inbound') then
    ${fail("E_INVOICE_DELIVERY_INVALID", "direction is outbound or inbound", "22023")}
  end if;
  v_state := coalesce(record_e_invoice_delivery.state, case
    when record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.message_id is null then 'ready'
    when record_e_invoice_delivery.direction = 'outbound' then 'queued'
    when record_e_invoice_delivery.invoice is null then 'unmatched'
    else 'received' end);
  if v_state not in (${sqlList(E_INVOICE_DELIVERY_STATES)})
    or (record_e_invoice_delivery.direction = 'outbound' and v_state in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'inbound' and v_state not in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.invoice is null)
    or nullif(trim(record_e_invoice_delivery.channel), '') is null
    or (nullif(trim(record_e_invoice_delivery.message_id), '') is null and v_state <> 'ready') then
    ${fail("E_INVOICE_DELIVERY_INVALID", "a delivery needs a channel, a message id unless it is ready, and a state that fits its direction (an outbound one an invoice)", "22023")}
  end if;
  if record_e_invoice_delivery.invoice is not null then
    select * into v_row from ${t("invoices")} x
    where x.${i("id")} = record_e_invoice_delivery.invoice and x.${i("tenant")} = record_e_invoice_delivery.tenant;
    if v_row.${i("id")} is null then
      ${fail("INVOICE_NOT_FOUND", "no such invoice in this organization", "P0002")}
    end if;
  end if;
  insert into ${deliveries} (${d("tenant")}, ${d("invoice")}, ${d("direction")}, ${d("format")}, ${d("channel")}, ${d("messageId")}, ${d("state")}, ${d("reason")}, ${d("documentHash")}, ${d("retentionRequired")})
  values (record_e_invoice_delivery.tenant, record_e_invoice_delivery.invoice, record_e_invoice_delivery.direction, nullif(trim(record_e_invoice_delivery.format), ''), record_e_invoice_delivery.channel, nullif(trim(record_e_invoice_delivery.message_id), ''), v_state, nullif(trim(record_e_invoice_delivery.reason), ''), record_e_invoice_delivery.document_hash, nullif(trim(record_e_invoice_delivery.message_id), '') is not null)
  on conflict (${d("tenant")}, ${d("channel")}, ${d("messageId")}) do nothing
  returning * into v_delivery;
  if v_delivery.${d("id")} is null then
    v_created := false;
    select * into v_delivery from ${deliveries} x
    where x.${d("tenant")} = record_e_invoice_delivery.tenant and x.${d("channel")} = record_e_invoice_delivery.channel and x.${d("messageId")} = record_e_invoice_delivery.message_id;
  elsif v_row.${i("id")} is not null then
    if v_state = 'received' then
      ${h.record("invoice.e_invoice_received", "v_row", eventExtra("v_delivery"), true)}
    elsif v_state <> 'ready' then
      ${h.record("invoice.e_invoice_sent", "v_row", eventExtra("v_delivery"), true)}
    end if;
  end if;
  return jsonb_build_object('created', v_created, 'delivery', ${deliveryJson("v_delivery")});
end;
$$;
${userGrant(`${fn("record_e_invoice_delivery")}(${ctx.idType}, text, text, text, text, text, uuid, text, text)`)}

-- Moves a delivery on along E_INVOICE_DELIVERY_TRANSITIONS: ready to queued
-- (with the message id the channel gave it) or rejected; queued to pending,
-- delivered or rejected; pending to delivered or rejected; delivered or
-- received to approved or rejected by an invoice response; unmatched to
-- received (with the invoice it became) or unmatched again with a new reason.
-- Needs invoices.send; only a person approves or rejects a received one.
-- Returns the delivery.
drop function if exists ${fn("set_e_invoice_delivery_state")}(uuid, text, text, uuid);
create or replace function ${fn("set_e_invoice_delivery_state")}(delivery uuid, state text, reason text default null, invoice uuid default null, message_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delivery ${deliveries};
  v_row ${t("invoices")};
  v_target uuid;
  v_from text;
  v_to text := set_e_invoice_delivery_state.state;
  v_message text := nullif(trim(set_e_invoice_delivery_state.message_id), '');
begin
  select * into v_delivery from ${deliveries} x
  where x.${d("id")} = set_e_invoice_delivery_state.delivery and ${allowed(`x.${d("tenant")}`, n.send)} for update;
  if v_delivery.${d("id")} is null then
    ${fail("E_INVOICE_DELIVERY_NOT_FOUND", "no such delivery you can update", "P0002")}
  end if;
  if v_delivery.${d("direction")} = 'inbound' and v_to in ('approved', 'rejected') then
    -- To accept or reject a supplier's invoice is a decision.
    ${actorApprovalForbidden()}
    if v_delivery.${d("pendingResponseCode")} in (${decisions})
      and (v_delivery.${d("pendingResponseCode")} = 'RE') <> (v_to = 'rejected') then
      ${conflict("E_INVOICE_RESPONSE_PENDING", "another answer is being sent to the seller, or may have reached them; send it again first")}
    end if;
  end if;
  v_from := v_delivery.${d("state")};
  if not (
    ${transitionsSql()}
  ) then
    ${fail("E_INVOICE_DELIVERY_STATE", "the delivery can't move from its state to that one; see the e-invoicing delivery states", "55000")}
  end if;
  if v_message is not null and v_delivery.${d("messageId")} is not null and v_message <> v_delivery.${d("messageId")} then
    ${fail("E_INVOICE_DELIVERY_INVALID", "the delivery already has another message id", "22023")}
  end if;
  v_message := coalesce(v_delivery.${d("messageId")}, v_message);
  if v_message is null and v_to <> 'rejected' then
    ${fail("E_INVOICE_DELIVERY_INVALID", "a ready delivery is queued with the message id the channel gave it", "22023")}
  end if;
  v_target := coalesce(set_e_invoice_delivery_state.invoice, v_delivery.${d("invoice")});
  if v_to = 'received' and v_target is null then
    ${fail("E_INVOICE_DELIVERY_INVALID", "a received delivery names the invoice it became", "22023")}
  end if;
  if v_target is not null then
    select * into v_row from ${t("invoices")} x
    where x.${i("id")} = v_target and x.${i("tenant")} = v_delivery.${d("tenant")};
    if v_row.${i("id")} is null then
      ${fail("INVOICE_NOT_FOUND", "no such invoice in this organization", "P0002")}
    end if;
  end if;
  update ${deliveries} x set
    ${d("state")} = v_to,
    ${d("reason")} = nullif(trim(set_e_invoice_delivery_state.reason), ''),
    ${d("invoice")} = v_target,
    ${d("messageId")} = v_message,
    ${d("retentionRequired")} = x.${d("retentionRequired")} or v_message is not null,
    ${d("updatedAt")} = now()
  where x.${d("id")} = v_delivery.${d("id")}
  returning * into v_delivery;
  if v_row.${i("id")} is not null then
    if v_to = 'queued' then
      ${h.record("invoice.e_invoice_sent", "v_row", eventExtra("v_delivery"), true)}
    elsif v_to = 'delivered' then
      ${h.record("invoice.e_invoice_delivered", "v_row", eventExtra("v_delivery"), true)}
    elsif v_to = 'rejected' then
      ${h.record("invoice.e_invoice_rejected", "v_row", eventExtra("v_delivery"), true)}
    elsif v_to = 'approved' then
      ${h.record("invoice.e_invoice_approved", "v_row", eventExtra("v_delivery"), true)}
    elsif v_to = 'received' then
      ${h.record("invoice.e_invoice_received", "v_row", eventExtra("v_delivery"), true)}
    end if;
  end if;
  return ${deliveryJson("v_delivery")};
end;
$$;
${userGrant(`${fn("set_e_invoice_delivery_state")}(uuid, text, text, uuid, text)`)}

-- Records an invoice response on a delivery: the buyer's on a sent document,
-- ours on a received one. CA, AP and PD approve it, RE rejects it, and AB, IP
-- and UQ leave it open (a sent one is then delivered). A repeated or older
-- code, and one that contradicts an approval or a rejection, changes nothing.
-- It ends the reservation of reserve_e_invoice_response. Needs invoices.send.
-- Returns { changed, delivery }.
create or replace function ${fn("record_e_invoice_response")}(delivery uuid, response_code text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_delivery ${deliveries};
  v_row ${t("invoices")};
  v_from text;
  v_code text := upper(trim(record_e_invoice_response.response_code));
  v_to text;
  v_changes boolean;
begin
  ${loadForResponse("record_e_invoice_response")}
  ${refuseWhileSending(` and v_delivery.${d("pendingResponseCode")} <> v_code`)}
  if not v_changes then
    update ${deliveries} x set ${noPending}
    where x.${d("id")} = v_delivery.${d("id")} and x.${d("pendingResponseCode")} = v_code;
    return jsonb_build_object('changed', false, 'delivery', ${deliveryJson("v_delivery")});
  end if;
  update ${deliveries} x set
    ${d("state")} = v_to,
    ${d("responseCode")} = v_code,
    ${noPending},
    ${d("reason")} = left(nullif(trim(record_e_invoice_response.reason), ''), 2000),
    ${d("updatedAt")} = now()
  where x.${d("id")} = v_delivery.${d("id")}
  returning * into v_delivery;
  select * into v_row from ${t("invoices")} x
  where x.${i("id")} = v_delivery.${d("invoice")} and x.${i("tenant")} = v_delivery.${d("tenant")};
  if v_row.${i("id")} is not null then
    ${h.record("invoice.e_invoice_responded", "v_row", `${eventExtra("v_delivery")}, 'responseCode', v_code, 'direction', v_delivery.${d("direction")}`, true, `'invoice.e_invoice_responded:' || v_delivery.${d("id")}::text || ':' || v_code`)}
    if v_from is distinct from v_to and v_to = 'delivered' then
      ${h.record("invoice.e_invoice_delivered", "v_row", eventExtra("v_delivery"), true)}
    elsif v_from is distinct from v_to and v_to = 'rejected' then
      ${h.record("invoice.e_invoice_rejected", "v_row", eventExtra("v_delivery"), true)}
    elsif v_from is distinct from v_to then
      ${h.record("invoice.e_invoice_approved", "v_row", eventExtra("v_delivery"), true)}
    end if;
  end if;
  return jsonb_build_object('changed', true, 'delivery', ${deliveryJson("v_delivery")});
end;
$$;
${userGrant(`${fn("record_e_invoice_response")}(uuid, text, text)`)}

-- Reserves the answer to a received document before it is sent, with every
-- check record_e_invoice_response makes, so a caller it would refuse sends
-- nothing. While one answer is being sent, every other is refused
-- (E_INVOICE_RESPONSE_PENDING). After a failed or lost send the seller may have
-- it, so the same code is reserved again with the same id, and another one only
-- with replace_unsent. Needs invoices.send. Returns { reserved, responseId,
-- delivery }; reserved is false when the answer would change nothing.
create or replace function ${fn("reserve_e_invoice_response")}(delivery uuid, response_code text, replace_unsent boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_delivery ${deliveries};
  v_from text;
  v_code text := upper(trim(reserve_e_invoice_response.response_code));
  v_to text;
  v_changes boolean;
begin
  ${loadForResponse("reserve_e_invoice_response")}
  if v_delivery.${d("direction")} <> 'inbound' then
    ${fail("E_INVOICE_DELIVERY_INVALID", "only a received document is answered", "22023")}
  end if;
  if not v_changes then
    return jsonb_build_object('reserved', false, 'responseId', null, 'delivery', ${deliveryJson("v_delivery")});
  end if;
  ${refuseWhileSending()}
  if v_delivery.${d("pendingResponseCode")} <> v_code and not coalesce(reserve_e_invoice_response.replace_unsent, false) then
    ${raise("the answer % failed to send but may have reached the seller; send it again, or replace it when you know it did not", "PT409", "E_INVOICE_RESPONSE_PENDING", `v_delivery.${d("pendingResponseCode")}`)}
  end if;
  update ${deliveries} x set
    ${d("pendingResponseId")} = case when x.${d("pendingResponseCode")} = v_code then x.${d("pendingResponseId")} else gen_random_uuid() end,
    ${d("pendingResponseCode")} = v_code,
    ${d("pendingResponseAt")} = now()
  where x.${d("id")} = v_delivery.${d("id")}
  returning * into v_delivery;
  return jsonb_build_object('reserved', true, 'responseId', v_delivery.${d("pendingResponseId")}, 'delivery', ${deliveryJson("v_delivery")});
end;
$$;
${userGrant(`${fn("reserve_e_invoice_response")}(uuid, text, boolean)`)}

-- Says the sending of a reserved answer failed, so it can be tried again at
-- once. Needs invoices.send.
create or replace function ${fn("release_e_invoice_response")}(delivery uuid, response_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update ${deliveries} x set ${d("pendingResponseAt")} = null
  where x.${d("id")} = release_e_invoice_response.delivery
    and x.${d("pendingResponseId")} = release_e_invoice_response.response_id
    and ${allowed(`x.${d("tenant")}`, n.send)};
$$;
${userGrant(`${fn("release_e_invoice_response")}(uuid, uuid)`)}

-- Accepts a purchase bill that arrived over the network: issues the draft and
-- moves its document to approved, both or neither. Needs what issue_invoice and
-- set_e_invoice_delivery_state need. Returns { invoice, delivery }.
-- @bsb-human-only
create or replace function ${fn("accept_e_invoice")}(delivery uuid, issued_on date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delivery ${deliveries};
  v_invoice jsonb;
begin
  select * into v_delivery from ${deliveries} x
  where x.${d("id")} = accept_e_invoice.delivery and x.${d("direction")} = 'inbound' and ${allowed(`x.${d("tenant")}`, n.send)} for update;
  if v_delivery.${d("invoice")} is null then
    ${fail("E_INVOICE_DELIVERY_NOT_FOUND", "no such received bill you can accept", "P0002")}
  end if;
  v_invoice := ${fn("issue_invoice")}(v_delivery.${d("invoice")}, accept_e_invoice.issued_on);
  return jsonb_build_object('invoice', v_invoice, 'delivery', ${fn("set_e_invoice_delivery_state")}(v_delivery.${d("id")}, 'approved'));
end;
$$;
${userGrant(`${fn("accept_e_invoice")}(uuid, date)`)}

-- The delivery a channel knows by a message id, or null. A null tenant searches
-- every organization and needs the service role: a status webhook names the
-- message, not the organization.
create or replace function ${fn("find_e_invoice_delivery")}(channel text, message_id text, tenant ${ctx.idType} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${n.service} or (find_e_invoice_delivery.tenant is not null and ${ctx.scope.can("find_e_invoice_delivery.tenant", n.read)})) then
    ${fail("INVOICE_FORBIDDEN", "not allowed to read this organization's invoices", "42501")}
  end if;
  return (
    select ${deliveryJson("x")}
    from ${deliveries} x
    where x.${d("channel")} = find_e_invoice_delivery.channel
      and x.${d("messageId")} = find_e_invoice_delivery.message_id
      and (find_e_invoice_delivery.tenant is null or x.${d("tenant")} = find_e_invoice_delivery.tenant)
    order by x.${d("createdAt")}
    limit 1
  );
end;
$$;
${userGrant(`${fn("find_e_invoice_delivery")}(text, text, ${ctx.idType})`)}

-- Records where a party with a participant id stands at its access point's SMP:
-- not_registered, sender, smp_registration, receiver or rejected. Needs
-- invoices.manage and an endpoint set with set_invoice_e_endpoint. Returns the
-- registration.
create or replace function ${fn("set_e_invoice_registration")}(tenant ${ctx.idType}, party_kind text, party_id text, channel text, registration text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${endpoints};
begin
  if not ${allowed("set_e_invoice_registration.tenant", n.manage)} then
    ${fail("INVOICE_FORBIDDEN", "not allowed to manage invoices in this organization", "42501")}
  end if;
  if set_e_invoice_registration.registration is null
    or set_e_invoice_registration.registration not in (${sqlList(E_INVOICE_REGISTRATION_STATES)})
    or nullif(trim(set_e_invoice_registration.channel), '') is null
    or length(set_e_invoice_registration.channel) > 100 then
    ${fail("E_INVOICE_REGISTRATION_INVALID", "a registration names its channel and is not_registered, sender, smp_registration, receiver or rejected", "22023")}
  end if;
  update ${endpoints} x set
    ${p("registration")} = set_e_invoice_registration.registration,
    ${p("registrationChannel")} = set_e_invoice_registration.channel,
    ${p("registrationReason")} = left(nullif(trim(set_e_invoice_registration.reason), ''), 2000),
    ${p("updatedAt")} = now()
  where x.${p("tenant")} = set_e_invoice_registration.tenant
    and x.${p("partyKind")} = set_e_invoice_registration.party_kind
    and x.${p("partyId")} = set_e_invoice_registration.party_id
  returning * into v_row;
  if v_row.${p("id")} is null then
    ${fail("E_INVOICE_ENDPOINT_MISSING", "set the party's participant id with set_invoice_e_endpoint first", "P0002")}
  end if;
  return ${registrationJson("v_row")};
end;
$$;
${userGrant(`${fn("set_e_invoice_registration")}(${ctx.idType}, text, text, text, text, text)`)}

-- The participant ids of an organization's own parties (the organization and
-- its legal entities) with where each stands at its SMP.
create or replace function ${fn("list_e_invoice_registrations")}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${allowed("list_e_invoice_registrations.tenant", n.read)} then
    ${fail("INVOICE_FORBIDDEN", "not allowed to read this organization's invoices", "42501")}
  end if;
  return coalesce((
    select jsonb_agg(${registrationJson("x")} order by x.${p("partyKind")} desc, x.${p("partyId")})
    from ${endpoints} x
    where x.${p("tenant")} = list_e_invoice_registrations.tenant
      and x.${p("partyKind")} in ('organization', 'legal_entity')
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_e_invoice_registrations")}(${ctx.idType})`)}

-- The deliveries of an organization, newest first, at most 500, filtered by
-- direction, state or invoice.
create or replace function ${fn("list_e_invoice_deliveries")}(tenant ${ctx.idType}, direction text default null, state text default null, invoice uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${allowed("list_e_invoice_deliveries.tenant", n.read)} then
    ${fail("INVOICE_FORBIDDEN", "not allowed to read this organization's invoices", "42501")}
  end if;
  return coalesce((
    select jsonb_agg(${deliveryJson("x")} order by x.${d("createdAt")} desc)
    from (
      select * from ${deliveries} y
      where y.${d("tenant")} = list_e_invoice_deliveries.tenant
        and (list_e_invoice_deliveries.direction is null or y.${d("direction")} = list_e_invoice_deliveries.direction)
        and (list_e_invoice_deliveries.state is null or y.${d("state")} = list_e_invoice_deliveries.state)
        and (list_e_invoice_deliveries.invoice is null or y.${d("invoice")} = list_e_invoice_deliveries.invoice)
      order by y.${d("createdAt")} desc
      limit 500
    ) x
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_e_invoice_deliveries")}(${ctx.idType}, text, text, uuid)`)}
`;
}

/** The contract of the e-invoice functions. */
export function eDeliveryContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  if (!hasEDelivery(ctx)) {
    return [];
  }

  return [
    {
      name: "set_invoice_e_endpoint",
      args: ["{id}", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    { name: "e_invoice_endpoints", args: ["uuid"], returns: "jsonb" },
    {
      name: "find_e_endpoint_party",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "record_e_invoice_delivery",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "text",
        "text",
        "uuid",
        "text",
        "text",
      ],
      returns: "jsonb",
    },
    {
      name: "set_e_invoice_delivery_state",
      args: ["uuid", "text", "text", "uuid", "text"],
      returns: "jsonb",
    },
    {
      name: "record_e_invoice_response",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "reserve_e_invoice_response",
      args: ["uuid", "text", "boolean"],
      returns: "jsonb",
    },
    {
      name: "release_e_invoice_response",
      args: ["uuid", "uuid"],
      returns: "void",
    },
    { name: "accept_e_invoice", args: ["uuid", "date"], returns: "jsonb" },
    {
      name: "find_e_invoice_delivery",
      args: ["text", "text", "{id}"],
      returns: "jsonb",
    },
    {
      name: "set_e_invoice_registration",
      args: ["{id}", "text", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    { name: "list_e_invoice_registrations", args: ["{id}"], returns: "jsonb" },
    {
      name: "list_e_invoice_deliveries",
      args: ["{id}", "text", "text", "uuid"],
      returns: "jsonb",
    },
  ];
}
