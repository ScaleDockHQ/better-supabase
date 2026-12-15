import type { BlockSqlContext } from "./context.ts";

import { sqlIdent } from "../core/template.ts";
import {
  actorApprovalForbidden,
  ensureCheck,
  SERVICE_CALLER,
} from "./shared.ts";

/**
 * The columns that say a model wrote a row's text, by logical name. A table has
 * all four or none, since a marker without its model or its time says nothing.
 */
export const AI_ORIGIN_COLUMNS = {
  aiModel: "ai_model",
  aiGeneratedAt: "ai_generated_at",
  aiReviewedBy: "ai_reviewed_by",
  aiReviewedAt: "ai_reviewed_at",
} as const;

/** The logical names, for a module's `optional` list. */
export const AI_ORIGIN_OPTIONAL: readonly string[] =
  Object.keys(AI_ORIGIN_COLUMNS);

export interface AiOriginSql {
  /** Whether the table has the columns. */
  readonly on: boolean;
  /** The statements that add the columns, their check and index to the table. */
  readonly ddl: string;
  /** The variables `assign` fills, for a `declare` section. */
  readonly declare: string;
  /**
   * The statements that read `attrs.aiOrigin` over the row `old` into the
   * variables. `changed` is the condition under which the text differs, which
   * drops an earlier review.
   */
  readonly assign: (input: {
    readonly attrs: string;
    readonly old: string;
    readonly changed: string;
  }) => string;
  /** The columns and the variables to write to them, in one order. */
  readonly writes: readonly (readonly [column: string, value: string])[];
  /** The marker of a row as JSON, or null. */
  readonly json: (row: string) => string;
  /** The same for anonymous readers: no model and no reviewer. */
  readonly publicJson: (row: string) => string;
}

/**
 * The AI-origin marker of a module's text table. `invalid` is the statement
 * that raises the module's own error.
 */
export function aiOriginSql(
  ctx: BlockSqlContext,
  table: string,
  invalid: (message: string) => string,
): AiOriginSql {
  const on = AI_ORIGIN_OPTIONAL.every((column) => ctx.has(table, column));

  if (!on) {
    return {
      on,
      ddl: "",
      declare: "",
      assign: ({ attrs }) => `
  if jsonb_typeof(${attrs} -> 'aiOrigin') is distinct from 'null' and ${attrs} ? 'aiOrigin' then
    ${invalid("the table has no AI origin columns")}
  end if;`,
      writes: [],
      json: () => "null::jsonb",
      publicJson: () => "null::jsonb",
    };
  }

  const c = (column: keyof typeof AI_ORIGIN_COLUMNS): string =>
    ctx.col(table, column);

  const name = (suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  const target = ctx.table(table);

  return {
    on,
    ddl: `
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table ${target}
  add column if not exists ${c("aiModel")} text check (length(${c("aiModel")}) between 1 and 200),
  add column if not exists ${c("aiGeneratedAt")} timestamptz,
  add column if not exists ${c("aiReviewedBy")} uuid references auth.users (id) on delete set null,
  add column if not exists ${c("aiReviewedAt")} timestamptz;
${ensureCheck(target, `bsb_${ctx.tableName(table).name}_ai_origin_check`, `(${c("aiModel")} is null) = (${c("aiGeneratedAt")} is null) and (${c("aiReviewedAt")} is null or ${c("aiModel")} is not null) and (${c("aiReviewedBy")} is null or ${c("aiReviewedAt")} is not null)`)}
create index if not exists ${name("ai_reviewed_by_idx")} on ${target} (${c("aiReviewedBy")}) where ${c("aiReviewedBy")} is not null;
`,
    declare: `
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;`,
    assign: ({ attrs, old, changed }) => `
  v_ai_origin := ${attrs} -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), ${old}.${c("aiModel")});
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, ${old}.${c("aiGeneratedAt")});
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (${changed})
      and v_ai_model is not distinct from ${old}.${c("aiModel")}
      and v_ai_generated_at is not distinct from ${old}.${c("aiGeneratedAt")} then
      v_ai_reviewed_by := ${old}.${c("aiReviewedBy")};
      v_ai_reviewed_at := ${old}.${c("aiReviewedAt")};
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if ${SERVICE_CALLER} or auth.uid() is null then
        ${invalid("only a signed-in person records a review of generated text")}
      end if;
      ${actorApprovalForbidden()}
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      ${invalid("aiOrigin needs a model of 1 to 200 characters and a generatedAt")}
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    ${invalid("aiOrigin is an object or null")}
  end if;`,
    writes: [
      [c("aiModel"), "v_ai_model"],
      [c("aiGeneratedAt"), "v_ai_generated_at"],
      [c("aiReviewedBy"), "v_ai_reviewed_by"],
      [c("aiReviewedAt"), "v_ai_reviewed_at"],
    ],
    json: (row) =>
      `case when ${row}.${c("aiModel")} is not null then jsonb_strip_nulls(jsonb_build_object('model', ${row}.${c("aiModel")}, 'generatedAt', ${row}.${c("aiGeneratedAt")}, 'reviewedBy', ${row}.${c("aiReviewedBy")}, 'reviewedAt', ${row}.${c("aiReviewedAt")})) end`,
    publicJson: (row) =>
      `case when ${row}.${c("aiModel")} is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', ${row}.${c("aiGeneratedAt")}, 'reviewedAt', ${row}.${c("aiReviewedAt")})) end`,
  };
}
