-- The subscriptions module on the fixture's access contract: the owner (…00a1)
-- of Acme (…0001) sells a monthly plan to the customer Road Runner (…a001),
-- bills the first period through the invoices block, and a second run for the
-- same day creates nothing. An upsell bills the rest of the period, a pro
-- forma run leaves no row behind, and a charge that fails for good puts the
-- subscription in exception so the next run skips it.
begin;
select plan(12);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.plan', better_supabase.save_subscription_plan(
  '00000000-0000-4000-8000-000000000001',
  '{"code":"gold","name":"Gold","currency":"EUR","price":3000,"intervalUnit":"month","intervalCount":1,"billingMode":"prepaid"}'::jsonb
) ->> 'id', true);

select throws_ok(
  format(
    $$select better_supabase.create_subscription('00000000-0000-4000-8000-000000000001', %L, 'customer', '00000000-0000-4000-8000-00000000a003')$$,
    current_setting('test.plan')
  ),
  '22023',
  'the customer is unknown or not in this organization',
  'a subscription cannot name a customer in another organization'
);

select set_config('test.sub', better_supabase.create_subscription(
  '00000000-0000-4000-8000-000000000001', current_setting('test.plan')::uuid,
  'customer', '00000000-0000-4000-8000-00000000a001',
  '{"startDate":"2099-01-01","autopay":true,"customerRef":"cus_1"}'::jsonb
) ->> 'id', true);

select is(
  better_supabase.get_subscription(current_setting('test.sub')::uuid) ->> 'status',
  'draft',
  'a new subscription is a draft'
);
select is(
  better_supabase.activate_subscription(current_setting('test.sub')::uuid) ->> 'status',
  'active',
  'activation starts billing'
);

select is(
  jsonb_array_length(better_supabase.run_subscription_billing(
    '00000000-0000-4000-8000-000000000001', '2099-03-01', true
  ) -> 'invoices'),
  3,
  'a pro forma run lists three periods'
);
select is(
  (select count(*)::integer from better_supabase.subscription_periods),
  0,
  'and leaves no period behind'
);

-- The seeds may hold invoices of their own, so the count below is relative.
select set_config('test.invoices', (select count(*) from better_supabase.invoices)::text, true);
select is(
  jsonb_array_length(better_supabase.run_subscription_billing(
    '00000000-0000-4000-8000-000000000001', '2099-01-01'
  ) -> 'invoices'),
  1,
  'the first run bills the first period'
);
select is(
  jsonb_array_length(better_supabase.run_subscription_billing(
    '00000000-0000-4000-8000-000000000001', '2099-01-01'
  ) -> 'invoices'),
  0,
  'a second run for the same day bills nothing'
);
select is(
  (select count(*)::integer from better_supabase.invoices),
  current_setting('test.invoices')::integer + 1,
  'one invoice exists'
);

select is(
  better_supabase.upsell_subscription(
    current_setting('test.sub')::uuid,
    '{"description":"Seat","quantity":1,"unitPrice":3100}'::jsonb, '2099-01-16'
  ) ->> 'amount',
  round(3100 * 16 / 31.0)::text,
  'an upsell on the 16th bills 16 of 31 days'
);

select set_config('test.period', (
  select y.id::text from better_supabase.subscription_periods y limit 1
), true);
select is(
  better_supabase.record_subscription_charge(
    current_setting('test.period')::uuid,
    '{"status":"failed","failure":{"reason":"account_closed","retryable":false}}'::jsonb
  ) ->> 'chargeStatus',
  'failed',
  'a failure with no try left is final'
);
select is(
  (better_supabase.get_subscription(current_setting('test.sub')::uuid) ->> 'inException')::boolean,
  true,
  'and puts the subscription in exception'
);
select is(
  jsonb_array_length(better_supabase.run_subscription_billing(
    '00000000-0000-4000-8000-000000000001', '2099-02-01'
  ) -> 'skipped'),
  1,
  'the next run skips it'
);

select * from finish();
rollback;
