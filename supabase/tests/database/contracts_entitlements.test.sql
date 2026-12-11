-- Service entitlements on the fixture's access contract: the admin (…00a1) of
-- Acme (…0001) grants a warranty on an asset and prices labour against it. The
-- member (…00a2) can read coverage but not approve or override it.
begin;
select plan(8);

insert into better_supabase.contracts (id, tenant_id, title, counterparty_type, counterparty_id, status, starts_on, ends_on)
values ('00000000-0000-4000-8000-00000000c101', '00000000-0000-4000-8000-000000000001', 'Service agreement', 'customer', '00000000-0000-4000-8000-00000000a001', 'active', '2026-01-01', '2026-12-31');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select lives_ok(
  $$select better_supabase.grant_warranty('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000e001', 6, '2026-03-01')$$,
  'the admin grants a warranty'
);
select is(
  better_supabase.entitlement_price('00000000-0000-4000-8000-000000000001', 'labour', 12000, 'customer',
    '00000000-0000-4000-8000-00000000a001', '00000000-0000-4000-8000-00000000e001', '2026-06-01T10:00:00Z', 'EUR') ->> 'price',
  '0',
  'labour under warranty is free'
);
select is(
  better_supabase.resolve_entitlement('00000000-0000-4000-8000-000000000001', 'customer',
    '00000000-0000-4000-8000-00000000a001', '00000000-0000-4000-8000-00000000e001', '2026-09-01T10:00:00Z') ->> 'warning',
  'expired',
  'after the warranty, with no contract coverage, the warranty reads as expired'
);
select is(
  (better_supabase.save_contract_coverage('00000000-0000-4000-8000-000000000001', jsonb_build_object(
    'contractId', '00000000-0000-4000-8000-00000000c101', 'priceRule', 'rate', 'rateAmount', 9500, 'rateCurrency', 'EUR')) ->> 'status'),
  'draft',
  'a contract coverage starts as a draft'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select throws_ok(
  $$select better_supabase.approve_contract_coverage(id) from better_supabase.contract_coverages where status = 'draft'$$,
  'P0002',
  null,
  'a member can''t approve a coverage and does not learn it exists'
);
select throws_ok(
  $$select better_supabase.entitlement_price('00000000-0000-4000-8000-000000000001', 'labour', 12000, null, null,
    '00000000-0000-4000-8000-00000000e001', '2026-06-01T10:00:00Z', 'EUR', 'billable')$$,
  '42501',
  null,
  'a member can''t override a coverage'
);
select throws_ok(
  $$select better_supabase.grant_warranty('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000e002', 12)$$,
  '42501',
  null,
  'a member can''t grant a warranty'
);
select throws_ok(
  $$select better_supabase.entitlement_price('00000000-0000-4000-8000-000000000001', 'oil', 100)$$,
  '22023',
  null,
  'an unknown line is refused'
);

select * from finish();
rollback;
