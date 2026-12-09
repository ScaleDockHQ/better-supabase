import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { lockTable } from "../shared.ts";

/**
 * The app's own sequences table keeps its key from before the series scope
 * existed. Constraints without the scope column are replaced by one unique
 * index over tenant, entity, scope and period, which the counters conflict on.
 */
function adoptedKey(
  table: string,
  key: readonly string[],
  scope: string,
  rerunnable: boolean,
): string {
  const columns = key.join(", ");

  // The app's files declare the table's constraints, so a schema diff never
  // drops one; only a migration applied over an older table replaces them.
  const replaced = rerunnable
    ? `do $$
declare
  v_constraint record;
begin
  for v_constraint in
    select c.conname
    from pg_catalog.pg_constraint c
    where c.conrelid = ${sqlString(table)}::pg_catalog.regclass
      and c.contype in ('p', 'u')
      and not exists (
        select 1
        from pg_catalog.pg_attribute a
        where a.attrelid = c.conrelid
          and a.attnum = any (c.conkey)
          and a.attname = ${sqlString(scope.replaceAll('"', ""))}
      )
  loop
    execute pg_catalog.format('alter table ${table} drop constraint %I', v_constraint.conname);
  end loop;
end
$$;
`
    : "";

  return `${replaced}create unique index if not exists number_sequences_series_key on ${table} (${columns});
`;
}

/** The sequences table, also created by the upgrades that seed it. */
export function sequencesTable(ctx: BlockSqlContext): string {
  const table = ctx.table("sequences");
  const tenant = ctx.col("sequences", "tenant");
  const entity = ctx.col("sequences", "entity");
  const period = ctx.col("sequences", "period");
  const scope = ctx.col("sequences", "scope");

  if (!ctx.manages) {
    return "";
  }

  const key = ctx.owns("sequences")
    ? ""
    : adoptedKey(table, [tenant, entity, scope, period], scope, ctx.rerunnable);

  return `create table if not exists ${table} (
  ${tenant} ${ctx.idType} not null,
  ${entity} text not null,
  -- The legal entity (its id as text) the series belongs to; '' is the default entity.
  ${scope} text not null default '',
  ${period} text not null default '',
  ${ctx.col("sequences", "lastNumber")} bigint not null,
  ${ctx.col("sequences", "createdAt")} timestamptz not null default now(),
  ${ctx.col("sequences", "updatedAt")} timestamptz not null default now(),
  primary key (${tenant}, ${entity}, ${scope}, ${period})
);
${lockTable(table)}
${key}`;
}
