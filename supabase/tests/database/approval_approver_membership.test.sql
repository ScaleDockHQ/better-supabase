-- A pending request is unique per organization, subject and action, so the
-- same subject id in two organizations gets a request in each. A named
-- approver decides only while an active member of the request's organization:
-- once removed, approval_eligible is false and decide_approval refuses them.
-- Ann (…a1) owns Acme (…0001) and Ben (…a2) is a member (supabase/seed.sql).
begin;
insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-000000f40002', 'Other', 'other-approver-membership');
insert into public.memberships (organization_id, user_id, role)
select '00000000-0000-4000-8000-000000f40002', '00000000-0000-4000-8000-0000000000a1', r.id
from better_supabase.roles r where r.key = 'owner';
insert into public.subscriptions (organization_id, plan_key, status, current_period_end)
values ('00000000-0000-4000-8000-000000f40002', 'pro', 'active', now() + interval '18 days');
select plan(7);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select set_config('test.acme', api.request_approval('00000000-0000-4000-8000-000000000001', 'customer',
  '00000000-0000-4000-8000-00000000f4c1', 'approver_probe',
  policy => '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a2"]},"required":1}]}'::jsonb,
  requested_by => '00000000-0000-4000-8000-0000000000a1') ->> 'id', true);
select set_config('test.other', api.request_approval('00000000-0000-4000-8000-000000f40002', 'customer',
  '00000000-0000-4000-8000-00000000f4c1', 'approver_probe',
  policy => '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a2"]},"required":1}]}'::jsonb,
  requested_by => '00000000-0000-4000-8000-0000000000a1') ->> 'id', true);

select isnt(current_setting('test.other'), current_setting('test.acme'),
  'the same subject and action get a pending request in each organization');
select throws_ok(
  $$select api.request_approval('00000000-0000-4000-8000-000000000001', 'customer',
    '00000000-0000-4000-8000-00000000f4c1', 'approver_probe',
    policy => '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a2"]},"required":1}]}'::jsonb,
    requested_by => '00000000-0000-4000-8000-0000000000a1')$$,
  '23505',
  'this record already has a pending request for that action',
  'a second pending request in the same organization is refused'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select ok(better_supabase.approval_eligible(current_setting('test.acme')::uuid),
  'the named approver may decide as a member');
select ok(
  current_setting('test.acme')::uuid in (select better_supabase.approval_eligible_ids()),
  'the set form agrees for the member'
);

reset role;
delete from public.memberships
where organization_id = '00000000-0000-4000-8000-000000000001'
  and user_id = '00000000-0000-4000-8000-0000000000a2';
set local role authenticated;

select ok(not better_supabase.approval_eligible(current_setting('test.acme')::uuid),
  'a removed named approver may no longer decide');
select ok(
  current_setting('test.acme')::uuid not in (select better_supabase.approval_eligible_ids()),
  'the set form agrees for the removed approver'
);
select throws_ok(
  format($$select api.decide_approval(%L, 'approved')$$, current_setting('test.acme')),
  null,
  null,
  'decide_approval refuses a removed named approver'
);

select * from finish();
rollback;
