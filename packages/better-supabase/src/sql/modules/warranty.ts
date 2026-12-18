import type { WarrantyEvents } from "../../blocks/warranty/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition, BlockSqlUpgrade } from "../module-types.ts";
import type { WarrantyLineSql } from "./warranty-lines.ts";

import { sqlIdent } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  fail,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";
import { transitionTrigger } from "./state-machine.ts";
import {
  warrantyExtensionsContract,
  warrantyExtensionsSql,
} from "./warranty-extensions.ts";
import {
  creditedTotal,
  feedbackJson,
  warrantyFeedbackFunctions,
  warrantyFeedbackTables,
} from "./warranty-feedback.ts";
import {
  insertLines,
  linesJson,
  warrantyLineFunctions,
  warrantyLinesTable,
} from "./warranty-lines.ts";
import { WARRANTY_STATUSES } from "./warranty-values.ts";

const CLAIM = ["organizationId", "id", "title", "assetId", "status"] as const;

const EVENTS: BlockSqlEvents<WarrantyEvents> = {
  "warranty_claim.created": { subject: "warranty-claims", payload: CLAIM },
  "warranty_claim.submitted": { subject: "warranty-claims", payload: CLAIM },
  "warranty_claim.decided": {
    subject: "warranty-claims",
    payload: [...CLAIM, "decision"],
  },
  "warranty_claim.closed": { subject: "warranty-claims", payload: CLAIM },
  "warranty_claim.received": {
    subject: "warranty-claims",
    payload: [...CLAIM, "amount", "receivedAmount"],
  },
  "warranty_claim.feedback_added": {
    subject: "warranty-claims",
    payload: [...CLAIM, "feedbackStatus"],
  },
  "warranty_claim.credited": {
    subject: "warranty-claims",
    payload: [...CLAIM, "amount", "creditedAmount", "sourceType", "sourceId"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    warranty_claim: {
      table: "claims",
      singular: "warranty_claim",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "write", upload: "write" },
        search: { title: "title", body: ["manufacturer", "decision"] },
      },
    },
  },
  events: EVENTS,
  options: [],
  tables: {
    claims: {
      name: "warranty_claims",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        title: "title",
        supplier: "supplier_id",
        manufacturer: "manufacturer",
        asset: "asset_id",
        amount: "amount",
        currency: "currency",
        status: "status",
        decision: "decision",
        decidedAt: "decided_at",
        decidedBy: "decided_by",
        reference: "reference",
        sourceType: "source_type",
        sourceId: "source_id",
        approvedAmount: "approved_amount",
        receivedAmount: "received_amount",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    lines: {
      name: "warranty_claim_lines",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        claim: "claim_id",
        position: "position",
        kind: "kind",
        description: "description",
        quantity: "quantity",
        amount: "amount",
        serial: "serial",
        labourCode: "labour_code",
        labourMinutes: "labour_minutes",
      },
    },
    feedback: {
      name: "warranty_claim_feedback",
      app: {},
      lifecycle: { tenant: "tenant", user: "recordedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        claim: "claim_id",
        status: "status",
        message: "message",
        reference: "reference",
        recordedBy: "recorded_by",
        createdAt: "created_at",
      },
    },
    credits: {
      name: "warranty_claim_credits",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        claim: "claim_id",
        sourceType: "source_type",
        sourceId: "source_id",
        amount: "amount",
        currency: "currency",
        note: "note",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
  },
};

const quoted = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

const UUID =
  "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$";

const STATUSES = quoted(WARRANTY_STATUSES);

type WarrantySql = WarrantyLineSql;

function warrantySql(ctx: BlockSqlContext): WarrantySql {
  const c = (column: string): string => ctx.col("claims", column);
  const read = ctx.permission("read", OPERATIONS["warranty.read"]);
  const write = ctx.permission("write", OPERATIONS["warranty.write"]);
  const decide = ctx.permission("decide", OPERATIONS["warranty.decide"]);

  const l = (column: string): string => ctx.col("lines", column);
  const lines = ctx.table("lines");
  const f = (column: string): string => ctx.col("feedback", column);
  const r = (column: string): string => ctx.col("credits", column);
  const feedback = ctx.table("feedback");
  const credits = ctx.table("credits");

  return {
    claims: ctx.table("claims"),
    lines,
    feedback,
    credits,
    c,
    l,
    f,
    r,
    read,
    write,
    decide,
    allowed: (tenant, permission) =>
      `(${SERVICE_CALLER} or (${tenant} is not null and ${ctx.scope.can(tenant, permission)}))`,
    // The literal is the catalog entry. The argument is what the function raises.
    invalid: (message) =>
      fail(
        "WARRANTY_INVALID",
        "a warranty claim is invalid",
        "22023",
      ).replaceAll("a warranty claim is invalid", message),
    forbidden: (message) =>
      fail(
        "WARRANTY_FORBIDDEN",
        "not allowed to change a warranty claim",
      ).replaceAll("not allowed to change a warranty claim", message),
    missing: fail("WARRANTY_NOT_FOUND", "no such warranty claim", "P0002"),
    transition: fail(
      "WARRANTY_TRANSITION",
      "that status change is not allowed",
    ),
    claim: (row) => `jsonb_build_object(
    'id', ${row}.${c("id")},
    'organizationId', ${row}.${c("tenant")},
    'title', ${row}.${c("title")},
    'assetId', ${row}.${c("asset")},
    'supplierId', ${row}.${c("supplier")},
    'manufacturer', ${row}.${c("manufacturer")},
    'amount', ${row}.${c("amount")}::text,
    'currency', ${row}.${c("currency")},
    'status', ${row}.${c("status")},
    'decision', ${row}.${c("decision")},
    'decidedAt', ${row}.${c("decidedAt")},
    'decidedBy', ${row}.${c("decidedBy")},
    'reference', ${row}.${c("reference")},
    'sourceType', ${row}.${c("sourceType")},
    'sourceId', ${row}.${c("sourceId")},
    'approvedAmount', ${row}.${c("approvedAmount")}::text,
    'receivedAmount', ${row}.${c("receivedAmount")}::text,
    'creditedAmount', ${creditedTotal({ credits, r }, `${row}.${c("id")}`)}::text,
    'feedback', ${feedbackJson({ feedback, f }, `${row}.${c("id")}`)},
    'lines', ${linesJson({ lines, l }, `${row}.${c("id")}`)})`,
  };
}

function tables(ctx: BlockSqlContext): string {
  const q = warrantySql(ctx);
  const { c, claims } = q;
  const physical = ctx.tableName("claims").name;

  const index = (suffix: string): string =>
    sqlIdent(`bsb_${physical}_${suffix}`);

  const readPolicy = renderPolicy(
    makePolicy({
      table: claims,
      name: index("read"),
      command: "select",
      roles: ["authenticated"],
      using: ctx.scope.check(c("tenant"), q.read),
    }),
    { target: claims },
  );

  return `
create table if not exists ${claims} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("title")} text not null check (char_length(${c("title")}) between 1 and 200),
  ${c("supplier")} uuid,
  ${c("manufacturer")} text,
  ${c("asset")} uuid,
  ${c("amount")} bigint not null check (${c("amount")} >= 0),
  ${c("currency")} text not null check (${c("currency")} ~ '^[A-Z]{3}$'),
  ${c("status")} text not null default 'draft' check (${c("status")} in (${STATUSES})),
  ${c("decision")} text,
  ${c("decidedAt")} timestamptz,
  ${c("decidedBy")} uuid,
  -- The supplier's return or RMA number.
  ${c("reference")} text check (${c("reference")} is null or char_length(${c("reference")}) between 1 and 120),
  -- The record the claim came from, such as the work order that replaced the part.
  ${c("sourceType")} text check (${c("sourceType")} is null or ${c("sourceType")} ~ '^[a-z][a-z0-9_]{0,62}$'),
  ${c("sourceId")} text,
  -- What the supplier agreed to pay, at most amount, and what it paid so far.
  ${c("approvedAmount")} bigint check (${c("approvedAmount")} is null or ${c("approvedAmount")} between 0 and ${c("amount")}),
  ${c("receivedAmount")} bigint not null default 0 check (${c("receivedAmount")} >= 0),
  ${c("createdBy")} uuid,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  -- A claim names the supplier, the manufacturer, or both.
  check (${c("supplier")} is not null or nullif(btrim(${c("manufacturer")}), '') is not null),
  check ((${c("sourceType")} is null) = (${c("sourceId")} is null)),
  check (${c("receivedAmount")} <= coalesce(${c("approvedAmount")}, 0)),
  unique (${c("tenant")}, ${c("id")})
);
create index if not exists ${index("asset_idx")} on ${claims} (${c("tenant")}, ${c("asset")}) where ${c("asset")} is not null;
create index if not exists ${index("status_idx")} on ${claims} (${c("tenant")}, ${c("status")});
create index if not exists ${index("source_idx")} on ${claims} (${c("tenant")}, ${c("sourceType")}, ${c("sourceId")}) where ${c("sourceId")} is not null;
${lockTable(claims, { read: true })}
${readPolicy}
${warrantyLinesTable(ctx, q)}
${warrantyFeedbackTables(ctx, q)}`;
}

function functions(ctx: BlockSqlContext): string {
  const q = warrantySql(ctx);
  const { c, claims } = q;
  const fn = (name: string): string => ctx.fn(name);

  const idType = ctx.idType;

  const list = {
    name: "list_warranty_claims",
    from: claims,
    alias: "x",
    where: [
      `x.${c("tenant")} = list_warranty_claims.tenant`,
      filterAny("status", `x.${c("status")}`),
      filterAny("assetId", `x.${c("asset")}`, "uuid"),
      filterAny("sourceId", `x.${c("sourceId")}`),
      `(v_search is null or x.${c("title")} ilike v_search or x.${c("reference")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
      amount: [
        { expr: `x.${c("amount")}`, dir: "desc", type: "bigint" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { status: `x.${c("status")}` },
    rowJson: q.claim("x"),
    invalid: q.invalid,
  } as const;

  return `
-- A draft claim for an asset, covered for amount in currency's minor units.
-- supplierId or manufacturer is required. Needs warranty.write.
create or replace function ${fn("create_warranty_claim")}(tenant ${idType}, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
  v_title text;
  v_asset text;
  v_supplier text;
  v_manufacturer text;
  v_amount text;
  v_currency text;
  v_reference text;
  v_source_type text;
  v_source_id text;
  v_lines jsonb;
begin
  if not ${q.allowed("create_warranty_claim.tenant", q.write)} then
    ${q.forbidden("not allowed to write warranty claims")}
  end if;
  if jsonb_typeof(create_warranty_claim.input) is distinct from 'object' then
    ${q.invalid("input must be an object")}
  end if;
  v_title := btrim(create_warranty_claim.input ->> 'title');
  v_asset := nullif(create_warranty_claim.input ->> 'assetId', '');
  v_supplier := nullif(create_warranty_claim.input ->> 'supplierId', '');
  v_manufacturer := nullif(btrim(create_warranty_claim.input ->> 'manufacturer'), '');
  v_amount := create_warranty_claim.input ->> 'amount';
  v_currency := upper(btrim(create_warranty_claim.input ->> 'currency'));
  v_reference := nullif(btrim(create_warranty_claim.input ->> 'reference'), '');
  v_source_type := nullif(create_warranty_claim.input #>> '{source,type}', '');
  v_source_id := nullif(create_warranty_claim.input #>> '{source,id}', '');
  v_lines := create_warranty_claim.input -> 'lines';
  if v_amount is null and v_lines is not null then
    v_amount := '0';
  end if;
  if v_title is null or char_length(v_title) not between 1 and 200 then
    ${q.invalid("title must be 1 to 200 characters")}
  end if;
  if v_asset is not null and v_asset !~ '${UUID}' then
    ${q.invalid("assetId must be a uuid")}
  end if;
  if v_supplier is not null and v_supplier !~ '${UUID}' then
    ${q.invalid("supplierId must be a uuid")}
  end if;
  if v_supplier is null and v_manufacturer is null then
    ${q.invalid("a claim names a supplier or a manufacturer")}
  end if;
  if v_amount is null or v_amount !~ '^[0-9]+$' then
    ${q.invalid("amount is minor units, as digits")}
  end if;
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    ${q.invalid("currency is an ISO 4217 code")}
  end if;
  if (v_source_type is null) <> (v_source_id is null) or v_source_type !~ '^[a-z][a-z0-9_]{0,62}$' then
    ${q.invalid("source is { type, id } with a lowercase type")}
  end if;
  if char_length(v_reference) > 120 then
    ${q.invalid("reference is at most 120 characters")}
  end if;
  insert into ${claims} (
    ${c("tenant")}, ${c("title")}, ${c("supplier")}, ${c("manufacturer")}, ${c("asset")},
    ${c("amount")}, ${c("currency")}, ${c("reference")}, ${c("sourceType")}, ${c("sourceId")}, ${c("createdBy")}
  ) values (
    create_warranty_claim.tenant, v_title, v_supplier::uuid, v_manufacturer, v_asset::uuid,
    v_amount::bigint, v_currency, v_reference, v_source_type, v_source_id, auth.uid()
  ) returning * into v_row;
  if v_lines is not null then
    ${insertLines(q, `v_row.${c("id")}`, `v_row.${c("tenant")}`, "v_lines")}
    update ${claims} x set ${c("amount")} = coalesce((select sum(l.${q.l("amount")}) from ${q.lines} l where l.${q.l("claim")} = v_row.${c("id")}), 0)
    where x.${c("id")} = v_row.${c("id")}
    returning * into v_row;
  end if;
  ${ctx.record({
    type: "warranty_claim.created",
    payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'title', v_row.${c("title")}, 'assetId', v_row.${c("asset")}, 'status', v_row.${c("status")})`,
    subject: `'warranty-claims/' || v_row.${c("id")}::text`,
    tenant: `v_row.${c("tenant")}`,
    audit: false,
  })}
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("create_warranty_claim")}(${idType}, jsonb)`)}

-- draft -> submitted. Needs warranty.write.
create or replace function ${fn("submit_warranty_claim")}(claim_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
begin
  select * into v_row from ${claims} x where x.${c("id")} = submit_warranty_claim.claim_id for update;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  if not ${q.allowed(`v_row.${c("tenant")}`, q.write)} then
    ${q.forbidden("not allowed to write warranty claims")}
  end if;
  if v_row.${c("status")} is distinct from 'draft' then
    ${q.transition}
  end if;
  update ${claims} x set ${c("status")} = 'submitted', ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${ctx.record({
    type: "warranty_claim.submitted",
    payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'title', v_row.${c("title")}, 'assetId', v_row.${c("asset")}, 'status', v_row.${c("status")})`,
    subject: `'warranty-claims/' || v_row.${c("id")}::text`,
    tenant: `v_row.${c("tenant")}`,
    audit: false,
  })}
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("submit_warranty_claim")}(uuid)`)}

-- submitted -> approved or denied, then either -> closed.
-- Approving or denying stores the decision. Needs warranty.decide.
-- The state machine allows the same edges when it is installed.
create or replace function ${fn("decide_warranty_claim")}(claim_id uuid, next_status text, decision text, approved_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
  v_decision text := nullif(btrim(decide_warranty_claim.decision), '');
begin
  select * into v_row from ${claims} x where x.${c("id")} = decide_warranty_claim.claim_id for update;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  if not ${q.allowed(`v_row.${c("tenant")}`, q.decide)} then
    ${q.forbidden("not allowed to decide warranty claims")}
  end if;
  if not (
    (v_row.${c("status")} = 'submitted' and decide_warranty_claim.next_status in ('approved', 'denied'))
    or (v_row.${c("status")} in ('approved', 'denied') and decide_warranty_claim.next_status = 'closed')
  ) then
    ${q.transition}
  end if;
  if decide_warranty_claim.next_status in ('approved', 'denied') and v_decision is null then
    ${q.invalid("a decision says why the claim was approved or denied")}
  end if;
  if decide_warranty_claim.approved_amount is not null and (
    decide_warranty_claim.next_status <> 'approved'
    or decide_warranty_claim.approved_amount not between 0 and v_row.${c("amount")}
  ) then
    ${q.invalid("an approved amount comes with approved and is at most the claimed amount")}
  end if;
  update ${claims} x set
    ${c("status")} = decide_warranty_claim.next_status,
    ${c("decision")} = case when decide_warranty_claim.next_status in ('approved', 'denied') then v_decision else x.${c("decision")} end,
    ${c("decidedAt")} = case when decide_warranty_claim.next_status in ('approved', 'denied') then now() else x.${c("decidedAt")} end,
    ${c("decidedBy")} = case when decide_warranty_claim.next_status in ('approved', 'denied') then auth.uid() else x.${c("decidedBy")} end,
    ${c("approvedAmount")} = case decide_warranty_claim.next_status
      when 'approved' then coalesce(decide_warranty_claim.approved_amount, x.${c("amount")})
      when 'denied' then 0
      else x.${c("approvedAmount")}
    end,
    ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  if v_row.${c("status")} = 'closed' then
    ${ctx.record({
      type: "warranty_claim.closed",
      payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'title', v_row.${c("title")}, 'assetId', v_row.${c("asset")}, 'status', v_row.${c("status")})`,
      subject: `'warranty-claims/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}`,
      audit: false,
    })}
  else
    ${ctx.record({
      type: "warranty_claim.decided",
      payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'title', v_row.${c("title")}, 'assetId', v_row.${c("asset")}, 'status', v_row.${c("status")}, 'decision', v_row.${c("decision")})`,
      subject: `'warranty-claims/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}`,
      audit: false,
    })}
  end if;
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("decide_warranty_claim")}(uuid, text, text, bigint)`)}
${warrantyLineFunctions(ctx, q)}
${warrantyFeedbackFunctions(ctx, q)}

-- A claim by id. Needs warranty.read.
create or replace function ${fn("get_warranty_claim")}(claim_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
begin
  select * into v_row from ${claims} x where x.${c("id")} = get_warranty_claim.claim_id;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("get_warranty_claim")}(uuid)`)}

-- Claims of an organization, newest first. filters is { status, assetId (each a
-- value or a list of them), sort, direction, facet, count, limit, after,
-- paged, total, totalCap } (ADR 0749).
-- Needs warranty.read.
create or replace function ${fn("list_warranty_claims")}(tenant ${idType}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_warranty_claims.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(list)}
begin
  if not ${q.allowed("list_warranty_claims.tenant", q.read)} then
    ${q.forbidden("not allowed to read warranty claims")}
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'status') = 'array' then v_filters -> 'status' else jsonb_build_array(v_filters -> 'status') end) s
    where s not in (${STATUSES})
  ) then
    ${q.invalid("status is not a warranty status")}
  end if;
  if exists (
    select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'assetId') = 'array' then v_filters -> 'assetId' else jsonb_build_array(v_filters -> 'assetId') end) s
    where s !~ '${UUID}'
  ) then
    ${q.invalid("assetId must be a uuid")}
  end if;
  ${listBody(list)}
end;
$$;
${userGrant(`${fn("list_warranty_claims")}(${idType}, jsonb)`)}
`;
}

const CONTRIBUTES: BlockContributes = {
  approvals: (own) => [
    {
      subject: own.naming.rename("warranty_claim"),
      access: "declared",
      approve: ({ subjectId, comment }) =>
        `perform ${own.fn("decide_warranty_claim")}(${subjectId}::uuid, 'approved', ${comment});`,
      reject: ({ subjectId, comment }) =>
        `perform ${own.fn("decide_warranty_claim")}(${subjectId}::uuid, 'denied', ${comment});`,
    },
  ],
  "state-machine": (own) => {
    const { schema, name } = own.tableName("claims");

    return [
      {
        name: own.naming.rename("warranty_claim"),
        entry: {
          table: `${schema}.${name}`,
          column: own.colName("claims", "status"),
          id: own.colName("claims", "id"),
          idType: "uuid",
          tenant: own.colName("claims", "tenant"),
          initial: "draft",
          transitions: {
            draft: ["submitted"],
            submitted: ["approved", "denied"],
            approved: ["closed"],
            denied: ["closed"],
          },
        },
      },
    ];
  },
};

function contract(): readonly BlockSqlContractFunction[] {
  return [
    ...warrantyExtensionsContract(),
    {
      name: "create_warranty_claim",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "submit_warranty_claim", args: ["uuid"], returns: "jsonb" },
    { name: "get_warranty_claim", args: ["uuid"], returns: "jsonb" },
    {
      name: "decide_warranty_claim",
      args: ["uuid", "text", "text", "bigint"],
      returns: "jsonb",
    },
    {
      name: "set_warranty_claim_lines",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "record_warranty_claim_receipt",
      args: ["uuid", "bigint"],
      returns: "jsonb",
    },
    {
      name: "record_warranty_feedback",
      args: ["uuid", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "credit_warranty_claim",
      args: ["uuid", "bigint", "text"],
      returns: "jsonb",
    },
    {
      name: "list_warranty_credits",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    { name: "list_warranty_claims", args: ["{id}", "jsonb"], returns: "jsonb" },
  ];
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Warranty claims: a supplier or manufacturer, an optional asset, a covered amount and
-- a decision. Status moves draft, submitted, approved or denied, then closed.
${tables(ctx)}
${functions(ctx)}
${warrantyExtensionsSql(ctx)}
${transitionTrigger({
  name: ctx.naming.rename("warranty_claim"),
  table: `${ctx.tableName("claims").schema}.${ctx.tableName("claims").name}`,
  column: ctx.colName("claims", "status"),
  insertCheck: true,
})}`;
}

/** Version 2 lets a claim name no asset, for a part or purchase without one. */
const optionalAssetUpgrade: BlockSqlUpgrade = {
  from: 1,
  description:
    "Makes a warranty claim's asset optional; stored claims keep their asset",
  sql: (ctx) => {
    if (ctx.mode === "custom" || !ctx.hasTable("claims")) {
      return "";
    }

    const claims = `${ctx.tableName("claims").schema}.${ctx.tableName("claims").name}`;
    const asset = ctx.colName("claims", "asset");

    return `alter table if exists ${claims} alter column ${asset} drop not null;`;
  },
};

export const WARRANTY: BlockSqlDefinition = {
  name: "warranty",
  scopes: ["tenant"],
  title: "Warranty",
  description:
    "Warranty claims, for an asset or for a part or purchase without one: the supplier or manufacturer, part and labour lines with serials, the covered and approved amounts, receipts, a status, a decision and attachments on the claim.",
  requires: [
    "memberships",
    "permissions",
    "subjects",
    "state-machine",
    "approvals",
    "attachments",
  ],
  version: 2,
  upgrades: [optionalAssetUpgrade],
  integrates: ["outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  names: NAMES,
  contributes: CONTRIBUTES,
  contract,
  build,
};
