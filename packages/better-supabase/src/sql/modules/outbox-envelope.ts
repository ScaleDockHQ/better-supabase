import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { CAUSE_SETTINGS } from "../../core/event-cause-sql.ts";
import { CAUSE_HEADERS } from "../../core/event-cause.ts";
import { tryColumnType } from "../column-type.ts";

/**
 * The envelope columns next to the trace context (ADR 1420), all null on a row
 * from before version 8: the version of the event's schema, the id of the event
 * that caused this one and the id of the chain both belong to.
 */
const ENVELOPE_COLUMNS = [
  ["schemaVersion", "schema_version", "integer"],
  ["causation", "causation_id", "text"],
  ["correlation", "correlation_id", "text"],
] as const;

/** The longest causation or correlation id, in characters. */
const CAUSE_LIMIT = 200;

/** The envelope columns the events table has, as `create table` lines. */
export function envelopeColumns(ctx: BlockSqlContext): readonly string[] {
  return ENVELOPE_COLUMNS.filter(([logical]) => ctx.has("events", logical)).map(
    ([logical, , type]) => `${ctx.col("events", logical)} ${type}`,
  );
}

/** The envelope keys of `eventJson`, each starting with a comma. */
export function envelopeJson(ctx: BlockSqlContext, row: string): string {
  return ENVELOPE_COLUMNS.filter(([logical]) => ctx.has("events", logical))
    .map(
      ([logical, key]) => `,
    '${key}', ${row}.${ctx.col("events", logical)}`,
    )
    .join("");
}

function causeOf(argument: string, kind: "causation" | "correlation"): string {
  return `left(coalesce(
    nullif(btrim(${argument}), ''),
    nullif(current_setting('${CAUSE_SETTINGS[kind]}', true), ''),
    case when v_service then nullif(btrim(v_headers ->> '${CAUSE_HEADERS[kind]}'), '') end
  ), ${String(CAUSE_LIMIT)})`;
}

/** What `emit_event` adds for the envelope columns. */
export function envelopeSql(ctx: BlockSqlContext): {
  readonly declare: string;
  readonly resolve: string;
  readonly insert: readonly (readonly [string, string])[];
} {
  const events = ctx.table("events");
  const e = (logical: string): string => ctx.col("events", logical);

  const values = {
    schemaVersion: "schema_version",
    causation: "v_causation",
    correlation: "v_correlation",
  } as const;

  return {
    declare: `
  v_causation text := ${causeOf("causation_id", "causation")};
  v_correlation text := ${causeOf("correlation_id", "correlation")};`,
    // The chain an event joins is its cause's: the cause's own correlation id,
    // or the cause itself when it started one.
    resolve: ctx.has("events", "correlation")
      ? `
  if v_correlation is null and v_causation is not null then
    select coalesce(e.${e("correlation")}, e.${e("id")}::text) into v_correlation from ${events} e
    where e.${e("id")} = ${tryColumnType(events, ctx.colName("events", "id"), "v_causation")};
  end if;`
      : "",
    insert: ENVELOPE_COLUMNS.filter(([logical]) =>
      ctx.has("events", logical),
    ).map(([logical]) => [e(logical), values[logical]] as const),
  };
}

export const ENVELOPE_UPGRADE: BlockSqlUpgrade = {
  from: 7,
  description:
    "Adds the schema version, the causation id and the correlation id to the events table. They stay null on events stored before, which relay as version 1 of their type and as the start of their own chain.",
  sql: (ctx) =>
    ctx.owns("events")
      ? envelopeColumns(ctx)
          .map(
            (column) =>
              `alter table ${ctx.table("events")} add column if not exists ${column};`,
          )
          .join("\n")
      : "",
};
