-- open_approval names the pending index as its conflict target: a second
-- pending request for the same subject and action is APPROVAL_PENDING, and any
-- other unique violation raises as itself instead of reading as one.
begin;
insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-000000f50002', 'Other', 'other-approval-conflict');
insert into public.memberships (organization_id, user_id, role)
select '00000000-0000-4000-8000-000000f50002', '00000000-0000-4000-8000-0000000000a1', r.id
from better_supabase.roles r where r.key = 'owner';
insert into public.subscriptions (organization_id, plan_key, status, current_period_end)
values ('00000000-0000-4000-8000-000000f50002', 'pro', 'active', now() + interval '18 days');
create unique index approval_conflict_probe_uq on better_supabase.approval_requests (subject_id)
  where action = 'probe';
select plan(3);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select lives_ok(
  $$select api.request_approval('00000000-0000-4000-8000-000000000001', 'customer',
    '00000000-0000-4000-8000-00000000f5c1', 'probe',
    policy => '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a2"]},"required":1}]}'::jsonb,
    requested_by => '00000000-0000-4000-8000-0000000000a1')$$,
  'the first pending request is filed'
);
select throws_ok(
  $$select api.request_approval('00000000-0000-4000-8000-000000000001', 'customer',
    '00000000-0000-4000-8000-00000000f5c1', 'probe',
    policy => '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a2"]},"required":1}]}'::jsonb,
    requested_by => '00000000-0000-4000-8000-0000000000a1')$$,
  '23505',
  'this record already has a pending request for that action',
  'a second pending request for the same subject and action is APPROVAL_PENDING'
);
select throws_ok(
  $$select api.request_approval('00000000-0000-4000-8000-000000f50002', 'customer',
    '00000000-0000-4000-8000-00000000f5c1', 'probe',
    policy => '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a2"]},"required":1}]}'::jsonb,
    requested_by => '00000000-0000-4000-8000-0000000000a1')$$,
  '23505',
  'duplicate key value violates unique constraint "approval_conflict_probe_uq"',
  'another unique index raises its own violation'
);

select * from finish();
rollback;
