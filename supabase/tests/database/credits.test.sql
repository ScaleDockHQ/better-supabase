-- The credits module on the fixture's access contract: the service role
-- prices exports at five credits and sells Acme (…0001) a pack of twelve.
-- Its owner (…00a1) reads the balance, sees that three exports cost more than
-- is left, is refused when spending them, and spends two. Only the service
-- role or platform staff grant credits, and a rate or allowance changed since
-- it was read is refused as a stale write.
begin;
select plan(11);

select better_supabase.set_credit_rate('exports', 5, 1, 'export', 'Exports');

select throws_ok(
  $$select better_supabase.set_credit_rate('exports', 6, 1, 'export', 'Exports', '2000-01-01T00:00:00Z')$$,
  'BS409',
  'the credit rate changed since it was read',
  'a rate write with a stale version is refused'
);

select is(
  (better_supabase.set_credit_rate('exports', 5, 1, 'export', 'Exports',
    (select r.updated_at from better_supabase.credit_rates r where r.meter = 'exports')) ->> 'credits')::numeric,
  5::numeric,
  'a rate write with the version it read goes through'
);

select better_supabase.set_credit_allowance(null, 'pro', 50);

select throws_ok(
  $$select better_supabase.set_credit_allowance(null, 'pro', 60, 'billing', '2000-01-01T00:00:00Z')$$,
  'BS409',
  'the credit allowance changed since it was read',
  'an allowance write with a stale version is refused'
);
select better_supabase.grant_credits(
  '00000000-0000-4000-8000-000000000001',
  '{"kind":"top_up","amount":12,"requestKey":"pack-1"}'::jsonb
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (better_supabase.credit_balance('00000000-0000-4000-8000-000000000001') ->> 'balance')::numeric,
  12::numeric,
  'the owner reads a balance of twelve'
);

select throws_like(
  $$select better_supabase.grant_credits('00000000-0000-4000-8000-000000000001', '{"amount":100}'::jsonb)$$,
  '%only the service role or platform staff grant credits%',
  'a tenant owner cannot grant credits'
);

select is(
  better_supabase.estimate_credits(
    '00000000-0000-4000-8000-000000000001',
    '[{"meter":"exports","quantity":3}]'::jsonb
  ) ->> 'status',
  'insufficient',
  'three exports cost more than is left'
);

select throws_ok(
  $$select better_supabase.spend_credits('00000000-0000-4000-8000-000000000001', '[{"meter":"exports","quantity":3}]'::jsonb)$$,
  'BSQ29',
  null,
  'spending them is refused as a quota error'
);

select is(
  (better_supabase.spend_credits(
    '00000000-0000-4000-8000-000000000001',
    '[{"meter":"exports","quantity":2}]'::jsonb,
    'export-run-1'
  ) ->> 'balance')::numeric,
  2::numeric,
  'two exports leave two credits'
);

select is(
  jsonb_array_length(better_supabase.list_credit_transactions('00000000-0000-4000-8000-000000000001')),
  2,
  'the history holds the grant and the spend'
);

select is(
  (select count(*)::integer from better_supabase.credit_grants),
  1,
  'the owner sees the tenant''s grant'
);

select is(
  (select count(*)::integer from better_supabase.credit_rates),
  1,
  'and the rate card'
);

select * from finish();
rollback;
