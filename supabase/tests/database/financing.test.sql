-- The financing module on the fixture's access contract: the owner (…00a1) of
-- Acme (…0001) lends 120000 at 0% over 12 months to the customer Road Runner
-- (…a001), posts the installments due once each on the ledger, records a
-- payment, quotes a payoff and terminates the loan.
begin;
select plan(13);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  jsonb_array_length(better_supabase.quote_financing(
    '00000000-0000-4000-8000-000000000001',
    '{"kind":"loan","price":"3000000","downPayment":"500000","annualRateBps":599,"termMonths":36,"balloon":"1000000","currency":"EUR","startsOn":"2026-01-15"}'::jsonb
  ) -> 'installments'),
  37,
  'a loan with a balloon has 36 regular installments and the balloon'
);
select throws_ok(
  $$select better_supabase.quote_financing('00000000-0000-4000-8000-000000000001', '{"kind":"loan","price":"1000","annualRateBps":0,"termMonths":0,"currency":"EUR","startsOn":"2026-01-01"}')$$,
  '22023',
  'the term is 1 to 600 months and the rate 0 to 100000 basis points',
  'a term of zero months is refused'
);
select throws_ok(
  $$select better_supabase.create_financing_agreement('00000000-0000-4000-8000-000000000001', 'customer', '00000000-0000-4000-8000-00000000a001', '{"kind":"hire_purchase","price":"1000","annualRateBps":0,"termMonths":12,"currency":"EUR","startsOn":"2026-01-01"}')$$,
  '22023',
  'hire purchase and leases finance an asset',
  'hire purchase needs an asset'
);
select throws_ok(
  $$select better_supabase.create_financing_agreement('00000000-0000-4000-8000-000000000001', 'customer', '00000000-0000-4000-8000-00000000a003', '{"kind":"loan","price":"1000","annualRateBps":0,"termMonths":12,"currency":"EUR","startsOn":"2026-01-01"}')$$,
  '22023',
  'the borrower is unknown or not in this organization',
  'a loan cannot name a borrower in another organization'
);

select set_config('test.loan', better_supabase.create_financing_agreement(
  '00000000-0000-4000-8000-000000000001', 'customer', '00000000-0000-4000-8000-00000000a001',
  '{"kind":"loan","price":"120000","annualRateBps":0,"termMonths":12,"currency":"EUR","startsOn":"2026-01-01"}'::jsonb
) ->> 'id', true);

select is(
  better_supabase.get_financing_agreement(current_setting('test.loan')::uuid) ->> 'payment',
  '10000',
  'twelve installments of 10000 repay 120000 at 0%'
);
select is(
  better_supabase.activate_financing_agreement(current_setting('test.loan')::uuid) ->> 'status',
  'active',
  'the owner activates the loan'
);
select is(
  better_supabase.post_due_installments('00000000-0000-4000-8000-000000000001', '2026-04-15'),
  3,
  'the February, March and April installments post'
);
select is(
  better_supabase.post_due_installments('00000000-0000-4000-8000-000000000001', '2026-04-15'),
  0,
  'a second run posts nothing'
);
select is(
  better_supabase.record_financing_payment(current_setting('test.loan')::uuid, 10000, reference => 'bank-1') ->> 'balanceDue',
  '20000',
  'a payment lowers the balance due'
);
select is(
  better_supabase.record_financing_payment(current_setting('test.loan')::uuid, 10000, reference => 'bank-1') ->> 'balanceDue',
  '20000',
  'the same payment reference is recorded once'
);
select is(
  better_supabase.quote_financing_payoff(current_setting('test.loan')::uuid, '2026-04-15') ->> 'total',
  '110000',
  'the payoff is the arrears and the outstanding principal'
);
select is(
  better_supabase.terminate_financing_agreement(current_setting('test.loan')::uuid, 'default') ->> 'status',
  'terminated',
  'the owner terminates the loan'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select throws_ok(
  format($$select better_supabase.get_financing_agreement(%L)$$, current_setting('test.loan')),
  'P0002',
  'no such financing agreement you can read',
  'another organization cannot read the loan'
);

select * from finish();
rollback;
