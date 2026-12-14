import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { guestOr } from "../guest-sql.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { conflict, fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { subjectTenant } from "../subject-check-sql.ts";
import { subjectsOption } from "../subjects.ts";
import { lockModuleTable } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";
import { entryEnded, entryLive, entrySubjects } from "./time-entries-owner.ts";

/** Where a customer's approval of hours is. */
const APPROVAL_STATUSES = ["pending", "approved", "rejected"] as const;

const list = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

/**
 * The SQL that keeps entries out of the unbilled list while their approval is
 * pending or rejected, and, when the scope asks, until it is approved. `scope`
 * is a `jsonb` expression and `x` the entry alias of the unbilled query.
 */
export function hoursApprovalGate(
  ctx: BlockSqlContext,
  scope: string,
  entry: string,
): string {
  const approvals = ctx.table("hoursApprovals");
  const links = ctx.table("hoursApprovalEntries");
  const a = (column: string): string => ctx.col("hoursApprovals", column);
  const l = (column: string): string => ctx.col("hoursApprovalEntries", column);

  return `and (select coalesce(bool_and(h.${a("status")} = 'approved'), not coalesce((${scope} ->> 'requireApproval')::boolean, false))
        from ${links} k join ${approvals} h on h.${a("id")} = k.${l("approval")} where k.${l("entry")} = ${entry})`;
}

/** The tables of hours cards and customer approvals of hours. */
export function hoursTablesSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const time = ctx.of("time-entries");
  const cards = ctx.table("hoursCards");
  const debits = ctx.table("hoursDebits");
  const approvals = ctx.table("hoursApprovals");
  const links = ctx.table("hoursApprovalEntries");
  const k = (column: string): string => ctx.col("hoursCards", column);
  const d = (column: string): string => ctx.col("hoursDebits", column);
  const a = (column: string): string => ctx.col("hoursApprovals", column);
  const l = (column: string): string => ctx.col("hoursApprovalEntries", column);
  const read = ctx.permission("read", moduleOperations("billable-time").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  // A customer's guest reads the approvals of their own party.
  const approvalRead = `drop policy if exists ${index("hoursApprovals", "read")} on ${approvals};
${renderPolicy(makePolicy({ table: approvals, name: index("hoursApprovals", "read"), command: "select", roles: ["authenticated"], using: guestOr(ctx.scope.check(a("tenant"), read), [ctx.scope.guestParty(a("tenant"), a("subjectType"), a("subjectId"))]) }), { target: approvals })}`;

  return `
-- A prepaid hours card (strippenkaart): hours a customer bought, debited per
-- time entry. The balance is the hours bought less the debits.
create table if not exists ${cards} (
  ${k("id")} uuid primary key default gen_random_uuid(),
  ${k("tenant")} ${ctx.idType} not null,
  ${k("subjectType")} text,
  ${k("subjectId")} text,
  ${k("name")} text not null default 'Hours card' check (length(${k("name")}) between 1 and 200),
  ${k("hours")} numeric(12, 2) not null check (${k("hours")} > 0),
  ${k("expiresOn")} date,
  ${k("closedAt")} timestamptz,
  ${k("createdBy")} uuid,
  ${k("createdAt")} timestamptz not null default now(),
  check ((${k("subjectType")} is null) = (${k("subjectId")} is null))
);
create index if not exists ${index("hoursCards", "tenant_idx")} on ${cards} (${k("tenant")}, ${k("subjectType")}, ${k("subjectId")});
${lockModuleTable(ctx, "hoursCards", { read: true })}
${readPolicy("hoursCards", cards, k("tenant"))}

-- One debit per time entry: the seconds the entry took off the card.
create table if not exists ${debits} (
  ${d("entry")} uuid primary key references ${time.table("entries")} (${time.col("entries", "id")}) on delete restrict,
  ${d("tenant")} ${ctx.idType} not null,
  ${d("card")} uuid not null references ${cards} (${k("id")}) on delete restrict,
  ${d("seconds")} bigint not null check (${d("seconds")} >= 0),
  ${d("createdAt")} timestamptz not null default now()
);
create index if not exists ${index("hoursDebits", "card_idx")} on ${debits} (${d("card")});
${lockModuleTable(ctx, "hoursDebits", { read: true })}
${readPolicy("hoursDebits", debits, d("tenant"))}

-- A request for a customer to approve hours before they are invoiced.
create table if not exists ${approvals} (
  ${a("id")} uuid primary key default gen_random_uuid(),
  ${a("tenant")} ${ctx.idType} not null,
  ${a("subjectType")} text,
  ${a("subjectId")} text,
  ${a("status")} text not null default 'pending' check (${a("status")} in (${list(APPROVAL_STATUSES)})),
  ${a("note")} text,
  ${a("requestedBy")} uuid,
  ${a("requestedAt")} timestamptz not null default now(),
  ${a("decidedBy")} uuid,
  ${a("decidedAt")} timestamptz,
  ${a("decisionNote")} text,
  check ((${a("subjectType")} is null) = (${a("subjectId")} is null)),
  check ((${a("status")} = 'pending') = (${a("decidedAt")} is null))
);
create index if not exists ${index("hoursApprovals", "tenant_idx")} on ${approvals} (${a("tenant")}, ${a("status")}, ${a("requestedAt")} desc);
${lockModuleTable(ctx, "hoursApprovals", { read: true })}
${approvalRead}

-- The entries an approval covers. An entry sits in one approval at a time.
create table if not exists ${links} (
  ${l("entry")} uuid primary key references ${time.table("entries")} (${time.col("entries", "id")}) on delete restrict,
  ${l("tenant")} ${ctx.idType} not null,
  ${l("approval")} uuid not null references ${approvals} (${a("id")}) on delete cascade,
  ${l("seconds")} bigint not null check (${l("seconds")} >= 0)
);
create index if not exists ${index("hoursApprovalEntries", "approval_idx")} on ${links} (${l("approval")});
${lockModuleTable(ctx, "hoursApprovalEntries", { read: true })}
${readPolicy("hoursApprovalEntries", links, l("tenant"))}
`;
}

/** The functions of hours cards and customer approvals of hours. */
export function hoursFunctionsSql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const time = ctx.of("time-entries");
  const entries = time.table("entries");
  const e = (column: string): string => time.col("entries", column);
  const cards = ctx.table("hoursCards");
  const debits = ctx.table("hoursDebits");
  const approvals = ctx.table("hoursApprovals");
  const links = ctx.table("hoursApprovalEntries");
  const billed = ctx.table("billed");
  const k = (column: string): string => ctx.col("hoursCards", column);
  const d = (column: string): string => ctx.col("hoursDebits", column);
  const a = (column: string): string => ctx.col("hoursApprovals", column);
  const l = (column: string): string => ctx.col("hoursApprovalEntries", column);
  const fn = (name: string): string => ctx.fn(name);
  const ops = moduleOperations("billable-time");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  const invoice = ctx.permission("invoice", ops.invoice);
  const approve = ctx.permission("approve", ops.approve);
  const { rowSubject } = entrySubjects(time, subjectsOption(time, ["column"]));

  const seconds = (row: string): string =>
    `round(extract(epoch from ${entryEnded(time, row)} - ${row}.${e("startedAt")}))::bigint`;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const ids = (value: string): string =>
    `(select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(${value}) x)`;

  const subjectCheck = (
    type: string,
    id: string,
    tenant: string,
    code: string,
  ): string => `if ${type} is not null and not coalesce(${subjectTenant(ctx, type, id)} = (${tenant})::text and ${ctx.of("subjects").fn("can_subject")}(${type}, ${id}, 'read'), false) then
    ${fail(code, "the record is unknown or not in this organization", "22023")}
  end if;`;

  // The card with the hours it has left.
  const cardJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${k("id")}, 'organizationId', ${row}.${k("tenant")}, 'subjectType', ${row}.${k("subjectType")}, 'subjectId', ${row}.${k("subjectId")}, 'name', ${row}.${k("name")}, 'hours', ${row}.${k("hours")}::text, 'usedSeconds', coalesce((select sum(y.${d("seconds")}) from ${debits} y where y.${d("card")} = ${row}.${k("id")}), 0)::text, 'balanceSeconds', (round(${row}.${k("hours")} * 3600) - coalesce((select sum(y.${d("seconds")}) from ${debits} y where y.${d("card")} = ${row}.${k("id")}), 0))::bigint::text, 'expiresOn', ${row}.${k("expiresOn")}, 'closedAt', ${row}.${k("closedAt")}, 'createdBy', ${row}.${k("createdBy")}, 'createdAt', ${row}.${k("createdAt")})`;

  const approvalJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${a("id")}, 'organizationId', ${row}.${a("tenant")}, 'subjectType', ${row}.${a("subjectType")}, 'subjectId', ${row}.${a("subjectId")}, 'status', ${row}.${a("status")}, 'note', ${row}.${a("note")}, 'requestedBy', ${row}.${a("requestedBy")}, 'requestedAt', ${row}.${a("requestedAt")}, 'decidedBy', ${row}.${a("decidedBy")}, 'decidedAt', ${row}.${a("decidedAt")}, 'decisionNote', ${row}.${a("decisionNote")}, 'entryIds', coalesce((select jsonb_agg(z.${l("entry")} order by z.${l("entry")}) from ${links} z where z.${l("approval")} = ${row}.${a("id")}), '[]'::jsonb), 'seconds', coalesce((select sum(z.${l("seconds")}) from ${links} z where z.${l("approval")} = ${row}.${a("id")}), 0)::text)`;

  const cardRecord = (type: string, row: string, entryCount: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${k("tenant")}, 'cardId', ${row}.${k("id")}, 'entries', ${entryCount})`,
      subject: `'hours-cards/' || ${row}.${k("id")}::text`,
      tenant: `${row}.${k("tenant")}::text`,
      audit: {
        category: "billing",
        targetType: "hours_card",
        recordId: `${row}.${k("id")}::text`,
        summary:
          type === "hours_card.debited"
            ? "'debited an hours card'"
            : "'credited an hours card'",
      },
    });

  const approvalRecord = (type: string, row: string, summary: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${a("tenant")}, 'approvalId', ${row}.${a("id")}, 'subjectType', ${row}.${a("subjectType")}, 'subjectId', ${row}.${a("subjectId")})`,
      subject: `'hours-approvals/' || ${row}.${a("id")}::text`,
      tenant: `${row}.${a("tenant")}::text`,
      audit: {
        category: "billing",
        targetType: "hours_approval",
        recordId: `${row}.${a("id")}::text`,
        summary,
      },
    });

  return `
-- Sells a prepaid hours card: attrs is { hours, name, subjectType, subjectId,
-- expiresOn }. Needs billable_time.manage.
create or replace function ${fn("create_hours_card")}(tenant ${ctx.idType}, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(create_hours_card.attrs, '{}'::jsonb);
  v_type text := v_a ->> 'subjectType';
  v_id text := v_a ->> 'subjectId';
  v_row ${cards}%rowtype;
begin
  if not ${can("create_hours_card.tenant", manage)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to sell hours cards")}
  end if;
  ${subjectCheck("v_type", "v_id", "create_hours_card.tenant", "TIME_HOURS_CARD_SUBJECT_INVALID")}
  begin
    insert into ${cards} (${k("tenant")}, ${k("subjectType")}, ${k("subjectId")}, ${k("name")}, ${k("hours")}, ${k("expiresOn")}, ${k("createdBy")})
    values (create_hours_card.tenant, v_type, v_id, coalesce(v_a ->> 'name', 'Hours card'), (v_a ->> 'hours')::numeric, (v_a ->> 'expiresOn')::date, auth.uid())
    returning * into v_row;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    ${fail("TIME_HOURS_CARD_INVALID", "an hours card needs hours above zero, a name up to 200 characters and a record with both its type and id", "22023")}
  end;
  return ${cardJson("v_row")};
end;
$$;
${userGrant(`${fn("create_hours_card")}(${ctx.idType}, jsonb)`)}

-- The hours cards of an organization, newest first, with their balances. A
-- record narrows them; open_only leaves out closed and expired cards. Needs
-- billable_time.read.
create or replace function ${fn("list_hours_cards")}(tenant ${ctx.idType}, subject_type text default null, subject_id text default null, open_only boolean default false, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${can("list_hours_cards.tenant", read)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to read hours cards")}
  end if;
  return (
    select coalesce(jsonb_agg(${cardJson("q")} order by q.${k("createdAt")} desc, q.${k("id")}), '[]'::jsonb)
    from (
      select * from ${cards} x
      where x.${k("tenant")} = list_hours_cards.tenant
        and (list_hours_cards.subject_type is null or (x.${k("subjectType")} = list_hours_cards.subject_type and x.${k("subjectId")} = list_hours_cards.subject_id))
        and (not coalesce(list_hours_cards.open_only, false) or (x.${k("closedAt")} is null and (x.${k("expiresOn")} is null or x.${k("expiresOn")} >= current_date)))
      order by x.${k("createdAt")} desc, x.${k("id")}
      limit least(greatest(coalesce(list_hours_cards.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
${userGrant(`${fn("list_hours_cards")}(${ctx.idType}, text, text, boolean, integer)`)}

-- Closes a card: it takes no more debits. Needs billable_time.manage.
create or replace function ${fn("close_hours_card")}(card_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${cards}%rowtype;
begin
  select * into v_row from ${cards} x where x.${k("id")} = close_hours_card.card_id;
  if not found or not ${can(`v_row.${k("tenant")}`, manage)} then
    ${fail("TIME_HOURS_CARD_NOT_FOUND", "no such hours card you can change", "P0002")}
  end if;
  update ${cards} x set ${k("closedAt")} = coalesce(x.${k("closedAt")}, now()) where x.${k("id")} = v_row.${k("id")} returning * into v_row;
  return ${cardJson("v_row")};
end;
$$;
${userGrant(`${fn("close_hours_card")}(uuid)`)}

-- Debits the time entries from a card, once each. The entries must be finished,
-- billable and unbilled, and for a card of one record they must be on it. The
-- card must be open, unexpired and hold the hours. Needs billable_time.manage.
create or replace function ${fn("debit_hours_card")}(card_id uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${cards}%rowtype;
  v_ids uuid[] := ${ids("debit_hours_card.entry_ids")};
  v_found integer;
  v_seconds bigint;
  v_balance bigint;
begin
  select * into v_row from ${cards} x where x.${k("id")} = debit_hours_card.card_id for update;
  if not found or not ${can(`v_row.${k("tenant")}`, manage)} then
    ${fail("TIME_HOURS_CARD_NOT_FOUND", "no such hours card you can change", "P0002")}
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    ${fail("TIME_HOURS_CARD_INVALID", "name the time entries to debit", "22023")}
  end if;
  if v_row.${k("closedAt")} is not null or (v_row.${k("expiresOn")} is not null and v_row.${k("expiresOn")} < current_date) then
    ${conflict("TIME_HOURS_CARD_CLOSED", "the hours card is closed or expired")}
  end if;
  select count(*), coalesce(sum(${seconds("x")}), 0) into v_found, v_seconds
  from ${entries} x
  where x.${e("id")} = any(v_ids) and x.${e("tenant")} = v_row.${k("tenant")}
    and x.${e("billable")} and ${entryEnded(time, "x")} is not null and ${entryLive(time, "x")}
    and (v_row.${k("subjectType")} is null or (${rowSubject("x").type} = v_row.${k("subjectType")} and ${rowSubject("x").id} = v_row.${k("subjectId")}))
    and not exists (select 1 from ${debits} y where y.${d("entry")} = x.${e("id")})
    and not exists (select 1 from ${billed} y where y.${ctx.col("billed", "entry")} = x.${e("id")});
  if v_found <> cardinality(v_ids) then
    ${conflict("TIME_HOURS_CARD_ENTRY_STATE", "some entries are unknown, not billable, on another record, already debited or already billed")}
  end if;
  v_balance := round(v_row.${k("hours")} * 3600)::bigint - coalesce((select sum(y.${d("seconds")}) from ${debits} y where y.${d("card")} = v_row.${k("id")}), 0);
  if v_seconds > v_balance then
    ${conflict("TIME_HOURS_CARD_EXHAUSTED", "the hours card does not hold that many hours")}
  end if;
  insert into ${debits} (${d("entry")}, ${d("tenant")}, ${d("card")}, ${d("seconds")})
  select x.${e("id")}, v_row.${k("tenant")}, v_row.${k("id")}, ${seconds("x")} from ${entries} x where x.${e("id")} = any(v_ids);
  ${cardRecord("hours_card.debited", "v_row", "cardinality(v_ids)")}
  return ${cardJson("v_row")};
end;
$$;
${userGrant(`${fn("debit_hours_card")}(uuid, jsonb)`)}

-- Gives the hours of debited entries back to their cards, for a correction.
-- Returns the cards. Needs billable_time.manage.
create or replace function ${fn("credit_hours_card")}(tenant ${ctx.idType}, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := ${ids("credit_hours_card.entry_ids")};
  v_card uuid;
  v_row ${cards}%rowtype;
  v_out jsonb := '[]'::jsonb;
  v_count integer;
begin
  if not ${can("credit_hours_card.tenant", manage)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to change hours cards")}
  end if;
  for v_card in
    select distinct y.${d("card")} from ${debits} y where y.${d("entry")} = any(v_ids) and y.${d("tenant")} = credit_hours_card.tenant
  loop
    with gone as (
      delete from ${debits} y where y.${d("card")} = v_card and y.${d("entry")} = any(v_ids) returning y.${d("entry")})
    select count(*) into v_count from gone;
    select * into v_row from ${cards} x where x.${k("id")} = v_card;
    ${cardRecord("hours_card.credited", "v_row", "v_count")}
    v_out := v_out || ${cardJson("v_row")};
  end loop;
  return v_out;
end;
$$;
${userGrant(`${fn("credit_hours_card")}(${ctx.idType}, jsonb)`)}

-- Asks a customer to approve hours: attrs is { entryIds, subjectType, subjectId,
-- note }. The entries stay out of invoice_from_time until the customer approves.
-- Entries of a rejected approval move to the new one. Needs billable_time.invoice.
create or replace function ${fn("request_hours_approval")}(tenant ${ctx.idType}, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_a jsonb := coalesce(request_hours_approval.attrs, '{}'::jsonb);
  v_ids uuid[] := ${ids("(v_a -> 'entryIds')")};
  v_type text := v_a ->> 'subjectType';
  v_id text := v_a ->> 'subjectId';
  v_row ${approvals}%rowtype;
  v_found integer;
begin
  if not ${can("request_hours_approval.tenant", invoice)} then
    ${fail("BILLABLE_TIME_FORBIDDEN", "not allowed to ask for approval of hours")}
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    ${fail("TIME_HOURS_APPROVAL_INVALID", "name the time entries to send", "22023")}
  end if;
  ${subjectCheck("v_type", "v_id", "request_hours_approval.tenant", "TIME_HOURS_APPROVAL_SUBJECT_INVALID")}
  select count(*) into v_found
  from ${entries} x
  where x.${e("id")} = any(v_ids) and x.${e("tenant")} = request_hours_approval.tenant
    and x.${e("billable")} and ${entryEnded(time, "x")} is not null and ${entryLive(time, "x")}
    and not exists (select 1 from ${billed} y where y.${ctx.col("billed", "entry")} = x.${e("id")})
    and not exists (
      select 1 from ${links} z join ${approvals} h on h.${a("id")} = z.${l("approval")}
      where z.${l("entry")} = x.${e("id")} and h.${a("status")} <> 'rejected');
  if v_found <> cardinality(v_ids) then
    ${conflict("TIME_HOURS_APPROVAL_ENTRY_STATE", "some entries are unknown, not billable, already billed or already sent for approval")}
  end if;
  delete from ${links} z where z.${l("entry")} = any(v_ids);
  insert into ${approvals} (${a("tenant")}, ${a("subjectType")}, ${a("subjectId")}, ${a("note")}, ${a("requestedBy")})
  values (request_hours_approval.tenant, v_type, v_id, v_a ->> 'note', auth.uid())
  returning * into v_row;
  insert into ${links} (${l("entry")}, ${l("tenant")}, ${l("approval")}, ${l("seconds")})
  select x.${e("id")}, v_row.${a("tenant")}, v_row.${a("id")}, ${seconds("x")} from ${entries} x where x.${e("id")} = any(v_ids);
  ${approvalRecord("hours_approval.requested", "v_row", "'asked a customer to approve hours'")}
  return ${approvalJson("v_row")};
end;
$$;
${userGrant(`${fn("request_hours_approval")}(${ctx.idType}, jsonb)`)}

-- The customer's answer to an approval: decision is approved or rejected. A
-- member needs billable_time.approve; a guest who represents the approval's
-- record can answer for it. Answers once.
create or replace function ${fn("decide_hours_approval")}(approval_id uuid, decision text, note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${approvals}%rowtype;
begin
  if decide_hours_approval.decision is null or decide_hours_approval.decision not in ('approved', 'rejected') then
    ${fail("TIME_HOURS_APPROVAL_INVALID", "decision is approved or rejected", "22023")}
  end if;
  select * into v_row from ${approvals} x where x.${a("id")} = decide_hours_approval.approval_id for update;
  if not found or not (${can(`v_row.${a("tenant")}`, approve)}${ctx.scope.guestParty(`v_row.${a("tenant")}`, `v_row.${a("subjectType")}`, `v_row.${a("subjectId")}`) === "false" ? "" : ` or ${ctx.scope.guestParty(`v_row.${a("tenant")}`, `v_row.${a("subjectType")}`, `v_row.${a("subjectId")}`)}`}) then
    ${fail("TIME_HOURS_APPROVAL_NOT_FOUND", "no such approval you can answer", "P0002")}
  end if;
  if v_row.${a("status")} <> 'pending' then
    ${conflict("TIME_HOURS_APPROVAL_DECIDED", "the approval was already answered")}
  end if;
  update ${approvals} x set ${a("status")} = decide_hours_approval.decision, ${a("decidedBy")} = auth.uid(), ${a("decidedAt")} = now(), ${a("decisionNote")} = decide_hours_approval.note
  where x.${a("id")} = v_row.${a("id")} returning * into v_row;
  if v_row.${a("status")} = 'approved' then
    ${approvalRecord("hours_approval.approved", "v_row", "'approved hours'")}
  else
    ${approvalRecord("hours_approval.rejected", "v_row", "'rejected hours'")}
  end if;
  return ${approvalJson("v_row")};
end;
$$;
${userGrant(`${fn("decide_hours_approval")}(uuid, text, text)`)}

-- The approvals of an organization, newest first. A member with
-- billable_time.read sees all; a guest sees those of the records they
-- represent. status narrows the list.
create or replace function ${fn("list_hours_approvals")}(tenant ${ctx.idType}, status text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (
    select coalesce(jsonb_agg(${approvalJson("q")} order by q.${a("requestedAt")} desc, q.${a("id")}), '[]'::jsonb)
    from (
      select * from ${approvals} x
      where x.${a("tenant")} = list_hours_approvals.tenant
        and (list_hours_approvals.status is null or x.${a("status")} = list_hours_approvals.status)
        and (${can("list_hours_approvals.tenant", read)}${ctx.scope.guestParty(`x.${a("tenant")}`, `x.${a("subjectType")}`, `x.${a("subjectId")}`) === "false" ? "" : ` or ${ctx.scope.guestParty(`x.${a("tenant")}`, `x.${a("subjectType")}`, `x.${a("subjectId")}`)}`})
      order by x.${a("requestedAt")} desc, x.${a("id")}
      limit least(greatest(coalesce(list_hours_approvals.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
${userGrant(`${fn("list_hours_approvals")}(${ctx.idType}, text, integer)`)}
`;
}
