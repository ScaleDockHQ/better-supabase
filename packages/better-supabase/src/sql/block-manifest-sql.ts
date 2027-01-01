import { sqlString } from "../core/template.ts";

const SCHEMA = "better_supabase";

const PREFIX = "block_manifest_";

/** Reads every installed block's manifest. */
export const BLOCK_MANIFESTS: string = `${SCHEMA}.block_manifests()`;

/** The unquoted name of a block's manifest function. */
export const manifestFunctionName = (block: string): string =>
  `${PREFIX}${block.replaceAll("-", "_")}`;

/** Only a function with the same owner counts, so no other role can add one. */
const ownedLike = (reader: string): string =>
  `p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure(${sqlString(reader)}))`;

/**
 * `block_manifests()`: the manifest of every installed block, the blocks others
 * reference first. `inline` is the JSON of blocks without a file of their own.
 */
export function blockManifestsSql(inline: readonly string[] = []): string {
  const reader = BLOCK_MANIFESTS;

  return `
-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function ${reader}
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := ${inline.length === 0 ? "'{}'" : `array[\n${inline.map((manifest) => `${sqlString(manifest)}::jsonb`).join(",\n")}\n]`};
begin
  for v_fn in
    select p.proname as name, ${ownedLike(reader)} as own
    from pg_catalog.pg_proc p
    where p.pronamespace = '${SCHEMA}'::regnamespace
      and p.proname like '${PREFIX.replaceAll("_", String.raw`\_`)}%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception '${SCHEMA}.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select ${SCHEMA}.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function ${reader} from public, anon, authenticated;
grant execute on function ${reader} to service_role;
`;
}

/**
 * The statements that look operation `op` up in its block's manifest and return
 * its key. `reader` is the function they run in.
 */
export function operationLookup(reader: string): string {
  return `v_name := ${sqlString(PREFIX)} || replace(split_part(op, '.', 1), '-', '_');
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.pronamespace = '${SCHEMA}'::regnamespace and p.proname = v_name and p.pronargs = 0
      and ${ownedLike(reader)}
  ) then
    return null;
  end if;
  execute pg_catalog.format('select ${SCHEMA}.%I() -> ''operations'' ->> $1', v_name)
    into v_key using substr(op, strpos(op, '.') + 1);
  return v_key;`;
}
