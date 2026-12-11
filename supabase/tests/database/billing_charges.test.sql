-- Charge rules on the fixture's access contract: the admin (…00a1) of Acme
-- (…0001) sets a fixed fee on a milestone for the customer Road Runner
-- (…a001), fires it twice, approves and invoices the charge. The member
-- (…00a2) can't change rules or approve charges.
begin;
select plan(12);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select lives_ok(
  $$select better_supabase.save_charge_rule('00000000-0000-4000-8000-000000000001', jsonb_build_object(
    'name', 'Annual accounts filed', 'kind', 'fixed_fee', 'trigger', 'completion',
    'refType', 'customer', 'refId', '00000000-0000-4000-8000-00000000a001',
    'subjectType', 'customer', 'subjectId', '00000000-0000-4000-8000-00000000a001',
    'amount', 120000, 'currency', 'EUR'))$$,
  'the admin saves a fixed fee rule'
);
select throws_ok(
  $$select better_supabase.save_charge_rule('00000000-0000-4000-8000-000000000001', jsonb_build_object(
    'name', 'Broken', 'kind', 'fixed_fee', 'trigger', 'completion'))$$,
  '22023',
  null,
  'a rule without an amount or record is refused'
);
select is(
  jsonb_array_length(better_supabase.fire_charges('00000000-0000-4000-8000-000000000001',
    '{"trigger":"completion","refType":"customer","refId":"00000000-0000-4000-8000-00000000a001"}')),
  1,
  'the trigger creates one pending charge'
);
select is(
  jsonb_array_length(better_supabase.fire_charges('00000000-0000-4000-8000-000000000001',
    '{"trigger":"completion","refType":"customer","refId":"00000000-0000-4000-8000-00000000a001"}')),
  0,
  'firing again creates none'
);
select is(
  better_supabase.list_charges('00000000-0000-4000-8000-000000000001', 'pending') -> 0 ->> 'amount',
  '120000',
  'the pending charge holds the fee'
);
select throws_ok(
  $$select better_supabase.invoice_charges('00000000-0000-4000-8000-000000000001', '{}'::jsonb)$$,
  'P0002',
  null,
  'a pending charge is not invoiced'
);
select lives_ok(
  $$select better_supabase.approve_charges('00000000-0000-4000-8000-000000000001',
    jsonb_build_array(better_supabase.list_charges('00000000-0000-4000-8000-000000000001', 'pending') -> 0 ->> 'id'))$$,
  'the admin approves the charge'
);
select is(
  better_supabase.invoice_charges('00000000-0000-4000-8000-000000000001', '{}'::jsonb) ->> 'total',
  '120000',
  'the approved charge goes on a draft invoice'
);
select is(
  jsonb_array_length(better_supabase.list_charges('00000000-0000-4000-8000-000000000001', 'invoiced')),
  1,
  'the charge is marked invoiced'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select throws_ok(
  $$select better_supabase.save_charge_rule('00000000-0000-4000-8000-000000000001', '{}')$$,
  '42501',
  null,
  'a member can''t change rules'
);
select throws_ok(
  $$select better_supabase.approve_charges('00000000-0000-4000-8000-000000000001', '["00000000-0000-4000-8000-0000000000ff"]')$$,
  '42501',
  null,
  'a member can''t approve charges'
);
select throws_ok(
  $$select better_supabase.fire_charges('00000000-0000-4000-8000-000000000001', '{"trigger":"date"}')$$,
  '42501',
  null,
  'a member can''t fire rules'
);

select * from finish();
rollback;
