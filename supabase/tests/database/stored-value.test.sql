-- The stored-value module on the fixture's access contract: the owner
-- (…00a1) of Acme (…0001) sells a pack of three lessons to the customer
-- Road Runner (…a001), spends them one at a time, and cannot spend more than
-- is left. A customer of another organization cannot hold a wallet here, a
-- gift card shows its code once, and every movement carries a ledger posting.
begin;
select plan(10);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_like(
  $$select better_supabase.issue_stored_value('00000000-0000-4000-8000-000000000001', '{"partyType":"customer","partyId":"00000000-0000-4000-8000-00000000a003","kind":"pack","unit":"lesson","quantity":3}'::jsonb)$$,
  '%unknown or not in this organization%',
  'a wallet cannot belong to a customer of another organization'
);

select set_config('test.wallet', better_supabase.issue_stored_value(
  '00000000-0000-4000-8000-000000000001',
  '{"partyType":"customer","partyId":"00000000-0000-4000-8000-00000000a001","kind":"pack","unit":"lesson","quantity":3,"paid":3000,"fundingCurrency":"EUR","requestKey":"buy-1"}'::jsonb
) -> 'wallet' ->> 'id', true);

select is(
  (better_supabase.get_value_wallet(current_setting('test.wallet')::uuid) ->> 'balance')::integer,
  3,
  'a pack of three starts with a balance of three'
);

select is(
  better_supabase.issue_stored_value(
    '00000000-0000-4000-8000-000000000001',
    '{"partyType":"customer","partyId":"00000000-0000-4000-8000-00000000a001","kind":"pack","unit":"lesson","quantity":3,"paid":3000,"fundingCurrency":"EUR","requestKey":"buy-1"}'::jsonb
  ) -> 'wallet' ->> 'id',
  current_setting('test.wallet'),
  'a repeated request returns the first result'
);
select is(
  (select count(*)::integer from better_supabase.value_lots),
  1,
  'and issues no second lot'
);

select is(
  (better_supabase.consume_stored_value(
    '00000000-0000-4000-8000-000000000001',
    jsonb_build_object('walletId', current_setting('test.wallet'), 'quantity', 1)
  ) -> 'wallet' ->> 'balance')::integer,
  2,
  'a lesson used leaves two'
);

select throws_like(
  format(
    $$select better_supabase.consume_stored_value('00000000-0000-4000-8000-000000000001', jsonb_build_object('walletId', %L, 'quantity', 5))$$,
    current_setting('test.wallet')
  ),
  '%holds less than the quantity%',
  'more than is left cannot be spent'
);

select is(
  (select count(*)::integer from better_supabase.value_movements where ledger_transaction_id is null),
  0,
  'every movement carries a ledger posting'
);

select is(
  length(better_supabase.issue_stored_value(
    '00000000-0000-4000-8000-000000000001',
    '{"kind":"gift_card","unit":"EUR","quantity":5000,"paid":5000,"fundingCurrency":"EUR"}'::jsonb
  ) ->> 'code'),
  19,
  'a new gift card shows its code'
);
select is(
  (select count(*)::integer from better_supabase.value_wallets where code_hash is not null and code_hint is not null),
  1,
  'and the table keeps its hash and last four characters'
);

select is(
  (better_supabase.stored_value_liability('00000000-0000-4000-8000-000000000001') -> 'currencies' -> 0 ->> 'outstanding')::integer,
  7000,
  'the liability is what was paid and not yet used'
);

select * from finish();
rollback;
