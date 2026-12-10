-- The rentals module on the fixture's access contract: the owner (…00a1) of
-- Acme (…0001) prices a car by the day, rents it to the customer Road Runner
-- (…a001), takes the deposit at check-out, adds a damage line at check-in and
-- closes the rental against the deposit. A second reservation of the same
-- car for an overlapping period is refused.
begin;
select plan(14);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.car', better_supabase.create_asset(
  '00000000-0000-4000-8000-000000000001', 'vehicle', 'Hatchback 12-AB-34'
) ->> 'id', true);

select set_config('test.rate', better_supabase.save_rental_rate(
  '00000000-0000-4000-8000-000000000001',
  jsonb_build_object(
    'assetId', current_setting('test.car'), 'name', 'Day rate', 'unit', 'day',
    'price', '5000', 'currency', 'EUR', 'deposit', '20000'
  )
) ->> 'id', true);

select is(
  better_supabase.quote_rental(
    '00000000-0000-4000-8000-000000000001', current_setting('test.car')::uuid,
    '2026-05-01 09:00+00', '2026-05-03 09:00+00'
  ) ->> 'amount',
  '10000',
  'two days at the day rate cost 10000'
);
select throws_ok(
  format(
    $$select better_supabase.create_rental('00000000-0000-4000-8000-000000000001', %L, 'customer', '00000000-0000-4000-8000-00000000a003', '2026-05-01 09:00+00', '2026-05-03 09:00+00')$$,
    current_setting('test.car')
  ),
  '22023',
  'the renter is unknown or not in this organization',
  'a rental cannot name a party in another organization'
);

select set_config('test.rental', better_supabase.create_rental(
  '00000000-0000-4000-8000-000000000001', current_setting('test.car')::uuid,
  'customer', '00000000-0000-4000-8000-00000000a001',
  '2026-05-01 09:00+00', '2026-05-03 09:00+00'
) ->> 'id', true);

select is(
  better_supabase.get_rental(current_setting('test.rental')::uuid) ->> 'status',
  'reserved',
  'a new rental is reserved'
);
select is(
  better_supabase.get_rental(current_setting('test.rental')::uuid) ->> 'total',
  '10000',
  'the reservation carries its base line'
);
select throws_ok(
  format(
    $$select better_supabase.create_rental('00000000-0000-4000-8000-000000000001', %L, 'customer', '00000000-0000-4000-8000-00000000a002', '2026-05-02 09:00+00', '2026-05-04 09:00+00')$$,
    current_setting('test.car')
  ),
  'PT409',
  'another rental or block holds this asset in this period',
  'an asset is reserved once per period'
);
select is(
  (select count(*)::integer from jsonb_array_elements(better_supabase.list_available_rental_assets(
    '00000000-0000-4000-8000-000000000001', 'vehicle', '2026-05-02 09:00+00', '2026-05-04 09:00+00'
  )) a where a ->> 'id' = current_setting('test.car')),
  0,
  'the reserved car is not available in that period'
);

select is(
  better_supabase.check_out_rental(
    current_setting('test.rental')::uuid,
    '{"at":"2026-05-01T09:00:00Z","meter":42000,"fuel":1}'::jsonb
  ) ->> 'depositHeld',
  '20000',
  'check-out takes the deposit'
);
select is(
  better_supabase.get_rental(current_setting('test.rental')::uuid) ->> 'status',
  'checked_out',
  'the car is out'
);
select is(
  better_supabase.check_in_rental(
    current_setting('test.rental')::uuid,
    '{"at":"2026-05-03T09:00:00Z","meter":42300,"fuel":1}'::jsonb
  ) ->> 'status',
  'returned',
  'check-in on time returns the car'
);
select is(
  better_supabase.add_rental_line(
    current_setting('test.rental')::uuid, 'damage', 'Scratched bumper', 1, 7500
  ) ->> 'amount',
  '7500',
  'a damage line is charged'
);

select set_config('test.closed', better_supabase.close_rental(current_setting('test.rental')::uuid)::text, true);
select is(
  current_setting('test.closed')::jsonb ->> 'status',
  'closed',
  'the owner closes the rental'
);
select is(
  current_setting('test.closed')::jsonb ->> 'balanceDue',
  '0',
  'the deposit covers the charges'
);
select is(
  current_setting('test.closed')::jsonb ->> 'depositHeld',
  '0',
  'closing applies and refunds the deposit'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select throws_ok(
  format($$select better_supabase.get_rental(%L)$$, current_setting('test.rental')),
  'P0002',
  'no such rental you can read',
  'another organization cannot read the rental'
);

select * from finish();
rollback;
