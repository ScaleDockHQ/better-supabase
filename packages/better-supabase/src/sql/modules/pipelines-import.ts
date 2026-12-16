import type { BlockSqlContext } from "../context.ts";
import type { ImportTargetContribution } from "../contributions.ts";
import type { Names, PipelineBinding } from "./pipelines-bindings.ts";

import { sqlString } from "../../core/template.ts";
import { rankAfter } from "../rank-sql.ts";
import { fail, serviceGrant } from "../shared.ts";

/** An import target names its functions as `schema.function`, without quotes. */
const plain = (qualified: string): string => qualified.replaceAll('"', "");

const invalid = (message: string): string =>
  fail("IMPORT_ITEM_INVALID", message, "22023");

/**
 * A pipeline or stage key from a name: lowercase words joined by `_`, with
 * `prefix_` in front when the name doesn't start with a letter. 56 characters
 * at most, so a 7-character suffix still fits the 63 a key allows.
 */
export function keyFromName(name: string, prefix: string): string {
  const words = `btrim(regexp_replace(lower(${name}), '[^a-z0-9]+', '_', 'g'), '_')`;

  return `left(case when ${words} ~ '^[a-z]' then ${words} else '${prefix}_' || ${words} end, 56)`;
}

/**
 * The type an imported pipeline is for when the item names none: the deals
 * block's type when it is bound, else the only bound type, else null.
 */
function defaultType(
  ctx: BlockSqlContext,
  bindings: readonly PipelineBinding[],
): string {
  const deal = ctx.resolved.entityNaming.rename("deal");

  const preferred =
    bindings.find((binding) => binding.type === deal) ??
    (bindings.length === 1 ? bindings[0] : undefined);

  return preferred === undefined ? "null::text" : sqlString(preferred.type);
}

/** The first category of each binding that maps to `open`. */
function openCategory(bindings: readonly PipelineBinding[]): string {
  const arms = bindings.flatMap((binding) => {
    const open = Object.entries(binding.categories).find(
      ([, outcome]) => outcome === "open",
    );

    return open === undefined
      ? []
      : [`when ${sqlString(binding.type)} then ${sqlString(open[0])}`];
  });

  return arms.length === 0
    ? "null::text"
    : `case v_type ${arms.join(" ")} else null end`;
}

/**
 * The import targets of pipelines and their stages (ADR 0141): a pipeline
 * writes through `upsert_pipeline` and a stage through `upsert_pipeline_stage`,
 * so the same checks, events and hooks apply as in the app.
 */
export function pipelineImportFunctions(
  ctx: BlockSqlContext,
  names: Names,
  bindings: readonly PipelineBinding[],
): string {
  const { fn, t, c } = names;
  const p = (column: string): string => c("pipelines", column);
  const s = (column: string): string => c("stages", column);
  const idType = ctx.idType;

  const stamp = (table: string, alias: string): string =>
    names.has(table, "updatedAt")
      ? `${alias}.${c(table, "updatedAt")}`
      : "now()";

  const pipelineKey = keyFromName("v_name", "p");
  const stageKey = keyFromName("v_name", "s");

  const fields =
    names.extras.length === 0
      ? ""
      : ", import_pipeline.item -> 'data' -> 'fields'";

  return `
-- item.data is { name, key?, subjectType?, scopeId?, isDefault?, archived?,
-- fields? }. key defaults to the name in lowercase words; a key another pipeline
-- of the type already has gets a suffix from the external key. subjectType
-- defaults to the deals type when it is bound, else to the only bound type.
create or replace function ${fn("import_pipeline")}(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${idType} := (import_pipeline.item ->> 'tenant')::${idType};
  v_data jsonb := import_pipeline.item -> 'data';
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_type text := coalesce(nullif(v_data ->> 'subjectType', ''), ${defaultType(ctx, bindings)});
  v_scope text := nullif(v_data ->> 'scopeId', '');
  v_key text := nullif(btrim(v_data ->> 'key'), '');
  v_id uuid;
  v_archived timestamptz;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_name is null then
    ${invalid("a pipeline needs a name")}
  end if;
  if v_type is null then
    ${invalid("a pipeline needs a subjectType")}
  end if;
  if import_pipeline.subject_id is not null then
    select x.${p("id")}, x.${p("archivedAt")}, coalesce(v_key, x.${p("key")}) into v_id, v_archived, v_key
    from ${t("pipelines")} x
    where x.${p("id")} = better_supabase.try_column_type(import_pipeline.subject_id, (null::${t("pipelines")}).${p("id")})
      and x.${p("tenant")} = v_tenant;
  end if;
  if v_key is null then
    v_key := ${pipelineKey};
    if exists (
      select 1 from ${t("pipelines")} x
      where x.${p("tenant")} = v_tenant and x.${p("subjectType")} = v_type
        and (x.${p("scope")} = v_scope or (x.${p("scope")} is null and v_scope is null))
        and x.${p("key")} = v_key and x.${p("id")} is distinct from v_id
    ) then
      v_key := v_key || '_' || left(md5(coalesce(import_pipeline.item ->> 'key', '')), 6);
    end if;
  end if;
  if v_archived is not null and not coalesce((v_data ->> 'archived')::boolean, false) then
    perform ${fn("restore_pipeline")}(v_id);
  end if;
  perform ${fn("upsert_pipeline")}(v_tenant, v_id, v_type, v_key, v_name, v_scope, (v_data ->> 'isDefault')::boolean${fields});
  select x.${p("id")} into v_id from ${t("pipelines")} x
  where x.${p("tenant")} = v_tenant and x.${p("subjectType")} = v_type
    and (x.${p("scope")} = v_scope or (x.${p("scope")} is null and v_scope is null)) and x.${p("key")} = v_key;
  if coalesce((v_data ->> 'archived')::boolean, false) then
    perform ${fn("archive_pipeline")}(v_id);
  end if;
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select ${stamp("pipelines", "x")} from ${t("pipelines")} x where x.${p("id")} = v_id));
end;
$$;
${serviceGrant(`${fn("import_pipeline")}(uuid, jsonb, text)`)}

-- An existing pipeline of the item's type and key, so a first import adopts it
-- instead of adding a second one.
create or replace function ${fn("pipeline_id")}(tenant ${idType}, item jsonb)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_data jsonb := pipeline_id.item -> 'data';
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_type text := coalesce(nullif(v_data ->> 'subjectType', ''), ${defaultType(ctx, bindings)});
  v_key text := coalesce(nullif(btrim(v_data ->> 'key'), ''), ${pipelineKey});
begin
  return (
    select x.${p("id")}::text from ${t("pipelines")} x
    where x.${p("tenant")} = pipeline_id.tenant and x.${p("subjectType")} = v_type
      and x.${p("scope")} is null and nullif(v_data ->> 'scopeId', '') is null
      and x.${p("key")} = v_key
    limit 1
  );
end;
$$;
${serviceGrant(`${fn("pipeline_id")}(${idType}, jsonb)`)}

create or replace function ${fn("pipeline_updated_at")}(subject_id text)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select ${stamp("pipelines", "x")} from ${t("pipelines")} x
  where x.${p("id")} = better_supabase.try_column_type(pipeline_updated_at.subject_id, (null::${t("pipelines")}).${p("id")})
$$;
${serviceGrant(`${fn("pipeline_updated_at")}(text)`)}

-- item.data is { name, key?, category?, probability?, rottingAfterDays?,
-- wipLimit?, color?, icon?, archived?, pipelineId? } and the pipeline ref names
-- its pipeline. category defaults to the type's first open category. A new
-- open stage goes at the end of the pipeline's open stages, before its won and
-- lost stages.
create or replace function ${fn("import_pipeline_stage")}(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${idType} := (import_pipeline_stage.item ->> 'tenant')::${idType};
  v_data jsonb := import_pipeline_stage.item -> 'data';
  v_pipeline uuid := nullif(coalesce(import_pipeline_stage.item -> 'resolved' ->> 'pipeline', v_data ->> 'pipelineId'), '')::uuid;
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_key text := nullif(btrim(v_data ->> 'key'), '');
  v_type text;
  v_category text;
  v_id uuid;
  v_archived timestamptz;
  v_new uuid;
  v_outcome text;
  v_closed uuid;
  v_last text;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_name is null or v_pipeline is null then
    ${invalid("a pipeline stage needs a name and a pipeline")}
  end if;
  select x.${p("subjectType")} into v_type from ${t("pipelines")} x
  where x.${p("id")} = v_pipeline and x.${p("tenant")} = v_tenant;
  if v_type is null then
    ${invalid("the pipeline isn't one of this organization")}
  end if;
  v_category := coalesce(nullif(v_data ->> 'category', ''), ${openCategory(bindings)});
  if import_pipeline_stage.subject_id is not null then
    select x.${s("id")}, x.${s("archivedAt")}, coalesce(v_key, x.${s("key")}) into v_id, v_archived, v_key
    from ${t("stages")} x
    where x.${s("id")} = better_supabase.try_column_type(import_pipeline_stage.subject_id, (null::${t("stages")}).${s("id")})
      and x.${s("tenant")} = v_tenant and x.${s("pipeline")} = v_pipeline;
  end if;
  if v_key is null then
    v_key := ${stageKey};
    if exists (
      select 1 from ${t("stages")} x
      where x.${s("pipeline")} = v_pipeline and x.${s("key")} = v_key and x.${s("id")} is distinct from v_id
    ) then
      v_key := v_key || '_' || left(md5(coalesce(import_pipeline_stage.item ->> 'key', '')), 6);
    end if;
  end if;
  if v_archived is not null and not coalesce((v_data ->> 'archived')::boolean, false) then
    perform ${fn("restore_pipeline_stage")}(v_id);
  end if;
  perform ${fn("upsert_pipeline_stage")}(v_pipeline, v_id, v_key, v_name, v_category,
    nullif(v_data ->> 'probability', '')::integer, nullif(v_data ->> 'rottingAfterDays', '')::integer,
    nullif(v_data ->> 'wipLimit', '')::integer, nullif(v_data ->> 'color', ''), nullif(v_data ->> 'icon', ''));
  select x.${s("id")}, x.${s("outcome")}::text into v_new, v_outcome from ${t("stages")} x
  where x.${s("pipeline")} = v_pipeline and x.${s("key")} = v_key;
  if v_id is null and v_outcome = 'open' then
    -- A stage the import adds lands after every other stage, so the won and
    -- lost stages move behind it again.
    for v_closed in
      select x.${s("id")} from ${t("stages")} x
      where x.${s("pipeline")} = v_pipeline and x.${s("outcome")} <> 'open'
        and x.${s("rank")} collate "C" < (select y.${s("rank")} from ${t("stages")} y where y.${s("id")} = v_new) collate "C"
      order by x.${s("rank")} collate "C", x.${s("id")}
    loop
      select max(x.${s("rank")} collate "C") into v_last from ${t("stages")} x where x.${s("pipeline")} = v_pipeline;
      update ${t("stages")} x set ${s("rank")} = ${rankAfter("v_last")} where x.${s("id")} = v_closed;
    end loop;
  end if;
  v_id := v_new;
  if coalesce((v_data ->> 'archived')::boolean, false) then
    perform ${fn("archive_pipeline_stage")}(v_id, null);
  end if;
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select ${stamp("stages", "x")} from ${t("stages")} x where x.${s("id")} = v_id));
end;
$$;
${serviceGrant(`${fn("import_pipeline_stage")}(uuid, jsonb, text)`)}

create or replace function ${fn("pipeline_stage_updated_at")}(subject_id text)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select ${stamp("stages", "x")} from ${t("stages")} x
  where x.${s("id")} = better_supabase.try_column_type(pipeline_stage_updated_at.subject_id, (null::${t("stages")}).${s("id")})
$$;
${serviceGrant(`${fn("pipeline_stage_updated_at")}(text)`)}
`;
}

/** What `contributes.imports` adds for pipelines and stages. */
export function pipelineImportTargets(
  own: BlockSqlContext,
): readonly ImportTargetContribution[] {
  if (own.mode === "custom") {
    return [];
  }

  return [
    {
      entity: "pipeline",
      subjectType: "pipeline",
      write: plain(own.fn("import_pipeline")),
      updatedAt: plain(own.fn("pipeline_updated_at")),
      naturalKey: plain(own.fn("pipeline_id")),
    },
    {
      entity: "pipeline_stage",
      dependsOn: ["pipeline"],
      subjectType: "pipeline_stage",
      write: plain(own.fn("import_pipeline_stage")),
      updatedAt: plain(own.fn("pipeline_stage_updated_at")),
      refs: { pipeline: "pipeline" },
    },
  ];
}
