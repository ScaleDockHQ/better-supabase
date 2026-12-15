-- @bsb-migration reviewed_upgrade 0.111.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- outbox: version 7 to 8. Adds the schema version, the causation id and the correlation id to the events table. They stay null on events stored before, which relay as version 1 of their type and as the start of their own chain.
alter table "better_supabase"."outbox_events" add column if not exists "schema_version" integer;
alter table "better_supabase"."outbox_events" add column if not exists "causation_id" text;
alter table "better_supabase"."outbox_events" add column if not exists "correlation_id" text;

-- state-machine: version 4 to 5. Renames the events the stored automations and webhook endpoints name: status.changed becomes <record>.status_changed. A stored workflow definition with an event trigger keeps the old name: save it again with the new one. Outbox consumers take their types when they register, so change them in your code.
update "better_supabase"."automations" r
set "trigger" = r."subject_type" || '.status_changed'
where r."trigger" = 'status.changed' and r."subject_type" = any ('{work_item,change_request,drive_node,warranty_claim,subscription}'::text[]);
update "better_supabase"."automations" r
set "trigger" = r."subject_type" || '.status_paused'
where r."trigger" = 'status.paused' and r."subject_type" = any ('{work_item,change_request,drive_node,warranty_claim,subscription}'::text[]);
update "better_supabase"."automations" r
set "trigger" = r."subject_type" || '.status_resumed'
where r."trigger" = 'status.resumed' and r."subject_type" = any ('{work_item,change_request,drive_node,warranty_claim,subscription}'::text[]);
update "better_supabase"."automations" r
set "trigger" = r."subject_type" || '.status_flagged'
where r."trigger" = 'status.flagged' and r."subject_type" = any ('{work_item,change_request,drive_node,warranty_claim,subscription}'::text[]);
update "better_supabase"."webhook_endpoints" e
set "event_types" = (
  select array_agg(distinct x.name order by x.name)
  from unnest(e."event_types") t(type)
  cross join lateral unnest(case t.type
      when 'status.changed' then '{work_item.status_changed,change_request.status_changed,drive_node.status_changed,warranty_claim.status_changed,subscription.status_changed}'::text[]
      when 'status.paused' then '{work_item.status_paused,change_request.status_paused,drive_node.status_paused,warranty_claim.status_paused,subscription.status_paused}'::text[]
      when 'status.resumed' then '{work_item.status_resumed,change_request.status_resumed,drive_node.status_resumed,warranty_claim.status_resumed,subscription.status_resumed}'::text[]
      when 'status.flagged' then '{work_item.status_flagged,change_request.status_flagged,drive_node.status_flagged,warranty_claim.status_flagged,subscription.status_flagged}'::text[]
      when 'status.*' then '{work_item.status_changed,work_item.status_paused,work_item.status_resumed,work_item.status_flagged,change_request.status_changed,change_request.status_paused,change_request.status_resumed,change_request.status_flagged,drive_node.status_changed,drive_node.status_paused,drive_node.status_resumed,drive_node.status_flagged,warranty_claim.status_changed,warranty_claim.status_paused,warranty_claim.status_resumed,warranty_claim.status_flagged,subscription.status_changed,subscription.status_paused,subscription.status_resumed,subscription.status_flagged}'::text[]
      else array[t.type]
    end) x(name)
)
where e."event_types" && '{status.*,status.changed,status.paused,status.resumed,status.flagged}'::text[];
