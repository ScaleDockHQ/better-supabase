import type { BlockSqlContext } from "../context.ts";
import type { Machine } from "./state-machine-options.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { fail, quotedTable } from "../shared.ts";

/**
 * The refusal of a status change outside the functions that set the machine's
 * lock setting.
 */
export function lockGate(item: Machine): string {
  if (item.lock === undefined) {
    return "";
  }

  return `if coalesce(current_setting(${sqlString(item.lock.setting)}, true), '') <> ${sqlString(item.lock.value)} then
    ${fail("STATE_LOCKED", "the status changes only inside the functions that own it", "22023")}
  end if;
  `;
}

/**
 * After-delete triggers that remove a cascading machine's history, stages and
 * lifecycle rows with its subject row.
 */
export function cascades(
  ctx: BlockSqlContext,
  list: readonly Machine[],
): string {
  return list
    .filter((item) => item.cascade === true && item.contributed !== true)
    .map((item) => {
      const fn = ctx.fn(`state_machine_${item.name}_subject_deleted`);
      const target = quotedTable(item.table);

      const remove = (table: string): string =>
        `delete from ${ctx.table(table)} x where x.${ctx.col(table, "subjectType")} = ${sqlString(item.name)} and x.${ctx.col(table, "subjectId")} = old.${sqlIdent(item.idColumn)}::text;`;

      const history = item.history === undefined ? remove("history") : "";

      const stages =
        item.stages && ctx.hasTable("stages") ? remove("stages") : "";

      const lifecycle =
        item.lifecycle && ctx.hasTable("lifecycles")
          ? remove("lifecycles")
          : "";

      return `
-- cascade: deleting a ${item.name} row deletes its status rows.
create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  ${[history, stages, lifecycle].filter((each) => each !== "").join("\n  ")}
  return null;
end;
$$;
revoke execute on function ${fn}() from public, anon, authenticated;

drop trigger if exists bsb_state_machine_${item.name}_cascade on ${target};
create trigger bsb_state_machine_${item.name}_cascade
  after delete on ${target}
  for each row execute function ${fn}();`;
    })
    .join("\n");
}
