import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { ACTOR_FIELDS } from "./state-machine-options.ts";

/** The actor `transition()` passes to the trigger: name, email, ip, userAgent. */
export const ACTOR_SETTING = "better_supabase.transition_actor";

/** The reason `transition()` was called with, as SQL. */
export const REASON =
  "nullif(current_setting('better_supabase.transition_reason', true), '')";

/**
 * The acting user: the signed-in user, else the actor's `id`, which the service
 * role passes for the user it acts for.
 */
export const ACTOR_ID: string = `coalesce(auth.uid(), nullif(nullif(current_setting('${ACTOR_SETTING}', true), '')::jsonb ->> 'id', '')::uuid)`;

/** One field of the actor `transition()` passed, as text SQL. */
export function actorText(field: string): string {
  const text = `nullif(nullif(current_setting('${ACTOR_SETTING}', true), '')::jsonb ->> ${sqlString(field)}, '')`;

  return field === "email" ? `lower(${text})` : text;
}

/** One field of the actor `transition()` passed, as SQL of its column type. */
function actorField(field: string): string {
  return field === "ip" ? `${actorText(field)}::inet` : actorText(field);
}

/** A status change as SQL expressions; `from` and `to` are text. */
export interface HistoryRow {
  /** The machine's name. */
  readonly name: string;
  readonly tenant: string;
  /** The record's id as text. */
  readonly id: string;
  readonly from: string;
  readonly to: string;
  /** Defaults to the reason `transition()` was called with. */
  readonly reason?: string;
}

/** The insert into `status_history`. `ctx` is the state-machine block's. */
export function historyInsert(ctx: BlockSqlContext, row: HistoryRow): string {
  const h = (column: string): string => ctx.col("history", column);

  const columns: [string, string][] = [
    [h("tenant"), row.tenant],
    [h("subjectType"), sqlString(row.name)],
    [h("subjectId"), row.id],
    [h("fromStatus"), ctx.cast("history", "fromStatus", row.from)],
    [h("toStatus"), ctx.cast("history", "toStatus", row.to)],
    [h("actor"), ACTOR_ID],
    [h("reason"), row.reason ?? REASON],
    ...ACTOR_FIELDS.flatMap(([key, field]): [string, string][] =>
      ctx.has("history", key) ? [[h(key), actorField(field)]] : [],
    ),
  ];

  return `insert into ${ctx.table("history")} (${columns.map(([column]) => column).join(", ")})
        values (${columns.map(([, value]) => value).join(", ")});`;
}
