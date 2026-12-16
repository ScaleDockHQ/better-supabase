import type { Machine } from "./state-machine-options.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { quotedTable } from "../shared.ts";

/**
 * `<alias>.<id> = <value>`, on the id column's own type when the machine names
 * it.
 */
export function idMatches(item: Machine, alias: string, value: string): string {
  const column = `${alias}.${sqlIdent(item.idColumn)}`;

  return item.idType === undefined
    ? `${column}::text = ${value}`
    : `${column} = (${value})::${item.idType}`;
}

/**
 * Whether the caller sees the record a history row belongs to. A machine
 * contributed by a block that installs later reads its table through a helper,
 * because a policy can't name a table that doesn't exist yet.
 */
function visibleRow(item: Machine, subjectId: string): string {
  if (item.contributed !== true) {
    return `exists (select 1 from ${quotedTable(item.table)} s where ${idMatches(item, "s", subjectId)})`;
  }

  return `better_supabase.bsb_record_visible(${sqlString(quotedTable(item.table))}, ${sqlString(item.idColumn)}, ${subjectId})`;
}

/**
 * The helper `visibleRow` calls, created once when a contributed machine
 * exists.
 */
export function recordVisibleFunction(list: readonly Machine[]): string {
  if (!list.some((item) => item.contributed === true)) {
    return "";
  }

  return `create or replace function better_supabase.bsb_record_visible(p_table text, p_column text, p_id text)
returns boolean
language plpgsql
stable
set search_path = ''
as $$
declare
  v_found boolean;
begin
  execute format('select exists (select 1 from %1$s s where s.%2$I = better_supabase.try_column_type($1, (null::%1$s).%2$I))', p_table::regclass, p_column)
    into v_found using p_id;
  return coalesce(v_found, false);
end;
$$;
revoke execute on function better_supabase.bsb_record_visible(text, text, text) from public, anon;
grant execute on function better_supabase.bsb_record_visible(text, text, text) to authenticated, service_role;
`;
}

/**
 * The read policy of a module table: the caller sees a row when they can see
 * the record it belongs to, through the record table's own policies.
 */
export function readPolicy(
  table: string,
  name: string,
  subjectType: string,
  subjectId: string,
  list: readonly Machine[],
): string {
  const visible =
    list.length === 0
      ? "false"
      : `case ${table}.${subjectType}
${list.map((item) => `      when ${sqlString(item.name)} then ${visibleRow(item, `${table}.${subjectId}`)}`).join("\n")}
      else false
    end`;

  return renderPolicy(
    makePolicy({
      table,
      name,
      command: "select",
      roles: ["authenticated"],
      using: visible,
    }),
    { target: table },
  );
}
