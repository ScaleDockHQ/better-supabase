import type { BlockSqlContext } from "../context.ts";

import {
  fileNameNeedsRepairSql,
  repairedFileNameSql,
} from "../file-name-sql.ts";
import { driveKit } from "./drive-kit.ts";

/**
 * The drive upgrade step that stores every node name in NFC without control or
 * format characters, which the `drive_node_name` trigger enforces from then on.
 * Two live siblings whose names only differed in form would now collide on the
 * sibling index, so all but one of them get a suffix with the start of their
 * id. The one that keeps its name is the one already stored that way, else the
 * oldest, so no row takes a name another row still holds.
 */
export function driveNameUpgradeSql(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const { T, n, has, binColumn } = driveKit(ctx, ctx);
  const driveColumn = has("drive") && ctx.flag("drives", false);
  const sourceColumn = has("source");
  const repaired = repairedFileNameSql(`x.${n("name")}`, "file");

  const live = [
    binColumn ? `x.${n("deletedAt")} is null` : "true",
    sourceColumn ? `x.${n("source")} = 'internal'` : "true",
  ].join(" and ");

  return `with named as (
  select x.${n("id")} as id, x.${n("name")} as stored, ${repaired} as name, (${live}) as live,
    x.${n("tenant")}::text as tenant, ${driveColumn ? `x.${n("drive")}` : "null::uuid"} as drive,
    coalesce(x.${n("parent")}, '00000000-0000-0000-0000-000000000000'::uuid) as parent,
    x.${n("createdAt")} as created_at
  from ${T} x
), ranked as (
  select named.*, row_number() over (
    partition by live, tenant, drive, parent, lower(name)
    order by (lower(stored) = lower(name)) desc, created_at, id
  ) as position
  from named
)
update ${T} x set ${n("name")} = case
  when r.live and r.position > 1
    then regexp_replace(left(r.name, 240), '(\\.[^.]{1,16})?$', ' (' || left(r.id::text, 8) || ')\\1')
  else r.name
end
from ranked r
where x.${n("id")} = r.id
  and (${fileNameNeedsRepairSql(`r.stored`)} or (r.live and r.position > 1));`;
}
