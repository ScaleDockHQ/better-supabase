-- transfer_ownership_for hands an organization on without its owner: only the
-- service role can call it here (no permissions.transferOwnershipPlatform, so
-- authenticated has no execute grant), it needs a reason, it refuses the owner
-- role as former_role, and it demotes the owner in the same statement. The admin
-- (…a1) owns Acme (…0001) alone and the member (…a2) belongs to it
-- (supabase/seed.sql).
begin;
select plan(7);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.transfer_ownership_for('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'Handing on')$$,
  '42501',
  'permission denied for function transfer_ownership_for',
  'an owner can''t call the platform path'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select throws_ok(
  $$select better_supabase.transfer_ownership_for('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', '  ')$$,
  '22023',
  'A reason is required',
  'the service role gives a reason'
);
select throws_ok(
  $$select better_supabase.transfer_ownership_for('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'The owner left', 'owner')$$,
  '22023',
  'The former owners can''t keep the owner role owner',
  'former_role can''t be the owner role'
);
select ok(
  better_supabase.transfer_ownership_for('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'The owner left'),
  'the service role transfers ownership'
);

reset role;
select is(
  (select r.key from public.memberships m join better_supabase.roles r on r.id = m.role
   where m.organization_id = '00000000-0000-4000-8000-000000000001' and m.user_id = '00000000-0000-4000-8000-0000000000a2'),
  'owner',
  'the new owner holds the owner role'
);
select is(
  (select r.key from public.memberships m join better_supabase.roles r on r.id = m.role
   where m.organization_id = '00000000-0000-4000-8000-000000000001' and m.user_id = '00000000-0000-4000-8000-0000000000a1'),
  'admin',
  'the former owner holds formerOwnerRole'
);
select lives_ok(
  'set constraints all immediate',
  'the organization keeps an owner'
);

select * from finish();
rollback;
