-- SEPA mandates on the fixture's access contract: the owner (…00a1) of Acme
-- (…0001) saves a mandate for a customer, links the first online payment, which
-- activates it when the service role applies the provider's event, collects
-- under it, and sees the retry policy after a reversal. Another organization
-- reads none of it.
begin;
select plan(10);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.party', better_supabase.upsert_company('00000000-0000-4000-8000-000000000001', null, '{"name": "Mandate customer"}') ->> 'id', true);
select set_config('test.invoice', better_supabase.create_invoice('00000000-0000-4000-8000-000000000001',
  jsonb_build_object('title', 'Mandate pgTAP', 'currency', 'EUR', 'termsDays', 14,
    'company', jsonb_build_object('id', current_setting('test.party'))),
  jsonb_build_array(jsonb_build_object('description', 'Service', 'quantity', 1, 'unitAmount', 10000))) ->> 'id', true);
select better_supabase.issue_invoice(current_setting('test.invoice')::uuid, current_date);

select set_config('test.payment', better_supabase.open_payment(
  '00000000-0000-4000-8000-000000000001', 'invoice', current_setting('test.invoice'), 100, 'EUR', 'mandate-1', 'stripe'
) ->> 'id', true);

select set_config('test.mandate', better_supabase.create_payment_mandate(
  '00000000-0000-4000-8000-000000000001', 'company', current_setting('test.party'),
  '{"reference": "MND-PGTAP-1", "debtorName": "Bakker", "debtorIban": "NL02ABNA0123456789"}'::jsonb
) ->> 'id', true);

select is(
  better_supabase.get_payment_mandate(current_setting('test.mandate')::uuid) ->> 'status',
  'pending',
  'a new mandate waits for its first payment'
);
select throws_ok(
  $$select better_supabase.create_payment_mandate('00000000-0000-4000-8000-000000000001', 'company', current_setting('test.party'),
    '{"reference": "MND-PGTAP-1", "debtorName": "B", "debtorIban": "DE89370400440532013000"}'::jsonb)$$,
  'PT409',
  null,
  'a mandate reference is unique per organization'
);
select throws_ok(
  $$select better_supabase.record_payment_mandate_collection(current_setting('test.mandate')::uuid, current_date)$$,
  'PT409',
  null,
  'a pending mandate is not collected'
);
select is(
  better_supabase.link_payment_mandate(current_setting('test.mandate')::uuid, current_setting('test.payment')::uuid) ->> 'firstPaymentId',
  current_setting('test.payment'),
  'the first payment is linked'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select better_supabase.apply_payment_event('stripe', jsonb_build_object('id', 'evt_mandate_1', 'type', 'payment.succeeded',
  'paymentId', 'pi_mandate_1', 'reference', current_setting('test.payment'), 'amount', '100'));
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.get_payment_mandate(current_setting('test.mandate')::uuid) ->> 'status',
  'active',
  'the succeeded first payment activates the mandate'
);
select is(
  better_supabase.record_payment_mandate_collection(current_setting('test.mandate')::uuid, current_date) ->> 'sequence',
  'RCUR',
  'after the first collection the sequence is RCUR'
);
select is(
  better_supabase.reverse_payment_mandate_collection(current_setting('test.mandate')::uuid, date '2026-12-01') ->> 'nextRetryOn',
  '2026-12-04',
  'a reversal schedules a retry three days later'
);
select is(
  better_supabase.reverse_payment_mandate_collection(current_setting('test.mandate')::uuid, date '2026-12-01', false) ->> 'requestDue',
  'true',
  'a reversal that a retry cannot fix asks for a payment request'
);
select is(
  better_supabase.revoke_payment_mandate(current_setting('test.mandate')::uuid, current_date, 'asked') ->> 'status',
  'revoked',
  'the mandate can be revoked'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;

select is(
  (select count(*)::integer from better_supabase.payment_mandates),
  0,
  'another organization reads none of Acme''s mandates'
);

select * from finish();
rollback;
