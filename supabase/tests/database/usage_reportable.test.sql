begin;
select plan(7);

delete from better_supabase.usage_counters;

insert into better_supabase.usage_counters (tenant_id, meter, day, value, reported_value)
values
  ('00000000-0000-4000-8000-000000000001', 'api_calls', current_date - 1, 5, 0),
  ('00000000-0000-4000-8000-000000000001', 'api_calls', current_date - 2, 5, 5),
  ('00000000-0000-4000-8000-000000000001', 'api_calls', current_date - 40, 5, 0),
  ('00000000-0000-4000-8000-000000000001', 'internal', current_date - 1, 3, 0),
  ('00000000-0000-4000-8000-000000000002', 'api_calls', current_date - 1, 2, 0);

select is(
  jsonb_array_length(better_supabase.reportable_usage(10, array['api_calls'], array['00000000-0000-4000-8000-000000000001']::uuid[]) -> 'rows'),
  1,
  'only unreported counters of the listed meters and tenants within the age bound are listed'
);

select is(
  better_supabase.reportable_usage(10, array['api_calls'], array['00000000-0000-4000-8000-000000000001']::uuid[]) - 'rows',
  '{"skipped": 2, "skippedMeters": ["internal"], "skippedTenants": 1, "expired": 1}'::jsonb,
  'the counters left out are counted by meter and tenant, and the ones past the age bound as expired'
);

select is(
  jsonb_array_length(better_supabase.reportable_usage(10, null, array['00000000-0000-4000-8000-000000000001']::uuid[], 60) -> 'rows'),
  3,
  'a longer max_age_days reaches older counters'
);

select throws_ok(
  'select better_supabase.reportable_usage(10)',
  '22023',
  'Without the entitlements customer source, pass the tenants to report',
  'without a customer source the caller passes the tenants'
);

select is(
  better_supabase.mark_usage_reported_batch(jsonb_build_array(
    jsonb_build_object('organization_id', '00000000-0000-4000-8000-000000000001', 'meter', 'api_calls', 'day', current_date - 1, 'value', 5),
    jsonb_build_object('organization_id', '00000000-0000-4000-8000-000000000002', 'meter', 'api_calls', 'day', current_date - 1, 'value', 2)
  )),
  2,
  'a batch marks every listed counter'
);

select better_supabase.mark_usage_reported_batch(jsonb_build_array(
  jsonb_build_object('organization_id', '00000000-0000-4000-8000-000000000001', 'meter', 'api_calls', 'day', current_date - 1, 'value', 1)
));

select is(
  (select reported_value from better_supabase.usage_counters
   where tenant_id = '00000000-0000-4000-8000-000000000001' and meter = 'api_calls' and day = current_date - 1),
  5::numeric,
  'a mark never moves the reported value back'
);

select is(
  better_supabase.unreported_usage_scope(),
  '{"meters": ["internal"], "tenants": ["00000000-0000-4000-8000-000000000001"]}'::jsonb,
  'the scope lists the meters and tenants with unreported usage'
);

select * from finish();
rollback;
