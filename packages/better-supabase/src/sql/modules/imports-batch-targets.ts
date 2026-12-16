/**
 * The shared parts of a built-in batch target (ADR 1217): a batch function
 * writes the items its set-based statement accepts and hands every other item
 * to the entity's one-row `write`, so an update, a refused item or an edge the
 * statement doesn't cover answers exactly as the one-row path does.
 */
import type { BlockSqlContext } from "../context.ts";

import { activeMembership } from "../shared.ts";

/** The declarations every batch function starts with. */
export const BATCH_DECLARE: string = `  v_done jsonb[] := array_fill(null::jsonb, array[jsonb_array_length(items)]);
  v_row record;
  v_call jsonb;
  v_message text;
  v_hint text;`;

/**
 * The loop that writes each item the set-based statement left, through `write`,
 * and answers with the array the import loop reads: one entry per item, either
 * what `write` returned or `{ "error": { code, message } }`.
 */
export function batchRest(write: string): string {
  return `  for v_i in 1 .. jsonb_array_length(items) loop
    if v_done[v_i] is null then
      v_call := items -> (v_i - 1);
      begin
        v_done[v_i] := ${write}(run, v_call, nullif(v_call ->> 'subjectId', ''));
      exception when others then
        get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
        v_done[v_i] := jsonb_build_object('error', jsonb_build_object('code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
      end;
    end if;
  end loop;
  return to_jsonb(v_done);`;
}

/** Text that casts to `type`, or null; `pg_input_is_valid` never raises. */
export function castOrNull(text: string, type: string): string {
  return `case when pg_input_is_valid(coalesce(${text}, ''), '${type}') then (${text})::${type} end`;
}

/**
 * PL/pgSQL that sets `target` (a uuid variable) to the owner an import item
 * names: `ownerId`, or the user whose email is `ownerEmail`. Either must be a
 * member of `tenant`; otherwise `target` stays null and the item gets the
 * warning `IMPORT_OWNER_UNKNOWN` on `v_warnings`.
 */
export function importOwnerSql(
  memberships: {
    readonly table: string;
    readonly tenant: string;
    readonly user: string;
    readonly active: string;
  },
  data: string,
  tenant: string,
  target: string,
): string {
  const { table, tenant: tenantColumn, user, active } = memberships;

  return `
  if nullif(${data} ->> 'ownerId', '') is not null or nullif(${data} ->> 'ownerEmail', '') is not null then
    ${target} := ${castOrNull(`${data} ->> 'ownerId'`, "uuid")};
    if ${target} is null then
      select u.id into ${target} from auth.users u where lower(u.email) = lower(btrim(${data} ->> 'ownerEmail')) limit 1;
    end if;
    if ${target} is null or not exists (select 1 from ${table} om where om.${tenantColumn} = ${tenant} and om.${user} = ${target}${active}) then
      ${target} := null;
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_OWNER_UNKNOWN', 'message', 'the owner is not a member of this organization'));
    end if;
  end if;`;
}

/**
 * The memberships table an import owner must be a member of, for
 * `importOwnerSql`.
 */
export function ownerMemberships(ctx: BlockSqlContext): {
  readonly table: string;
  readonly tenant: string;
  readonly user: string;
  readonly active: string;
} {
  const members = ctx.of("memberships");

  return {
    table: members.table("memberships"),
    tenant: members.col("memberships", "tenant"),
    user: members.col("memberships", "user"),
    active: activeMembership(ctx, "om"),
  };
}
