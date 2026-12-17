-- Metrics: who may backfill and read a metric's rollup status. Acme (…0001)
-- has the owner …a1; Globex (…0002) has the owner …a3 (supabase/seed.sql).
-- The fixture's one metric, customers, reads its table (rollup: false), so it
-- has nothing to backfill. Backfilling stored grains in chunks is covered by
-- the PGlite tests in packages/better-supabase/tests/sql/modules.
begin;
select plan(7);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.metrics_backfill()$$,
  '42501',
  null,
  'a member cannot backfill: it is service only'
);
select throws_ok(
  $$select api.metrics_rollup_range('customers', now() - interval '1 day', now(), null)$$,
  '42501',
  null,
  'nor call the internal range rollup'
);
select is(
  api.metric_status('customers', '00000000-0000-4000-8000-000000000001') ->> 'rolledUp',
  'false',
  'the owner reads the status of a metric that reads its table'
);
select is(
  api.metric_status('customers', '00000000-0000-4000-8000-000000000001') ->> 'pending',
  'false',
  'a metric without stored points is never pending'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.metric_status('customers', '00000000-0000-4000-8000-000000000001')$$,
  '42501',
  null,
  'another organization''s owner cannot read the status'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select throws_ok(
  $$select api.metrics_backfill('nope')$$,
  '22023',
  null,
  'an unknown metric is refused'
);
select is(
  api.metrics_backfill() ->> 'complete',
  'true',
  'the service role backfills; with no stored grain it is complete at once'
);

select * from finish();
rollback;
