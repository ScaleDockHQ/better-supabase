import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { fail, SERVICE_CALLER, serviceGrant } from "../shared.ts";

export const COLUMNS_CONTRACT: readonly BlockSqlContractFunction[] = [
  { name: "data_export_columns", args: ["uuid"], returns: "jsonb" },
];

/**
 * What the files of an export hold, for the metadata the exporter writes next
 * to them. `subject` is the SQL for an exports row's subject.
 */
export function exportColumnsSql(
  ctx: BlockSqlContext,
  subject: (row: string) => string,
): string {
  const name = ctx.fn("data_export_columns");
  const e = ctx.table("exports");
  const ce = (logical: string): string => ctx.col("exports", logical);

  return `
-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function ${name}(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row ${e};
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_EXPORT_FORBIDDEN", "Only the service role runs exports")}
  end if;
  select * into v_row from ${e} x where x.${ce("id")} = data_export_columns.id and x.${ce("status")} = 'running';
  if v_row.${ce("id")} is null then
    ${fail("DATA_EXPORT_NOT_FOUND", "No running export has this id", "P0002")}
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from ${ctx.fn("data_lifecycle_tables")}() t
      where t.subject = ${subject("v_row")} and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
${serviceGrant(`${name}(uuid)`)}`;
}
