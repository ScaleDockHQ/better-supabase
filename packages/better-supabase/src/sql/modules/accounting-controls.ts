import type { BlockSqlContext } from "../context.ts";

import { userGrant } from "../shared.ts";
import { accountingSql } from "./accounting-shared.ts";

/**
 * `accounting_control_snapshot`: the facts the control rules decide on, read in
 * one call. The rules themselves run in TypeScript, so a rule changes without a
 * migration.
 */
export function accountingControls(ctx: BlockSqlContext): string {
  const accounts = ctx.table("accounts");
  const roles = ctx.table("roles");
  const entries = ctx.table("entries");
  const lines = ctx.table("lines");
  const periods = ctx.table("periods");
  const journals = ctx.table("journals");
  const mappings = ctx.table("rgsMappings");
  const a = (column: string): string => ctx.col("accounts", column);
  const r = (column: string): string => ctx.col("roles", column);
  const e = (column: string): string => ctx.col("entries", column);
  const l = (column: string): string => ctx.col("lines", column);
  const p = (column: string): string => ctx.col("periods", column);
  const j = (column: string): string => ctx.col("journals", column);
  const m = (column: string): string => ctx.col("rgsMappings", column);
  const fn = (value: string): string => ctx.fn(value);
  const idType = ctx.idType;
  const sql = accountingSql(ctx);

  return `
-- The facts the control rules read for a date range: every account with its
-- roles, RGS code and balance at the end of the range, entries that do not
-- balance, entries posted after their period closed, the draft entries of the
-- range and, when the books carry tax codes, the net tax of the tax report
-- against the net credit movement of the tax accounts. Movement from bank and
-- cash journals is left out, so paying the tax office does not read as a
-- difference. Lists hold at most 200 entries.
create or replace function ${fn("accounting_control_snapshot")}(tenant ${idType}, since date, until date)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_vat jsonb := null;
begin
  if not ${sql.allowed("accounting_control_snapshot.tenant", sql.read)} then
    ${sql.forbidden("ACCOUNTING_CONTROL", "not allowed to read accounting")}
  end if;
  if accounting_control_snapshot.since is null or accounting_control_snapshot.until is null or accounting_control_snapshot.until < accounting_control_snapshot.since then
    ${sql.invalid("ACCOUNTING_CONTROL", "a control run needs a range with a start on or before its end")}
  end if;
  if exists (
    select 1 from ${lines} y join ${entries} z on z.${e("id")} = y.${l("entry")}
    where z.${e("tenant")} = accounting_control_snapshot.tenant and y.${l("taxCode")} is not null
      and z.${e("status")} in ('posted', 'reversed')
      and z.${e("entryDate")} >= accounting_control_snapshot.since and z.${e("entryDate")} <= accounting_control_snapshot.until
  ) then
    select jsonb_build_object(
      'reportNetTax', (${fn("accounting_tax_report")}(accounting_control_snapshot.tenant, accounting_control_snapshot.since, accounting_control_snapshot.until) ->> 'netTax'),
      'ledgerNetTax', coalesce((
        select sum(y.${l("credit")} - y.${l("debit")})
        from ${lines} y
        join ${entries} z on z.${e("id")} = y.${l("entry")}
        join ${journals} w on w.${j("id")} = z.${e("journal")}
        join ${roles} q on q.${r("account")} = y.${l("account")} and q.${r("tenant")} = z.${e("tenant")} and q.${r("role")} in ('tax_payable', 'tax_receivable')
        where z.${e("tenant")} = accounting_control_snapshot.tenant and z.${e("status")} in ('posted', 'reversed')
          and w.${j("type")} not in ('bank', 'cash')
          and z.${e("entryDate")} >= accounting_control_snapshot.since and z.${e("entryDate")} <= accounting_control_snapshot.until
      ), 0)::text
    ) into v_vat;
  end if;
  return jsonb_build_object(
    'organizationId', accounting_control_snapshot.tenant,
    'since', accounting_control_snapshot.since,
    'until', accounting_control_snapshot.until,
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', x.${a("id")}, 'code', x.${a("code")}, 'name', x.${a("name")}, 'type', x.${a("type")}, 'subtype', x.${a("subtype")},
        'normalSide', x.${a("normalSide")},
        'roles', coalesce((select jsonb_agg(q.${r("role")} order by q.${r("role")}) from ${roles} q where q.${r("tenant")} = x.${a("tenant")} and q.${r("account")} = x.${a("id")}), '[]'::jsonb),
        'rgsCode', g.${m("rgsCode")},
        'active', x.${a("active")} and x.${a("archivedAt")} is null,
        'used', b.net is not null,
        'balance', coalesce(b.net, 0)::text
      ) order by x.${a("code")})
      from ${accounts} x
      left join ${mappings} g on g.${m("tenant")} = x.${a("tenant")} and g.${m("account")} = x.${a("id")}
      left join (
        select y.${l("account")} as account, sum(y.${l("debit")} - y.${l("credit")}) as net
        from ${lines} y join ${entries} z on z.${e("id")} = y.${l("entry")}
        where z.${e("tenant")} = accounting_control_snapshot.tenant and z.${e("status")} in ('posted', 'reversed')
          and z.${e("entryDate")} <= accounting_control_snapshot.until
        group by y.${l("account")}
      ) b on b.account = x.${a("id")}
      where x.${a("tenant")} = accounting_control_snapshot.tenant
    ), '[]'::jsonb),
    'unbalancedEntries', coalesce((
      select jsonb_agg(u.item order by u.entry_date, u.number) from (
        select z.${e("entryDate")} as entry_date, z.${e("number")} as number, jsonb_build_object(
          'id', z.${e("id")}, 'number', z.${e("number")}, 'entryDate', z.${e("entryDate")}, 'status', z.${e("status")},
          'debit', sum(y.${l("debit")})::text, 'credit', sum(y.${l("credit")})::text) as item
        from ${entries} z join ${lines} y on y.${l("entry")} = z.${e("id")}
        where z.${e("tenant")} = accounting_control_snapshot.tenant
          and z.${e("entryDate")} >= accounting_control_snapshot.since and z.${e("entryDate")} <= accounting_control_snapshot.until
        group by z.${e("id")}
        having sum(y.${l("debit")}) <> sum(y.${l("credit")})
        order by z.${e("entryDate")}, z.${e("number")}
        limit 200
      ) u
    ), '[]'::jsonb),
    'lateEntries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', z.${e("id")}, 'number', z.${e("number")}, 'entryDate', z.${e("entryDate")}, 'postedAt', z.${e("postedAt")},
        'periodId', w.${p("id")}, 'closedAt', w.${p("closedAt")}) order by z.${e("entryDate")}, z.${e("number")})
      from ${entries} z join ${periods} w on w.${p("id")} = z.${e("period")}
      where z.${e("tenant")} = accounting_control_snapshot.tenant and z.${e("status")} in ('posted', 'reversed')
        and w.${p("status")} in ('closed', 'locked') and w.${p("closedAt")} is not null and z.${e("postedAt")} > w.${p("closedAt")}
        and z.${e("entryDate")} >= accounting_control_snapshot.since and z.${e("entryDate")} <= accounting_control_snapshot.until
    ), '[]'::jsonb),
    'draftEntries', (
      select count(*) from ${entries} z
      where z.${e("tenant")} = accounting_control_snapshot.tenant and z.${e("status")} = 'draft'
        and z.${e("entryDate")} >= accounting_control_snapshot.since and z.${e("entryDate")} <= accounting_control_snapshot.until
    ),
    'vat', v_vat
  );
end;
$$;
${userGrant(`${fn("accounting_control_snapshot")}(${idType}, date, date)`)}
`;
}
