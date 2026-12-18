import type { BlockSqlContext } from "../context.ts";

import { loadRecordUnguarded } from "../record-guard.ts";

/** Renders `outbox_replay_dead_letter(consumer, dead_position)` (B5). */
export function outboxReplayDeadLetterSql(
  ctx: BlockSqlContext,
  deadTable: string,
  eventsTable: string,
  deadCol: (logical: string) => string,
  eventCol: (logical: string) => string,
  hasSubject: boolean,
): string {
  return `
-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function ${ctx.fn("outbox_replay_dead_letter")}(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${deadTable}%rowtype;
  v_ev jsonb;
begin
  ${loadRecordUnguarded(
    `delete from ${deadTable} d
    where d.${deadCol("consumer")} = outbox_replay_dead_letter.consumer
      and d.${deadCol("position")} = outbox_replay_dead_letter.dead_position
    returning * into v_row;`,
    "return false;",
    "service caller",
  )}
  v_ev := v_row.${deadCol("event")};
  insert into ${eventsTable} (${eventCol("type")}, ${eventCol("payload")}${hasSubject ? `, ${eventCol("subject")}` : ""})
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb)${hasSubject ? `, v_ev ->> 'subject'` : ""}
  );
  return true;
end;
$$;`;
}
