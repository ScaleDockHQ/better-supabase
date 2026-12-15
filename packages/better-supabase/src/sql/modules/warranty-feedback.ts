import type { BlockSqlContext } from "../context.ts";
import type { WarrantyLineSql } from "./warranty-lines.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, lockTable, userGrant } from "../shared.ts";
import { WARRANTY_FEEDBACK_STATUSES } from "./warranty-values.ts";

const STATUSES = WARRANTY_FEEDBACK_STATUSES.map((status) => `'${status}'`).join(
  ", ",
);

/** The money credited back onto the claim's source record, minor units. */
export function creditedTotal(
  q: Pick<WarrantyLineSql, "credits" | "r">,
  claim: string,
): string {
  return `coalesce((select sum(k.${q.r("amount")}) from ${q.credits} k where k.${q.r("claim")} = ${claim}), 0)`;
}

/** The manufacturer's feedback on a claim as a jsonb array, oldest first. */
export function feedbackJson(
  q: Pick<WarrantyLineSql, "feedback" | "f">,
  claim: string,
): string {
  return `coalesce((
    select jsonb_agg(jsonb_build_object('id', b.${q.f("id")}, 'status', b.${q.f("status")}, 'message', b.${q.f("message")}, 'reference', b.${q.f("reference")}, 'recordedBy', b.${q.f("recordedBy")}, 'createdAt', b.${q.f("createdAt")}) order by b.${q.f("createdAt")}, b.${q.f("id")})
    from ${q.feedback} b where b.${q.f("claim")} = ${claim}
  ), '[]'::jsonb)`;
}

/**
 * The feedback table, one row per message the manufacturer sent back on a
 * claim, and the credits table, one row per amount booked back onto the work
 * order the claim came from.
 */
export function warrantyFeedbackTables(
  ctx: BlockSqlContext,
  q: WarrantyLineSql,
): string {
  const physical = ctx.tableName("claims").name;

  const index = (suffix: string): string =>
    sqlIdent(`bsb_${physical}_${suffix}`);

  const policy = (table: string, name: string, tenant: string): string =>
    renderPolicy(
      makePolicy({
        table,
        name: index(name),
        command: "select",
        roles: ["authenticated"],
        using: ctx.scope.check(tenant, q.read),
      }),
      { target: table },
    );

  return `
-- What the manufacturer reported back on a submitted claim.
create table if not exists ${q.feedback} (
  ${q.f("id")} uuid primary key default gen_random_uuid(),
  ${q.f("tenant")} ${ctx.idType} not null,
  ${q.f("claim")} uuid not null,
  ${q.f("status")} text not null check (${q.f("status")} in (${STATUSES})),
  ${q.f("message")} text check (${q.f("message")} is null or char_length(${q.f("message")}) between 1 and 2000),
  ${q.f("reference")} text check (${q.f("reference")} is null or char_length(${q.f("reference")}) between 1 and 120),
  ${q.f("recordedBy")} uuid,
  ${q.f("createdAt")} timestamptz not null default now(),
  foreign key (${q.f("tenant")}, ${q.f("claim")}) references ${q.claims} (${q.c("tenant")}, ${q.c("id")}) on delete cascade
);
create index if not exists ${index("feedback_claim_idx")} on ${q.feedback} (${q.f("tenant")}, ${q.f("claim")}, ${q.f("createdAt")});
${lockTable(q.feedback, { read: true })}
${policy(q.feedback, "feedback_read", q.f("tenant"))}

-- An amount the manufacturer paid, credited back onto the record the claim
-- came from, such as the work order that carried the repair.
create table if not exists ${q.credits} (
  ${q.r("id")} uuid primary key default gen_random_uuid(),
  ${q.r("tenant")} ${ctx.idType} not null,
  ${q.r("claim")} uuid not null,
  ${q.r("sourceType")} text not null check (${q.r("sourceType")} ~ '^[a-z][a-z0-9_]{0,62}$'),
  ${q.r("sourceId")} text not null,
  ${q.r("amount")} bigint not null check (${q.r("amount")} > 0),
  ${q.r("currency")} text not null check (${q.r("currency")} ~ '^[A-Z]{3}$'),
  ${q.r("note")} text check (${q.r("note")} is null or char_length(${q.r("note")}) between 1 and 500),
  ${q.r("createdBy")} uuid,
  ${q.r("createdAt")} timestamptz not null default now(),
  foreign key (${q.r("tenant")}, ${q.r("claim")}) references ${q.claims} (${q.c("tenant")}, ${q.c("id")}) on delete cascade
);
create index if not exists ${index("credits_claim_idx")} on ${q.credits} (${q.r("tenant")}, ${q.r("claim")});
create index if not exists ${index("credits_source_idx")} on ${q.credits} (${q.r("tenant")}, ${q.r("sourceType")}, ${q.r("sourceId")});
${lockTable(q.credits, { read: true })}
${policy(q.credits, "credits_read", q.r("tenant"))}`;
}

/**
 * `record_warranty_feedback`, `credit_warranty_claim` and
 * `list_warranty_credits`.
 */
export function warrantyFeedbackFunctions(
  ctx: BlockSqlContext,
  q: WarrantyLineSql,
): string {
  const { c, claims } = q;
  const fn = (name: string): string => ctx.fn(name);

  const record = (type: string, extra: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'title', v_row.${c("title")}, 'assetId', v_row.${c("asset")}, 'status', v_row.${c("status")}${extra})`,
      subject: `'warranty-claims/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}`,
      audit: false,
    });

  return `
-- Files what the manufacturer reported back on a submitted claim: status is
-- one of ${WARRANTY_FEEDBACK_STATUSES.join(", ")}. A reference, such as
-- the manufacturer's claim number, replaces the claim's. Needs warranty.decide.
create or replace function ${fn("record_warranty_feedback")}(claim_id uuid, status text, message text default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
  v_message text := nullif(btrim(record_warranty_feedback.message), '');
  v_reference text := nullif(btrim(record_warranty_feedback.reference), '');
begin
  select * into v_row from ${claims} x where x.${c("id")} = record_warranty_feedback.claim_id for update;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  if not ${q.allowed(`v_row.${c("tenant")}`, q.decide)} then
    ${q.forbidden("not allowed to decide warranty claims")}
  end if;
  if v_row.${c("status")} = 'draft' then
    ${q.transition}
  end if;
  if record_warranty_feedback.status is null or record_warranty_feedback.status not in (${STATUSES}) then
    ${q.invalid(`feedback status is one of ${WARRANTY_FEEDBACK_STATUSES.join(", ")}`)}
  end if;
  begin
    insert into ${q.feedback} (${q.f("tenant")}, ${q.f("claim")}, ${q.f("status")}, ${q.f("message")}, ${q.f("reference")}, ${q.f("recordedBy")}, ${q.f("createdAt")})
    values (v_row.${c("tenant")}, v_row.${c("id")}, record_warranty_feedback.status, v_message, v_reference, auth.uid(), clock_timestamp());
    update ${claims} x set ${c("reference")} = coalesce(v_reference, x.${c("reference")}), ${c("updatedAt")} = now()
    where x.${c("id")} = v_row.${c("id")}
    returning * into v_row;
  exception when check_violation then
    ${q.invalid("a message is 1 to 2000 characters and a reference 1 to 120")}
  end;
  ${record("warranty_claim.feedback_added", `, 'feedbackStatus', record_warranty_feedback.status`)}
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("record_warranty_feedback")}(uuid, text, text, text)`)}

-- Books an amount back onto the record the claim came from, such as its work
-- order. The claim needs a source, and the credits can't pass what the
-- manufacturer paid. Needs warranty.decide.
create or replace function ${fn("credit_warranty_claim")}(claim_id uuid, amount bigint, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
  v_note text := nullif(btrim(credit_warranty_claim.note), '');
begin
  select * into v_row from ${claims} x where x.${c("id")} = credit_warranty_claim.claim_id for update;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  if not ${q.allowed(`v_row.${c("tenant")}`, q.decide)} then
    ${q.forbidden("not allowed to decide warranty claims")}
  end if;
  if v_row.${c("sourceId")} is null then
    ${q.invalid("a credit goes back onto the record the claim came from; the claim has no source")}
  end if;
  if credit_warranty_claim.amount is null or credit_warranty_claim.amount <= 0
      or ${creditedTotal(q, `v_row.${c("id")}`)} + credit_warranty_claim.amount > v_row.${c("receivedAmount")} then
    ${fail("WARRANTY_CREDIT_INVALID", "a credit is above 0 and the credits stay within what the manufacturer paid", "22023")}
  end if;
  begin
    insert into ${q.credits} (${q.r("tenant")}, ${q.r("claim")}, ${q.r("sourceType")}, ${q.r("sourceId")}, ${q.r("amount")}, ${q.r("currency")}, ${q.r("note")}, ${q.r("createdBy")})
    values (v_row.${c("tenant")}, v_row.${c("id")}, v_row.${c("sourceType")}, v_row.${c("sourceId")}, credit_warranty_claim.amount, v_row.${c("currency")}, v_note, auth.uid());
  exception when check_violation then
    ${q.invalid("a note is 1 to 500 characters")}
  end;
  ${record("warranty_claim.credited", `, 'amount', credit_warranty_claim.amount::text, 'creditedAmount', ${creditedTotal(q, `v_row.${c("id")}`)}::text, 'sourceType', v_row.${c("sourceType")}, 'sourceId', v_row.${c("sourceId")}`)}
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("credit_warranty_claim")}(uuid, bigint, text)`)}

-- The credits booked back onto one record, such as a work order, oldest
-- first. Needs warranty.read.
create or replace function ${fn("list_warranty_credits")}(tenant ${ctx.idType}, source_type text, source_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not ${q.allowed("list_warranty_credits.tenant", q.read)} then
    ${q.forbidden("not allowed to read warranty claims")}
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k.${q.r("id")}, 'claimId', k.${q.r("claim")}, 'sourceType', k.${q.r("sourceType")}, 'sourceId', k.${q.r("sourceId")}, 'amount', k.${q.r("amount")}::text, 'currency', k.${q.r("currency")}, 'note', k.${q.r("note")}, 'createdAt', k.${q.r("createdAt")}) order by k.${q.r("createdAt")}, k.${q.r("id")})
    from ${q.credits} k
    where k.${q.r("tenant")} = list_warranty_credits.tenant and k.${q.r("sourceType")} = list_warranty_credits.source_type and k.${q.r("sourceId")} = list_warranty_credits.source_id
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_warranty_credits")}(${ctx.idType}, text, text)`)}
`;
}
