import type { BlockSqlContext } from "../context.ts";
import type { SealedReveal, SealedSite } from "./field-encryption-sites.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { fail, SERVICE_CALLER } from "../shared.ts";

/** The most keys one reveal call decrypts. */
const REVEAL_LIMIT = 500;

/**
 * The reveal function of a `sealed` entry with `reveal`:
 * `<schema>.<table>_reveal(owner, keys)` decrypts the sealed columns of the
 * owner's rows whose `by` column is in `keys`. Only the service role calls it,
 * unless `guard` names a function `(owner, key) returns boolean` that allows a
 * signed-in caller row by row. No policy is written. The decrypting `security
 * definer` function lives in the module schema, which PostgREST doesn't expose,
 * and a `security invoker` wrapper in `public` calls it.
 */
export function sealedRevealSql(
  ctx: BlockSqlContext,
  site: SealedSite,
  reveal: SealedReveal,
): string {
  const flat =
    site.schema === "public"
      ? site.relation
      : `${site.schema}__${site.relation}`;

  const fn = ctx.fn(`${flat}_reveal`);
  const name = ctx.fnName(`${flat}_reveal`);
  const wrapper = `${sqlIdent("public")}.${sqlIdent(`${flat}_reveal`)}`;
  const target = `${sqlIdent(site.schema)}.${sqlIdent(site.relation)}`;
  const by = sqlIdent(reveal.by);
  const owned = site.kind !== "app";
  const ownerType = site.kind === "tenant" ? ctx.idType : "uuid";

  const params = owned
    ? `owner ${ownerType}, keys ${reveal.type}[]`
    : `keys ${reveal.type}[]`;

  const types = owned ? `${ownerType}, ${reveal.type}[]` : `${reveal.type}[]`;

  const args = owned ? "owner, keys" : "keys";

  const keyOwner = owned
    ? `${sqlString(`${site.kind}:`)} || ${name}.owner::text`
    : "'app'";

  const allowed =
    reveal.guard === undefined
      ? "false"
      : owned
        ? `${reveal.guard}(${name}.owner, t.${by})`
        : `${reveal.guard}(t.${by})`;

  const filter = [
    ...(owned ? [`t.${sqlIdent(site.scopeColumn)} = ${name}.owner`] : []),
    `t.${by} = any (${name}.keys)`,
    `(v_service or coalesce(${allowed}, false))`,
  ].join("\n        and ");

  const outputs = site.columns.map((column) => `${sqlIdent(column)} text`);

  const opened = site.columns.map(
    (column) => `${ctx.fn("field_open")}(k.bsb_key, r.${sqlIdent(column)})`,
  );

  const callers =
    reveal.guard === undefined ? "service_role" : "authenticated, service_role";

  const denied =
    reveal.guard === undefined
      ? `if not v_service then
    ${fail("FIELD_REVEAL_FORBIDDEN", `only the service role reveals ${site.name}`)}
  end if;`
      : `if not v_service and (select auth.uid()) is null then
    ${fail("FIELD_REVEAL_FORBIDDEN", `only signed-in users the guard allows and the service role reveal ${site.name}`)}
  end if;`;

  return `-- Decrypts ${site.columns.join(", ")} of ${site.name} by ${reveal.by}, for the service role${reveal.guard === undefined ? "" : ` and the callers ${reveal.guard} allows`} (options.sealed reveal).
create or replace function ${fn}(${params})
returns table (${by} ${reveal.type}, ${outputs.join(", ")})
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_service boolean := ${SERVICE_CALLER};
begin
  ${denied}
  if coalesce(cardinality(${name}.keys), 0) > ${String(REVEAL_LIMIT)} then
    ${fail("FIELD_REVEAL_TOO_MANY", `reveal at most ${String(REVEAL_LIMIT)} rows of ${site.name} per call`, "22023")}
  end if;
  return query
    with r as materialized (
      select t.${by}, ${site.columns.map((column) => `t.${sqlIdent(column)}`).join(", ")}
      from ${target} t
      where ${filter}
    ),
    k as materialized (
      select ${ctx.fn("field_key")}(${keyOwner}, false) as bsb_key
    )
    select r.${by}, ${opened.join(", ")}
    from r cross join k;
end;
$$;
revoke execute on function ${fn}(${types}) from public, anon, authenticated;
grant execute on function ${fn}(${types}) to ${callers};
-- The API entry point for ${fn}; the definer function stays out of the exposed schemas.
create or replace function ${wrapper}(${params})
returns table (${by} ${reveal.type}, ${outputs.join(", ")})
language sql
security invoker
set search_path = ''
as $$
  select * from ${fn}(${args});
$$;
revoke execute on function ${wrapper}(${types}) from public, anon, authenticated;
grant execute on function ${wrapper}(${types}) to ${callers};`;
}
