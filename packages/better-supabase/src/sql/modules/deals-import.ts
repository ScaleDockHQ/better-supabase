import type { BlockSqlContext } from "../context.ts";
import type { ImportTargetContribution } from "../contributions.ts";
import type { DealNames } from "./deals-functions.ts";

import { sqlString } from "../../core/template.ts";
import { fail, serviceGrant } from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import {
  castOrNull,
  importOwnerSql,
  ownerMemberships,
} from "./imports-batch-targets.ts";

/** An import target names its functions as `schema.function`, without quotes. */
const plain = (qualified: string): string => qualified.replaceAll('"', "");

const invalid = (message: string): string =>
  fail("IMPORT_ITEM_INVALID", message, "22023");

/**
 * The import target of the `deal` entity (ADR 0141). A new deal goes through
 * `create_deal`, so it takes a number and records `deal.created`; a deal
 * imported before is updated in place and records `deal.updated`. A won or lost
 * deal moves to its pipeline's first won or lost stage, which the import adds
 * when the pipeline has none.
 */
export function dealImportFunctions(
  ctx: BlockSqlContext,
  n: DealNames,
): string {
  const { fn, t, c } = n;
  const d = (column: string): string => c("deals", column);
  const has = (column: string): boolean => n.has("deals", column);
  const pipelines = ctx.of("pipelines");
  const pt = pipelines.table("pipelines");
  const st = pipelines.table("stages");
  const p = (column: string): string => pipelines.col("pipelines", column);
  const s = (column: string): string => pipelines.col("stages", column);
  const companyType = ctx.resolved.entityNaming.rename("company");
  const personType = ctx.resolved.entityNaming.rename("person");

  const text = (key: string): string =>
    `nullif(btrim(v_data ->> ${sqlString(key)}), '')`;

  // The attrs create_deal takes; a key whose column the table lacks is left out,
  // because create_deal refuses it.
  const attrs = [
    ["name", "v_name"],
    ["closeOn", "v_close"],
    ["amount", castOrNull("v_data ->> 'amount'", "bigint")],
    ["currency", `upper(${text("currency")})`],
    [
      "company",
      `case when v_company is not null then jsonb_build_object('type', ${sqlString(companyType)}, 'id', v_company) end`,
    ],
    ["ownerId", "v_owner"],
    ["pipelineId", "v_pipeline"],
    ["stageId", "v_stage"],
    ["probability", castOrNull("v_data ->> 'probability'", "smallint")],
    ["valuePeriod", text("valuePeriod")],
    ...(has("source") ? [["source", text("source")] as const] : []),
    ...(has("nextStep") ? [["nextStep", text("nextStep")] as const] : []),
    ["note", text("note")],
  ] as const;

  const created = `jsonb_strip_nulls(jsonb_build_object(${attrs.map(([key, value]) => `${sqlString(key)}, ${value}`).join(", ")}))`;

  const updates = [
    `${d("name")} = v_name`,
    `${d("closeOn")} = v_close`,
    `${d("amount")} = coalesce(${castOrNull("v_data ->> 'amount'", "bigint")}, x.${d("amount")})`,
    `${d("currency")} = coalesce(upper(${text("currency")}), x.${d("currency")})`,
    `${d("companyType")} = case when v_company is null then null else ${sqlString(companyType)} end`,
    `${d("companyId")} = v_company`,
    `${d("owner")} = case when v_owner_given then v_owner else x.${d("owner")} end`,
    `${d("probability")} = ${castOrNull("v_data ->> 'probability'", "smallint")}`,
    `${d("note")} = ${text("note")}`,
    ...(has("source") ? [`${d("source")} = ${text("source")}`] : []),
    ...(has("nextStep") ? [`${d("nextStep")} = ${text("nextStep")}`] : []),
  ];

  const contacts = `case when v_person is not null then jsonb_build_array(jsonb_build_object('type', ${sqlString(personType)}, 'id', v_person, 'primary', true)) end`;

  const lostReason = has("lostReason")
    ? `,
      ${d("lostReason")} = case when v_outcome = 'lost' then ${text("lostReason")} end`
    : "";

  const payload = `jsonb_build_object('organizationId', v_tenant, 'dealId', v_id, 'subjectType', 'deal', 'subjectId', v_id::text, 'name', v_name, 'fields', jsonb_build_array('name', 'closeOn', 'amount', 'currency', 'company', 'owner', 'probability', 'note', 'stage'))`;

  return `
-- item.data is { name, closeOn?, amount? (minor units), currency?, status?
-- (open, won or lost), lostReason?, probability?, valuePeriod?, source?,
-- nextStep?, note?, openedOn?, closedAt?, ownerId? or ownerEmail?, pipelineId?,
-- stageId?, companyId?, personId? }, and the pipeline, stage, company and
-- person refs name imported records. closeOn defaults to the close date, then
-- today, with the warning IMPORT_CLOSE_DATE_DEFAULT.
create or replace function ${fn("import_deal")}(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType} := (import_deal.item ->> 'tenant')::${ctx.idType};
  v_data jsonb := import_deal.item -> 'data';
  v_name text := ${text("name")};
  v_outcome text := coalesce(lower(${text("status")}), 'open');
  v_pipeline uuid := ${castOrNull("coalesce(import_deal.item -> 'resolved' ->> 'pipeline', v_data ->> 'pipelineId')", "uuid")};
  v_stage uuid := ${castOrNull("coalesce(import_deal.item -> 'resolved' ->> 'stage', v_data ->> 'stageId')", "uuid")};
  v_company text := nullif(coalesce(import_deal.item -> 'resolved' ->> 'company', v_data ->> 'companyId'), '');
  v_person text := nullif(coalesce(import_deal.item -> 'resolved' ->> 'person', v_data ->> 'personId'), '');
  v_owner uuid;
  v_owner_given boolean := nullif(v_data ->> 'ownerId', '') is not null or nullif(v_data ->> 'ownerEmail', '') is not null;
  v_close date := coalesce(${castOrNull("v_data ->> 'closeOn'", "date")}, ${castOrNull("v_data ->> 'closedAt'", "timestamptz")}::date);
  v_warnings jsonb := '[]'::jsonb;
  v_id uuid;
  v_current text;
  v_closing uuid;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_name is null then
    ${invalid("a deal needs a name")}
  end if;
  if v_outcome not in ('open', 'won', 'lost') then
    ${invalid("a deal's status is open, won or lost")}
  end if;
  if v_close is null then
    v_close := current_date;
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_CLOSE_DATE_DEFAULT', 'message', 'the deal has no close date; it closes today'));
  end if;
  if v_stage is not null then
    select y.${s("pipeline")} into v_pipeline from ${st} y
    where y.${s("id")} = v_stage and y.${s("tenant")} = v_tenant and (v_pipeline is null or y.${s("pipeline")} = v_pipeline);
    if v_pipeline is null then
      ${invalid("the stage isn't a stage of the deal's pipeline in this organization")}
    end if;
  elsif v_pipeline is not null and not exists (select 1 from ${pt} y where y.${p("id")} = v_pipeline and y.${p("tenant")} = v_tenant) then
    ${invalid("the pipeline isn't one of this organization")}
  end if;
  if v_company is not null and not ${subjectInTenant(ctx, sqlString(companyType), "v_company", "v_tenant")} then
    ${invalid("the company isn't one of this organization")}
  end if;
  if v_person is not null and not ${subjectInTenant(ctx, sqlString(personType), "v_person", "v_tenant")} then
    ${invalid("the person isn't one of this organization")}
  end if;${importOwnerSql(ownerMemberships(ctx), "v_data", "v_tenant", "v_owner")}
  if import_deal.subject_id is not null then
    select x.${d("id")} into v_id from ${t("deals")} x
    where x.${d("id")} = better_supabase.try_column_type(import_deal.subject_id, (null::${t("deals")}).${d("id")}) and x.${d("tenant")} = v_tenant;
  end if;
  if v_id is null then
    v_id := (${fn("create_deal")}(v_tenant, ${created}, ${contacts}) ->> 'id')::uuid;
  else
    update ${t("deals")} x set
      ${updates.join(",\n      ")}
    where x.${d("id")} = v_id;
    if v_outcome = 'open' and v_stage is not null then
      update ${t("deals")} x set ${d("pipeline")} = v_pipeline, ${d("stage")} = v_stage
      where x.${d("id")} = v_id and x.${d("stage")} is distinct from v_stage;
    end if;
    if v_person is not null then
      perform ${fn("set_deal_contacts")}(v_id, ${contacts});
    end if;
    ${ctx.record({ type: "deal.updated", payload, subject: "'deals/' || v_id::text", tenant: "v_tenant::text", audit: false })}
  end if;
  select x.${d("outcome")}::text, x.${d("pipeline")} into v_current, v_pipeline from ${t("deals")} x where x.${d("id")} = v_id;
  if v_outcome <> 'open' and v_current is distinct from v_outcome then
    select y.${s("id")} into v_closing from ${st} y
    where y.${s("pipeline")} = v_pipeline and y.${s("archivedAt")} is null
      and y.${s("outcome")} = case v_outcome when 'won' then 'success' else 'failure' end
    order by y.${s("rank")} collate "C" limit 1;
    if v_closing is null then
      perform ${pipelines.fn("upsert_pipeline_stage")}(v_pipeline, null, v_outcome, initcap(v_outcome), v_outcome,
        case v_outcome when 'won' then 100 else 0 end, null, null, null, null);
      select y.${s("id")} into v_closing from ${st} y where y.${s("pipeline")} = v_pipeline and y.${s("key")} = v_outcome;
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_STAGE_ADDED', 'message', 'the pipeline had no ' || v_outcome || ' stage; the import added one'));
    end if;
    update ${t("deals")} x set ${d("stage")} = v_closing${lostReason}
    where x.${d("id")} = v_id;
  elsif v_outcome = 'open' and v_current is distinct from 'open' then
    update ${t("deals")} x set ${d("stage")} = coalesce(v_stage, (
      select y.${s("id")} from ${st} y
      where y.${s("pipeline")} = v_pipeline and y.${s("archivedAt")} is null and y.${s("outcome")} = 'open'
      order by y.${s("rank")} collate "C" limit 1))
    where x.${d("id")} = v_id;
  end if;
  update ${t("deals")} x set
    ${d("openedOn")} = coalesce(${castOrNull("v_data ->> 'openedOn'", "timestamptz")}::date, x.${d("openedOn")}),
    ${d("closedAt")} = case when x.${d("outcome")} <> 'open' then coalesce(${castOrNull("v_data ->> 'closedAt'", "timestamptz")}, x.${d("closedAt")}) end
  where x.${d("id")} = v_id
    and (x.${d("openedOn")} is distinct from coalesce(${castOrNull("v_data ->> 'openedOn'", "timestamptz")}::date, x.${d("openedOn")})
      or (x.${d("outcome")} <> 'open' and x.${d("closedAt")} is distinct from coalesce(${castOrNull("v_data ->> 'closedAt'", "timestamptz")}, x.${d("closedAt")})));
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select x.${d("updatedAt")} from ${t("deals")} x where x.${d("id")} = v_id), 'warnings', v_warnings);
end;
$$;
${serviceGrant(`${fn("import_deal")}(uuid, jsonb, text)`)}

create or replace function ${fn("deal_updated_at")}(subject_id text)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select x.${d("updatedAt")} from ${t("deals")} x
  where x.${d("id")} = better_supabase.try_column_type(deal_updated_at.subject_id, (null::${t("deals")}).${d("id")})
$$;
${serviceGrant(`${fn("deal_updated_at")}(text)`)}
`;
}

/** What `contributes.imports` adds for deals. */
export function dealImportTargets(
  own: BlockSqlContext,
): readonly ImportTargetContribution[] {
  if (own.mode === "custom") {
    return [];
  }

  return [
    {
      entity: "deal",
      dependsOn: ["party", "pipeline", "pipeline_stage"],
      subjectType: "deal",
      write: plain(own.fn("import_deal")),
      updatedAt: plain(own.fn("deal_updated_at")),
      refs: {
        company: "party",
        person: "party",
        pipeline: "pipeline",
        stage: "pipeline_stage",
      },
    },
  ];
}
