-- A member who left the organization keeps their employee and time rows, but
-- no longer stops a timer, reads their running timers or withdraws a
-- submitted week there: those functions check time_entries.track as starting
-- a timer does.
begin;
insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-000000f30001', 'Acme', 'acme-former-member');
insert into public.memberships (organization_id, user_id, role)
select '00000000-0000-4000-8000-000000f30001', m.user_id, r.id
from (values ('00000000-0000-4000-8000-0000000000a1'::uuid, 'owner'),
             ('00000000-0000-4000-8000-0000000000a2'::uuid, 'member')) m (user_id, role)
join better_supabase.roles r on r.key = m.role;
insert into public.subscriptions (organization_id, plan_key, status, current_period_end)
values ('00000000-0000-4000-8000-000000f30001', 'pro', 'active', now() + interval '18 days');
select plan(6);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f30001"}}',
  true
);
set local role authenticated;

select set_config('t.sheet', better_supabase.submit_timesheet(
  '00000000-0000-4000-8000-000000f30001', (current_date - 14)
) ->> 'id', true);
select lives_ok(
  $$select better_supabase.start_timer('00000000-0000-4000-8000-000000f30001')$$,
  'a member starts a timer'
);
select isnt(
  better_supabase.running_timer('00000000-0000-4000-8000-000000f30001'),
  null,
  'the member reads their running timer'
);

reset role;
delete from public.memberships
where organization_id = '00000000-0000-4000-8000-000000f30001'
  and user_id = '00000000-0000-4000-8000-0000000000a2';
set local role authenticated;

select throws_ok(
  $$select better_supabase.stop_timer('00000000-0000-4000-8000-000000f30001')$$,
  '42501',
  'not allowed to track time here',
  'a former member cannot stop the timer'
);
select is(
  better_supabase.running_timer('00000000-0000-4000-8000-000000f30001'),
  null,
  'a former member reads no running timer'
);
select is(
  better_supabase.running_timers('00000000-0000-4000-8000-000000f30001'),
  '[]'::jsonb,
  'a former member reads no running timers'
);
select throws_ok(
  format($$select better_supabase.withdraw_timesheet(%L)$$, current_setting('t.sheet')),
  '42501',
  'not allowed to withdraw this timesheet',
  'a former member cannot withdraw their submitted week'
);

select * from finish();
rollback;
