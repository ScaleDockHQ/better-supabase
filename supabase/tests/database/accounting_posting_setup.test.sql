-- The posting setup on the fixture's access contract: the admin (…00a1) of
-- Acme (…0001) maps groups to accounts, the member (…00a2) can't manage it, and
-- Globex (…0002) sees nothing.
begin;
select plan(7);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select better_supabase.setup_accounting('00000000-0000-4000-8000-000000000001', 'EUR');
select set_config('test.income', better_supabase.upsert_accounting_account(
  '00000000-0000-4000-8000-000000000001', '4900', 'Consulting income', 'income') ->> 'id', true);

select is(
  better_supabase.upsert_accounting_posting_setup(
    '00000000-0000-4000-8000-000000000001', null, 'consulting', current_setting('test.income')::uuid) ->> 'productGroup',
  'consulting',
  'the admin saves a row for a product group'
);
select is(
  better_supabase.accounting_posting_account('00000000-0000-4000-8000-000000000001', 'retail', 'consulting', 'sales'),
  current_setting('test.income')::uuid,
  'a pair of groups resolves to the row of its product group'
);
select is(
  better_supabase.accounting_posting_account('00000000-0000-4000-8000-000000000001', 'retail', 'travel', 'sales'),
  null,
  'a pair no row covers resolves to nothing, so posting falls back to the role'
);
select throws_ok(
  $$select better_supabase.upsert_accounting_posting_setup('00000000-0000-4000-8000-000000000001', null, null)$$,
  '22023',
  'a setup names at least one account; delete the setup to clear it',
  'a setup with no account is refused'
);
select is(
  jsonb_array_length(better_supabase.list_accounting_posting_setup('00000000-0000-4000-8000-000000000001')),
  1,
  'the admin lists the setup'
);
select is(
  better_supabase.delete_accounting_posting_setup('00000000-0000-4000-8000-000000000001', null, 'consulting') ->> 'productGroup',
  'consulting',
  'the admin deletes the row'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select throws_ok(
  $$select better_supabase.upsert_accounting_posting_setup('00000000-0000-4000-8000-000000000001', null, 'x', gen_random_uuid())$$,
  '42501',
  null,
  'a member can''t manage the posting setup'
);

select * from finish();
rollback;
