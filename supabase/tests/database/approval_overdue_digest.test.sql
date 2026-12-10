-- approval_overdue_digest lists each overdue request once for each approver who
-- can decide its current step (BS-I26). Ann (…a1) owns Acme (…0001), Ben (…a2)
-- is a member and Cara (…a3) owns Globex (…0002) (supabase/seed.sql).
begin;
select plan(5);


-- A request Ben filed, an old one and a new one, for users Ann may decide.
insert into better_supabase.approval_requests (tenant_id, subject_type, subject_id, action, policy, requested_by, created_at)
values
  ('00000000-0000-4000-8000-000000000001', 'digest', 'old', 'approve',
   '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a1"]},"required":1}],"selfApproval":false}',
   '00000000-0000-4000-8000-0000000000a2', now() - interval '3 days'),
  ('00000000-0000-4000-8000-000000000001', 'digest', 'new', 'approve',
   '{"steps":[{"approvers":{"users":["00000000-0000-4000-8000-0000000000a1"]},"required":1}],"selfApproval":false}',
   '00000000-0000-4000-8000-0000000000a2', now());

set local role service_role;

select is(
  jsonb_array_length(better_supabase.approval_overdue_digest()),
  1,
  'one approver has overdue requests'
);
select is(
  (select (d ->> 'approverId') from jsonb_array_elements(better_supabase.approval_overdue_digest()) d),
  '00000000-0000-4000-8000-0000000000a1',
  'the approver is the named user'
);
select is(
  (select jsonb_array_length(d -> 'requests') from jsonb_array_elements(better_supabase.approval_overdue_digest()) d),
  1,
  'only the old request is overdue, listed once'
);
select is(
  jsonb_array_length(better_supabase.approval_overdue_digest(interval '10 days')),
  0,
  'a longer threshold lists nothing'
);

-- Ann decided the step, so she is no longer asked.
insert into better_supabase.approval_decisions (request_id, tenant_id, step, approver, decision)
select r.id, r.tenant_id, 0, '00000000-0000-4000-8000-0000000000a1', 'approved'
from better_supabase.approval_requests r where r.subject_type = 'digest' and r.subject_id = 'old';
select is(
  jsonb_array_length(better_supabase.approval_overdue_digest()),
  0,
  'an approver who decided the step is left out'
);

select * from finish();
rollback;
