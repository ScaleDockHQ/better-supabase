import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { fail, lockTable, userGrant } from "../shared.ts";
import { WARRANTY_LINE_KINDS } from "./warranty-values.ts";

/** What the line and receipt SQL needs from the warranty block. */
export interface WarrantyLineSql {
  readonly claims: string;
  readonly lines: string;
  readonly c: (column: string) => string;
  readonly l: (column: string) => string;
  readonly read: string;
  readonly write: string;
  readonly decide: string;
  readonly allowed: (tenant: string, permission: string) => string;
  readonly invalid: (message: string) => string;
  readonly forbidden: (message: string) => string;
  readonly missing: string;
  readonly transition: string;
  readonly claim: (row: string) => string;
  /** The feedback and credit tables, with their column helpers. */
  readonly feedback: string;
  readonly credits: string;
  readonly f: (column: string) => string;
  readonly r: (column: string) => string;
}

const KINDS = WARRANTY_LINE_KINDS.map((kind) => `'${kind}'`).join(", ");

/** The claim's lines as a jsonb array, in the order they were given. */
export function linesJson(
  q: Pick<WarrantyLineSql, "lines" | "l">,
  claim: string,
): string {
  return `coalesce((
    select jsonb_agg(jsonb_build_object('id', l.${q.l("id")}, 'kind', l.${q.l("kind")}, 'description', l.${q.l("description")}, 'quantity', l.${q.l("quantity")}::text, 'amount', l.${q.l("amount")}::text, 'serial', l.${q.l("serial")}, 'labourCode', l.${q.l("labourCode")}, 'labourMinutes', l.${q.l("labourMinutes")}) order by l.${q.l("position")}, l.${q.l("id")})
    from ${q.lines} l where l.${q.l("claim")} = ${claim}
  ), '[]'::jsonb)`;
}

/** The lines table: one part or labour item a claim asks the supplier for. */
export function warrantyLinesTable(
  ctx: BlockSqlContext,
  q: WarrantyLineSql,
): string {
  const physical = ctx.tableName("claims").name;

  const index = (suffix: string): string =>
    sqlIdent(`bsb_${physical}_lines_${suffix}`);

  return `
-- One item a claim asks for: a part (with the serial of the part replaced),
-- labour or another cost, in the claim's currency.
create table if not exists ${q.lines} (
  ${q.l("id")} uuid primary key default gen_random_uuid(),
  ${q.l("tenant")} ${ctx.idType} not null,
  ${q.l("claim")} uuid not null,
  ${q.l("position")} integer not null default 0,
  ${q.l("kind")} text not null check (${q.l("kind")} in (${KINDS})),
  ${q.l("description")} text not null check (char_length(${q.l("description")}) between 1 and 500),
  ${q.l("quantity")} numeric not null default 1 check (${q.l("quantity")} > 0),
  ${q.l("amount")} bigint not null check (${q.l("amount")} >= 0),
  ${q.l("serial")} text check (${q.l("serial")} is null or char_length(${q.l("serial")}) between 1 and 120),
  -- A labour line names the manufacturer's labour-time code and the minutes it allows.
  ${q.l("labourCode")} text check (${q.l("labourCode")} is null or char_length(${q.l("labourCode")}) between 1 and 40),
  ${q.l("labourMinutes")} integer check (${q.l("labourMinutes")} is null or ${q.l("labourMinutes")} >= 0),
  check (${q.l("kind")} = 'labour' or (${q.l("labourCode")} is null and ${q.l("labourMinutes")} is null)),
  foreign key (${q.l("tenant")}, ${q.l("claim")}) references ${q.claims} (${q.c("tenant")}, ${q.c("id")}) on delete cascade
);
alter table ${q.lines} add column if not exists ${q.l("labourCode")} text check (${q.l("labourCode")} is null or char_length(${q.l("labourCode")}) between 1 and 40);
alter table ${q.lines} add column if not exists ${q.l("labourMinutes")} integer check (${q.l("labourMinutes")} is null or ${q.l("labourMinutes")} >= 0);
create index if not exists ${index("claim_idx")} on ${q.lines} (${q.l("tenant")}, ${q.l("claim")}, ${q.l("position")});
create index if not exists ${index("serial_idx")} on ${q.lines} (${q.l("tenant")}, ${q.l("serial")}) where ${q.l("serial")} is not null;
${lockTable(q.lines, { read: true })}
${renderPolicy(
  makePolicy({
    table: q.lines,
    name: index("read"),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(q.l("tenant"), q.read),
  }),
  { target: q.lines },
)}`;
}

/** Writes lines from a jsonb array; the caller has locked the claim. */
export function insertLines(
  q: WarrantyLineSql,
  claim: string,
  tenant: string,
  src: string,
): string {
  return `if jsonb_typeof(${src}) is distinct from 'array' then
    ${q.invalid("lines is a list")}
  end if;
  delete from ${q.lines} l where l.${q.l("claim")} = ${claim};
  begin
    insert into ${q.lines} (${q.l("tenant")}, ${q.l("claim")}, ${q.l("position")}, ${q.l("kind")}, ${q.l("description")}, ${q.l("quantity")}, ${q.l("amount")}, ${q.l("serial")}, ${q.l("labourCode")}, ${q.l("labourMinutes")})
    select ${tenant}, ${claim}, e.ordinality::integer, e.value ->> 'kind', btrim(e.value ->> 'description'),
      coalesce((e.value ->> 'quantity')::numeric, 1), (e.value ->> 'amount')::bigint, nullif(btrim(e.value ->> 'serial'), ''),
      nullif(btrim(e.value ->> 'labourCode'), ''), (e.value ->> 'labourMinutes')::integer
    from jsonb_array_elements(${src}) with ordinality e;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range then
    ${q.invalid(`a line has a kind (${WARRANTY_LINE_KINDS.join(", ")}), a description of 1 to 500 characters, a quantity above 0 and an amount in minor units; only a labour line has a labourCode and labourMinutes`)}
  end;`;
}

/**
 * `set_warranty_claim_lines`, which replaces a draft claim's lines, and
 * `record_warranty_claim_receipt`, which books money the supplier paid out.
 */
export function warrantyLineFunctions(
  ctx: BlockSqlContext,
  q: WarrantyLineSql,
): string {
  const { c, claims } = q;
  const fn = (name: string): string => ctx.fn(name);

  return `
-- Replaces a draft claim's lines; amount becomes their total. Needs
-- warranty.write.
create or replace function ${fn("set_warranty_claim_lines")}(claim_id uuid, lines jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
begin
  select * into v_row from ${claims} x where x.${c("id")} = set_warranty_claim_lines.claim_id for update;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  if not ${q.allowed(`v_row.${c("tenant")}`, q.write)} then
    ${q.forbidden("not allowed to write warranty claims")}
  end if;
  if v_row.${c("status")} is distinct from 'draft' then
    ${q.transition}
  end if;
  ${insertLines(q, `v_row.${c("id")}`, `v_row.${c("tenant")}`, "set_warranty_claim_lines.lines")}
  update ${claims} x set
    ${c("amount")} = coalesce((select sum(l.${q.l("amount")}) from ${q.lines} l where l.${q.l("claim")} = v_row.${c("id")}), 0),
    ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("set_warranty_claim_lines")}(uuid, jsonb)`)}

-- Books an amount the supplier paid or credited on an approved claim. The
-- total received can't pass the approved amount. Needs warranty.decide.
create or replace function ${fn("record_warranty_claim_receipt")}(claim_id uuid, amount bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${claims};
begin
  select * into v_row from ${claims} x where x.${c("id")} = record_warranty_claim_receipt.claim_id for update;
  if not found or not ${q.allowed(`v_row.${c("tenant")}`, q.read)} then
    ${q.missing}
  end if;
  if not ${q.allowed(`v_row.${c("tenant")}`, q.decide)} then
    ${q.forbidden("not allowed to decide warranty claims")}
  end if;
  if v_row.${c("status")} not in ('approved', 'closed') or v_row.${c("approvedAmount")} is null then
    ${q.transition}
  end if;
  if record_warranty_claim_receipt.amount is null or record_warranty_claim_receipt.amount <= 0
      or v_row.${c("receivedAmount")} + record_warranty_claim_receipt.amount > v_row.${c("approvedAmount")} then
    ${fail("WARRANTY_RECEIPT_INVALID", "a receipt is above 0 and the total stays within the approved amount", "22023")}
  end if;
  update ${claims} x set
    ${c("receivedAmount")} = x.${c("receivedAmount")} + record_warranty_claim_receipt.amount,
    ${c("updatedAt")} = now()
  where x.${c("id")} = v_row.${c("id")}
  returning * into v_row;
  ${ctx.record({
    type: "warranty_claim.received",
    payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'title', v_row.${c("title")}, 'assetId', v_row.${c("asset")}, 'status', v_row.${c("status")}, 'amount', record_warranty_claim_receipt.amount::text, 'receivedAmount', v_row.${c("receivedAmount")}::text)`,
    subject: `'warranty-claims/' || v_row.${c("id")}::text`,
    tenant: `v_row.${c("tenant")}`,
    audit: false,
  })}
  return ${q.claim("v_row")};
end;
$$;
${userGrant(`${fn("record_warranty_claim_receipt")}(uuid, bigint)`)}
`;
}
