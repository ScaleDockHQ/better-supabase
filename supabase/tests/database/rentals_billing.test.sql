-- Rentals billed every month through the invoices block, on the fixture's
-- access contract: the owner (…00a1) of Acme (…0001) stores a car for the
-- customer Road Runner (…a001) from 15 January to 15 March at 310.00 EUR a
-- month, billed on the 1st. A run as of 1 February drafts one invoice for
-- the 17 days of January, a second run bills nothing, and a pro forma run rolls back.
-- Another organization sees neither the periods nor the rental, and only the
-- service role runs the due-rentals job.
begin;
select plan(13);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.car', better_supabase.create_asset(
  '00000000-0000-4000-8000-000000000001', 'vehicle', 'Stored coupe 34-CD-56'
) ->> 'id', true);

select set_config('test.rate', better_supabase.save_rental_rate(
  '00000000-0000-4000-8000-000000000001',
  jsonb_build_object(
    'assetId', current_setting('test.car'), 'name', 'Storage', 'unit', 'month',
    'price', '31000', 'currency', 'EUR', 'billingInterval', 'month'
  )
) ->> 'id', true);

select set_config('test.rental', better_supabase.create_rental(
  '00000000-0000-4000-8000-000000000001', current_setting('test.car')::uuid,
  'customer', '00000000-0000-4000-8000-00000000a001',
  '2026-01-15 00:00+00', '2026-03-15 00:00+00', '{"billingAnchor":"2026-01-01"}'::jsonb
)::text, true);

select is(
  current_setting('test.rental')::jsonb ->> 'billingInterval',
  'month',
  'the rental takes the rate''s billing interval'
);

select lives_ok(
  format(
    $$select better_supabase.check_out_rental(%L, '{"at":"2026-01-15T00:00:00Z"}'::jsonb)$$,
    current_setting('test.rental')::jsonb ->> 'id'
  ),
  'the owner checks the car in for storage'
);

select set_config('test.run', better_supabase.run_rental_billing(
  '00000000-0000-4000-8000-000000000001', '2026-02-01'
)::text, true);

select is(
  jsonb_array_length(current_setting('test.run')::jsonb -> 'invoices'),
  1,
  'a run as of 1 February bills the rental once'
);
select is(
  current_setting('test.run')::jsonb -> 'invoices' -> 0 ->> 'amount',
  '17000',
  'January is prorated: 17 of 31 days of 31000'
);
select ok(
  exists (
    select 1 from better_supabase.invoices i
    where i.id = (current_setting('test.run')::jsonb -> 'invoices' -> 0 ->> 'invoiceId')::uuid
      and i.status = 'draft'
      and i.company_type = 'customer'
  ),
  'the run drafts an invoice for the customer'
);
select is(
  jsonb_array_length(better_supabase.run_rental_billing(
    '00000000-0000-4000-8000-000000000001', '2026-02-01'
  ) -> 'invoices'),
  0,
  'a second run as of the same day bills nothing'
);

select set_config('test.proforma', better_supabase.run_rental_billing(
  '00000000-0000-4000-8000-000000000001', '2026-03-01', true
)::text, true);

select ok(
  current_setting('test.proforma')::jsonb -> 'invoices' -> 0 ->> 'invoiceId' is null
    and current_setting('test.proforma')::jsonb -> 'invoices' -> 0 ->> 'amount' = '31000',
  'a pro forma run shows February without an invoice'
);
select is(
  jsonb_array_length(better_supabase.list_rental_periods(
    (current_setting('test.rental')::jsonb ->> 'id')::uuid
  )),
  1,
  'the pro forma run records no period'
);

select throws_ok(
  format(
    $$select better_supabase.create_rental('00000000-0000-4000-8000-000000000001', %L, 'customer', '00000000-0000-4000-8000-00000000a001', '2026-06-01 00:00+00', '2026-07-01 00:00+00', '{"billingInterval":"year"}'::jsonb)$$,
    current_setting('test.car')
  ),
  '22023',
  null,
  'a billing interval outside day, week and month is refused'
);
select throws_ok(
  'select better_supabase.bill_due_rentals()',
  '42501',
  null,
  'only the service role runs the due-rentals job'
);
select ok(
  not has_function_privilege(
    'authenticated', 'better_supabase.rental_bill(uuid, timestamptz, boolean)', 'execute'
  ),
  'members cannot bill a rental outside a run'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select is(
  (select count(*)::integer from better_supabase.rental_periods),
  0,
  'another organization reads no billed periods'
);
select throws_ok(
  format(
    $$select better_supabase.list_rental_periods(%L)$$,
    current_setting('test.rental')::jsonb ->> 'id'
  ),
  'P0002',
  null,
  'another organization cannot list the periods'
);

select * from finish();
rollback;
