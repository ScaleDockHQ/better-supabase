-- Only the service role names who made a status change: a signed-in caller's
-- actor keeps only ip and userAgent, so nobody records a change as a customer
-- or a colleague.
-- The before_status_transition hook below reports the actor the history
-- trigger would read. Ann (…a1) owns Acme (…0001).
begin;
select plan(3);

create function public.before_status_transition(subject_type text, subject_id text, to_status text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'actor=%', coalesce(nullif(current_setting('better_supabase.transition_actor', true), ''), 'none');
end;
$$;
grant execute on function public.before_status_transition(text, text, text) to authenticated, service_role;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.transition('work_item', '00000000-0000-4000-8000-00000000ffff', 'started', null, '{"name":"A customer","email":"customer@example.test"}')$$,
  'P0001',
  'actor=none',
  'a signed-in caller cannot name the actor of a status change'
);
select throws_ok(
  $$select better_supabase.transition('work_item', '00000000-0000-4000-8000-00000000ffff', 'started', null, '{"name":"A customer","ip":"192.0.2.1","userAgent":"ua"}')$$,
  'P0001',
  'actor={"ip": "192.0.2.1", "userAgent": "ua"}',
  'but still passes where the request came from'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select throws_ok(
  $$select better_supabase.transition('work_item', '00000000-0000-4000-8000-00000000ffff', 'started', null, '{"name":"Portal"}')$$,
  'P0001',
  'actor={"name": "Portal"}',
  'the service role still names the actor'
);

select * from finish();
rollback;
