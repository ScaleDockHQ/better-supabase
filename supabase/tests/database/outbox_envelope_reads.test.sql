-- The cause and the chain of an event name other events, which a reader may not
-- be allowed to see, so only the service role reads them.
begin;
select plan(6);

select ok(
  not has_column_privilege(r, 'better_supabase.outbox_events', c, 'select'),
  format('%s cannot read outbox_events.%s', r, c)
)
from unnest(array['anon', 'authenticated']) r
cross join unnest(array['schema_version', 'causation_id', 'correlation_id']) c;

select * from finish();
rollback;
