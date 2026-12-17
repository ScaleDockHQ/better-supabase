import type { BlockSqlContext } from "../context.ts";

import { triggerGrant } from "../shared.ts";

/** Trigger helper for automatic row event emission into the outbox. */
export function outboxTrackingSql(ctx: BlockSqlContext): string {
  const trigger = ctx.trigger("outbox_events");
  const updateTrigger = ctx.trigger("outbox_events_update");
  const run = ctx.fn("outbox_row_event").replaceAll("%", "%%");

  return `
-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function ${ctx.fn("outbox_row_event")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform ${ctx.fn("emit_event")}(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
${triggerGrant(`${ctx.fn("outbox_row_event")}()`)}

create or replace function ${ctx.fn("track_events")}(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists ${trigger.replaceAll("%", "%%")} on %s', target);
  execute format('drop trigger if exists ${updateTrigger.replaceAll("%", "%%")} on %s', target);
  execute format(
    'create trigger ${trigger.replaceAll("%", "%%")} after insert or delete on %s for each row execute function ${run}(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger ${updateTrigger.replaceAll("%", "%%")} after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function ${run}(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function ${ctx.fn("track_events")}(regclass, text, text) from public, anon, authenticated;`;
}
