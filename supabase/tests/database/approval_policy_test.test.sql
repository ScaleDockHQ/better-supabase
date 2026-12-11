-- approvals_policy_test dry-runs the tenant policies of a subject type and
-- action (BS-I26). Ann (…a1) owns Acme (…0001) and Ben (…a2) is a member
-- (supabase/seed.sql). The fixture's customer.refund floor asks for nothing.
begin;
select plan(7);

insert into better_supabase.automation_fields (subject_type, field_id, label, type, path, column_type, nullable)
values ('customer', 'amount', 'Amount', 'number', 'amount', 'numeric', true)
on conflict do nothing;

-- Ben, a member without approvals.manage.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund')$$,
  '42501',
  null,
  'a member cannot run the policy test'
);

-- Ann, the owner.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select api.upsert_approval_policy('00000000-0000-4000-8000-000000000001',
  '{"subjectType":"customer","action":"refund","name":"Large refunds",
    "conditions":{"id":"root","type":"group","combinator":"and","rules":[
      {"id":"r1","type":"rule","path":["amount"],"operator":"gt","value":100}]},
    "steps":[{"approvers":{"permission":"approvals.manage"},"required":1}]}');

select is(
  api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund',
    '[{"label":"small","payload":{"amount":50}},{"label":"large","payload":{"amount":500}}]'),
  '[]'::jsonb,
  'a band an approvals.manage holder can decide has no findings'
);

select throws_ok(
  $$select api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund', '{"label":"not a list"}')$$,
  '22023',
  null,
  'probes must be a list'
);

-- The band above 10000 asks a role nobody holds.
select api.upsert_approval_policy('00000000-0000-4000-8000-000000000001',
  '{"subjectType":"customer","action":"refund","name":"Huge refunds",
    "conditions":{"id":"root","type":"group","combinator":"and","rules":[
      {"id":"r1","type":"rule","path":["amount"],"operator":"gt","value":10000}]},
    "steps":[{"approvers":{"role":"auditor"},"required":1}]}');

select is(
  (select jsonb_agg(f -> 'kind' order by f ->> 'probe')
   from jsonb_array_elements(api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund',
     '[{"label":"large","payload":{"amount":500}},{"label":"huge","payload":{"amount":20000}}]')) f),
  '["no_eligible_approver"]'::jsonb,
  'the band above 10000 with no eligible approver is listed'
);
select is(
  (select f ->> 'probe'
   from jsonb_array_elements(api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund',
     '[{"label":"large","payload":{"amount":500}},{"label":"huge","payload":{"amount":20000}}]')) f
   where f ->> 'kind' = 'no_eligible_approver'),
  'huge',
  'the finding names the band'
);

select is(
  (select count(*)::integer
   from jsonb_array_elements(api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund',
     '[{"label":"large","payload":{"amount":500}},{"label":"small","payload":{"amount":50}}]')) f
   where f ->> 'kind' = 'limit_inversion'),
  1,
  'a higher band that needs fewer steps than a lower one is an inversion'
);
select is(
  (select count(*)::integer
   from jsonb_array_elements(api.approvals_policy_test('00000000-0000-4000-8000-000000000001', 'customer', 'refund')) f
   where f ->> 'kind' in ('delegation_cycle', 'expired_delegation')),
  0,
  'no delegation findings without pending requests'
);

select * from finish();
rollback;
