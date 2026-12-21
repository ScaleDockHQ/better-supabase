import type { BlockSqlContext } from "../context.ts";
import type { Subject } from "../subjects.ts";

import { fail, userGrant } from "../shared.ts";
import { subjectReadable } from "../subjects.ts";
import { fieldReadGate } from "./custom-fields-guard.ts";

/** The most distinct subject ids one batch read accepts. */
export const MAX_BATCH_SUBJECTS = 200;

const FN = "get_field_values_for_subjects";

interface BatchFunctionSpec {
  readonly ctx: BlockSqlContext;
  readonly dropSignature?: string;
  readonly extraParam: string;
  readonly extraGrantType: string;
  readonly volatility: "stable" | "volatile";
  readonly comment: string;
  readonly readGate: string;
  readonly groupedSql: string;
  readonly inlineAudited: boolean;
}

function renderBatchFunction(spec: BatchFunctionSpec): string {
  const { ctx } = spec;
  const fn = ctx.fn(FN);
  const logRead = ctx.read(`${FN}.subject_type`, "v_subject", FN);
  const needsLog = logRead !== "";
  const needsSubjectVar = needsLog || spec.inlineAudited;

  const declarations = [
    "  v_ids text[];",
    "  v_values jsonb;",
    ...(spec.inlineAudited ? ["  v_audited jsonb;", "  v_read jsonb;"] : []),
    ...(needsLog ? ["  v_nonempty text[];"] : []),
    ...(needsSubjectVar ? ["  v_subject text;"] : []),
  ].join("\n");

  const selectColumns = [
    "coalesce(jsonb_object_agg(req.id, coalesce(g.items, '[]'::jsonb)), '{}'::jsonb)",
    ...(spec.inlineAudited
      ? [
          "jsonb_object_agg(g.subject_id, g.read_ids) filter (where g.read_ids is not null)",
        ]
      : []),
    ...(needsLog
      ? [
          "coalesce(array_agg(g.subject_id order by g.subject_id) filter (where g.subject_id is not null), '{}'::text[])",
        ]
      : []),
  ].join(",\n    ");

  const intoTargets = [
    "v_values",
    ...(spec.inlineAudited ? ["v_audited"] : []),
    ...(needsLog ? ["v_nonempty"] : []),
  ].join(", ");

  const inlineAuditBlock = spec.inlineAudited
    ? `
  if v_audited is not null then
    for v_subject, v_read in select e.key, e.value from jsonb_each(v_audited) e order by e.key loop
      ${ctx.audit({
        type: "field_value.viewed",
        payload: `jsonb_build_object('organizationId', ${FN}.tenant, 'subjectType', ${FN}.subject_type, 'subjectId', v_subject, 'ids', v_read)`,
        subject: `'field-values/' || v_subject`,
        tenant: `${FN}.tenant`,
        audit: {
          category: "read",
          targetType: "field_value",
          recordId: "v_subject",
          summary: `'Read ' || jsonb_array_length(v_read)::text || ' protected field value(s) of ' || ${FN}.subject_type`,
        },
      })}
    end loop;
  end if;`
    : "";

  const logBlock = needsLog
    ? `
  if cardinality(v_nonempty) > 0 then
    foreach v_subject in array v_nonempty loop
      ${logRead}
    end loop;
  end if;`
    : "";

  const drop =
    spec.dropSignature === undefined
      ? ""
      : `drop function if exists ${fn}(${spec.dropSignature});\n`;

  return `
${spec.comment}
${drop}create or replace function ${fn}(tenant ${ctx.idType}, subject_type text, subject_ids text[]${spec.extraParam})
returns jsonb
language plpgsql
${spec.volatility}
security definer
set search_path = ''
as $$
declare
${declarations}
begin
  select coalesce(array_agg(s.id), '{}'::text[]) into v_ids
  from (
    select distinct u as id
    from unnest(coalesce(${FN}.subject_ids, '{}'::text[])) u
    where u is not null
    limit ${String(MAX_BATCH_SUBJECTS + 1)}
  ) s;
  if cardinality(v_ids) > ${String(MAX_BATCH_SUBJECTS)} then
    ${fail("CUSTOM_FIELD_INVALID", `at most ${String(MAX_BATCH_SUBJECTS)} distinct subject ids per batch`, "22023")}
  end if;
  if cardinality(v_ids) = 0 then
    return '{}'::jsonb;
  end if;
  with requested(id) as (
    select u from unnest(v_ids) u
  ),
  allowed as materialized (
    select req.id
    from requested req
    where auth.role() = 'service_role'
      or ${spec.readGate}
  ),
  grouped as (
${spec.groupedSql}
  )
  select
    ${selectColumns}
  into ${intoTargets}
  from requested req
  left join grouped g on g.subject_id = req.id;${inlineAuditBlock}${logBlock}
  return v_values;
end;
$$;
${userGrant(`${fn}(${ctx.idType}, text, text[]${spec.extraGrantType})`)}
`;
}

/**
 * `get_field_values_for_subjects` for the normalized and inline layouts.
 * Normalized rows carry definition metadata and always exclude sensitive and
 * encrypted fields without decrypting; inline rows keep `{ id, text }`.
 */
export function normalizedBatchValues(
  ctx: BlockSqlContext,
  args: {
    readonly definitions: string;
    readonly values: string;
    readonly subjects: readonly (readonly [string, Subject])[];
    readonly recordSubjects: readonly (readonly [string, Subject])[];
    readonly readAccess: "tenant" | "record";
    readonly read: string;
    readonly inline: boolean;
    readonly ranked: boolean;
    readonly rank: string;
    readonly perEntity: boolean;
    readonly entityColumn?: string | undefined;
    readonly scopeCheck?: string | undefined;
    readonly audited: boolean;
  },
): string {
  const { definitions, values, subjects, recordSubjects, readAccess, read } =
    args;

  const v = (logical: string): string => ctx.col("values", logical);
  const d = (logical: string): string => ctx.col("definitions", logical);
  const definitionOn = !args.inline && ctx.has("values", "definition");
  const inlineAudited = !definitionOn && args.audited;

  const readGate = fieldReadGate(
    `${FN}.subject_type`,
    recordSubjects,
    readAccess === "record" && recordSubjects.length === subjects.length,
    {
      record: subjectReadable(ctx, recordSubjects, {
        type: `${FN}.subject_type`,
        id: "req.id",
        tenant: `${FN}.tenant`,
      }),
      tenant: ctx.scope.can(`${FN}.tenant`, read),
    },
  );

  let groupedSql: string;

  if (definitionOn) {
    const plainDefinition = [
      `not coalesce(d.${d("sensitive")}, false)`,
      ...(ctx.has("definitions", "encrypted")
        ? [`not coalesce(d.${d("encrypted")}, false)`]
        : []),
    ].join(" and ");

    const order = args.ranked
      ? `d.${args.rank} collate "C", d.${d("key")}, v.${v("id")}`
      : `d.${d("key")}, v.${v("id")}`;

    const entityCol = args.entityColumn ?? "legal_entity_id";

    const fromValues = args.perEntity
      ? `(
      select distinct on (x.${v("subjectId")}, x.${v("definition")}) x.*
      from allowed a_le
      join ${values} x
        on x.${v("tenant")} = ${FN}.tenant
       and x.${v("subjectType")} = ${FN}.subject_type
       and x.${v("subjectId")} = a_le.id
      where x.${entityCol} is null
         or x.${entityCol} = ${FN}.legal_entity
      order by x.${v("subjectId")}, x.${v("definition")}, x.${entityCol} nulls last
    ) v
    join allowed a on a.id = v.${v("subjectId")}`
      : `allowed a
    join ${values} v
      on v.${v("tenant")} = ${FN}.tenant
     and v.${v("subjectType")} = ${FN}.subject_type
     and v.${v("subjectId")} = a.id`;

    const scopeFilter =
      args.scopeCheck === undefined ? "" : `\n      and ${args.scopeCheck}`;

    groupedSql = `    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object(
          'id', v.${v("id")},
          'text', v.${v("valueText")},
          'definitionId', d.${d("id")},
          'key', d.${d("key")},
          'label', d.${d("label")},
          'type', d.${d("type")}${args.ranked ? `,\n          'rank', d.${args.rank}` : ""}
        )
        order by ${order}
      ) as items
    from ${fromValues}
    join ${definitions} d
      on d.${d("id")} = v.${v("definition")}
     and d.${d("tenant")} = ${FN}.tenant
     and d.${d("entity")} = ${FN}.subject_type
    where ${plainDefinition}${scopeFilter}
    group by a.id`;
  } else {
    groupedSql = `    select
      a.id as subject_id,
      jsonb_agg(
        jsonb_build_object('id', v.${v("id")}, 'text', v.${v("valueText")})
        order by v.${v("id")}
      ) as items${inlineAudited ? `,\n      jsonb_agg(v.${v("id")} order by v.${v("id")}) as read_ids` : ""}
    from allowed a
    join ${values} v
      on v.${v("tenant")} = ${FN}.tenant
     and v.${v("subjectType")} = ${FN}.subject_type
     and v.${v("subjectId")} = a.id
    group by a.id`;
  }

  return renderBatchFunction({
    ctx,
    dropSignature: `${ctx.idType}, text, text[]${args.perEntity ? "" : ", uuid"}`,
    extraParam: args.perEntity ? ", legal_entity uuid default null" : "",
    extraGrantType: args.perEntity ? ", uuid" : "",
    volatility: inlineAudited ? "volatile" : ctx.readVolatility(),
    comment: definitionOn
      ? "-- Plain custom field values with definition metadata for up to 200 distinct\n-- subjects of one type, keyed by subject id. Sensitive and encrypted fields are\n-- excluded for every caller."
      : "-- Inline custom field values for up to 200 distinct subjects of one type,\n-- keyed by subject id.",
    readGate,
    groupedSql,
    inlineAudited,
  });
}

/** `get_field_values_for_subjects` for the keyed layout. */
export function keyedBatchValues(
  ctx: BlockSqlContext,
  args: {
    readonly values: string;
    readonly subjects: readonly (readonly [string, Subject])[];
    readonly recordSubjects: readonly (readonly [string, Subject])[];
    readonly allRecordRead: boolean;
    readonly readPermission: (type: string, tenant: string) => string;
    readonly subjectMatch: (alias: string, type: string, id: string) => string;
    readonly rowJson: (alias: string) => string;
    readonly order: string;
  },
): string {
  const c = (logical: string): string => ctx.col("values", logical);

  const canRead = ctx.installed("subjects")
    ? ` and coalesce(${ctx.of("subjects").fn("can_subject")}(${FN}.subject_type, req.id, 'read'), false)`
    : "";

  const readGate = fieldReadGate(
    `${FN}.subject_type`,
    args.recordSubjects,
    args.allRecordRead,
    {
      record: `(${subjectReadable(
        ctx,
        args.allRecordRead ? args.subjects : args.recordSubjects,
        { type: `${FN}.subject_type`, id: "req.id", tenant: `${FN}.tenant` },
      )})${canRead}`,
      tenant: args.readPermission(`${FN}.subject_type`, `${FN}.tenant`),
    },
  );

  const groupedSql = `    select
      a.id as subject_id,
      jsonb_agg(${args.rowJson("v")} order by ${args.order}) as items
    from allowed a
    join ${args.values} v
      on v.${c("tenant")} = ${FN}.tenant
     and ${args.subjectMatch("v", `${FN}.subject_type`, "a.id")}
    group by a.id`;

  return renderBatchFunction({
    ctx,
    extraParam: "",
    extraGrantType: "",
    volatility: ctx.readVolatility(),
    comment:
      "-- Keyed custom field values for up to 200 distinct subjects of one type,\n-- keyed by subject id, in rank order (then by key).",
    readGate,
    groupedSql,
    inlineAudited: false,
  });
}
