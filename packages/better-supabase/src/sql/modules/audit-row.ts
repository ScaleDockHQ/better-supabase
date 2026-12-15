import type { BlockSqlContext } from "../context.ts";

import { auditWrite } from "./audit-values.ts";

/** The audited row's key columns, joined with commas, from `row_data`. */
export const RECORD_KEY =
  "(select string_agg(row_data ->> k.name, ',' order by k.ord) from unnest(entry.key_columns) with ordinality k(name, ord))";

/**
 * True when an admin acts as the user: a support session or an impersonation.
 * An agent or OAuth client in `act` is an actor, never an impersonator.
 */
export const IMPERSONATING =
  "coalesce(auth.jwt() -> 'act' ->> 'kind', '') in ('support', 'impersonation')";

/**
 * The entry's metadata: `{ actor: { kind, id, clientId } }` when an agent, an
 * OAuth client or an admin acts for the user, from the token's `act` chain and
 * `client_id`, and `{}` when the user acts alone. An `act` without `kind` is an
 * OAuth delegation chain, as `actorOf` reads it.
 */
export const ACTOR_METADATA = `case when auth.jwt() -> 'act' is not null or nullif(auth.jwt() ->> 'client_id', '') is not null
      then jsonb_build_object('actor', jsonb_strip_nulls(jsonb_build_object(
        'kind', coalesce(auth.jwt() -> 'act' ->> 'kind', 'oauth-client'),
        'id', coalesce(auth.jwt() -> 'act' ->> 'sub', auth.jwt() ->> 'client_id'),
        'clientId', nullif(auth.jwt() ->> 'client_id', ''))))
      else '{}'::jsonb end`;

/**
 * The log columns a change fills, as logical name and SQL value. `expr` is the
 * operation as lower case text and the event kind: the row trigger reads
 * `tg_op`, the statement trigger the `op` of each paired row.
 */
export function rowPairs(
  ctx: BlockSqlContext,
  snapshots: boolean,
  expr: { op: string; kind: string },
  context: readonly (readonly [string, string])[],
): (readonly [string, string])[] {
  return [
    ["table", "tg_table_schema || '.' || tg_table_name"],
    ["record", RECORD_KEY],
    ["op", expr.op],
    ...(snapshots
      ? ([
          ["old", "old_row"],
          ["new", "new_row"],
        ] as const)
      : []),
    ["changed", "changed_columns"],
    ["actor", "coalesce(auth.uid(), better_supabase.acting_member())"],
    ["actorRole", "coalesce(auth.jwt() ->> 'role', current_user)"],
    ["tenant", "row_tenant"],
    [
      "impersonatedBy",
      `case when ${IMPERSONATING} and auth.jwt() -> 'act' ->> 'sub' ~ '^[0-9a-f-]{36}$' then (auth.jwt() -> 'act' ->> 'sub')::uuid end`,
    ],
    [
      "impersonationReason",
      `case when ${IMPERSONATING} then auth.jwt() -> 'act' ->> 'reason' end`,
    ],
    ["metadata", ACTOR_METADATA],
    [
      "supportSession",
      `case when ${IMPERSONATING} and auth.jwt() -> 'act' ->> 'session_id' ~ '^[0-9a-f-]{36}$' then (auth.jwt() -> 'act' ->> 'session_id')::uuid end`,
    ],
    [
      "eventType",
      `coalesce(entry.event_prefix, tg_table_name) || '.' || ${expr.kind}`,
    ],
    [
      "category",
      auditWrite(ctx, "category", "coalesce(entry.category, 'data')"),
    ],
    ["outcome", auditWrite(ctx, "outcome", "'success'")],
    ["source", auditWrite(ctx, "source", "'database'")],
    ["targetType", "coalesce(entry.target_type, tg_table_name)"],
    ...context,
  ];
}
