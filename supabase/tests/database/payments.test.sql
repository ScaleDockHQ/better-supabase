-- The payments module on the fixture's access contract: the owner (…00a1) of
-- Acme (…0001) connects a Stripe account and opens a payment for an issued
-- invoice; the webhook worker (service role) applies the provider's events
-- once each, which settles the invoice, then a refund and a dispute. Another
-- organization's customer (…a003) is refused as a payable.
begin;
select plan(18);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

-- CI seeds only seed.sql, so the test issues its own invoice.
select set_config('test.party', better_supabase.upsert_company('00000000-0000-4000-8000-000000000001', null, '{"name": "Payments customer"}') ->> 'id', true);
select set_config('test.invoice', better_supabase.create_invoice('00000000-0000-4000-8000-000000000001',
  jsonb_build_object('title', 'Payments pgTAP', 'currency', 'EUR', 'termsDays', 14,
    'company', jsonb_build_object('id', current_setting('test.party'))),
  jsonb_build_array(jsonb_build_object('description', 'Service', 'quantity', 1, 'unitAmount', 10000))) ->> 'id', true);
select better_supabase.issue_invoice(current_setting('test.invoice')::uuid, current_date);

select is(
  better_supabase.save_payment_account('00000000-0000-4000-8000-000000000001', 'stripe', 'acct_pgtap_1') ->> 'isDefault',
  'true',
  'the first Stripe account of the organization is its default'
);

select set_config('test.payment', better_supabase.open_payment(
  '00000000-0000-4000-8000-000000000001', 'invoice', current_setting('test.invoice'), 10000, 'EUR', 'pgtap-1', 'stripe'
) ->> 'id', true);

select is(
  better_supabase.open_payment(
    '00000000-0000-4000-8000-000000000001', 'invoice', current_setting('test.invoice'), 10000, 'EUR', 'pgtap-1', 'stripe'
  ) ->> 'id',
  current_setting('test.payment'),
  'the same idempotency key returns the payment it opened first'
);
select throws_ok(
  $$select better_supabase.open_payment('00000000-0000-4000-8000-000000000001', 'invoice', current_setting('test.invoice'), 20000, 'EUR', 'pgtap-1', 'stripe')$$,
  'PT409',
  null,
  'the same key for another amount is a conflict'
);
select throws_ok(
  $$select better_supabase.open_payment('00000000-0000-4000-8000-000000000001', 'customer', '00000000-0000-4000-8000-00000000a003', 100, 'EUR', 'pgtap-2', 'stripe')$$,
  '22023',
  null,
  'a payable in another organization is refused'
);
select is(
  (better_supabase.get_payment(current_setting('test.payment')::uuid) ->> 'accountId') is not null,
  true,
  'the payment goes through the default account'
);
select is(
  better_supabase.sync_payment(current_setting('test.payment')::uuid, 'pi_pgtap_1', 'processing') ->> 'status',
  'processing',
  'the client stores the provider id and status'
);
select throws_ok(
  $$select better_supabase.apply_payment_event('stripe', '{"id": "evt_pgtap_0", "type": "payment.succeeded", "paymentId": "pi_pgtap_1"}'::jsonb)$$,
  '42501',
  null,
  'a member cannot apply provider events'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  better_supabase.apply_payment_event('stripe', '{"id": "evt_pgtap_1", "type": "payment.succeeded", "paymentId": "pi_pgtap_1", "amount": "10000"}'::jsonb) ->> 'outcome',
  'applied',
  'the worker applies the succeeded event'
);
select is(
  better_supabase.apply_payment_event('stripe', '{"id": "evt_pgtap_1", "type": "payment.succeeded", "paymentId": "pi_pgtap_1", "amount": "10000"}'::jsonb) ->> 'outcome',
  'duplicate',
  'a redelivered event changes nothing'
);
select is(
  (select p.status || ':' || p.captured::text || ':' || (p.settled_at is not null)::text
    from better_supabase.payments p where p.id = current_setting('test.payment')::uuid),
  'succeeded:10000:true',
  'the payment succeeded, captured and settled'
);
select is(
  (select i.paid_total from better_supabase.invoices i where i.id = current_setting('test.invoice')::uuid),
  10000::bigint,
  'the invoice records the payment once'
);
select is(
  better_supabase.apply_payment_event('stripe', '{"id": "evt_pgtap_2", "type": "payment.failed", "paymentId": "pi_pgtap_1"}'::jsonb) #>> '{result,status}',
  'succeeded',
  'a late failure does not move a succeeded payment back'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.refund', better_supabase.open_payment_refund(
  current_setting('test.payment')::uuid, 2500, 'damaged'
) ->> 'id', true);
select throws_ok(
  $$select better_supabase.open_payment_refund(current_setting('test.payment')::uuid, 8000)$$,
  '22023',
  null,
  'a refund never passes what is left to refund'
);
select is(
  better_supabase.sync_payment_refund(current_setting('test.refund')::uuid, 're_pgtap_1', 'pending') ->> 'status',
  'pending',
  'the client stores the provider refund id'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  better_supabase.apply_payment_event('stripe', '{"id": "evt_pgtap_3", "type": "refund.succeeded", "paymentId": "pi_pgtap_1", "refundId": "re_pgtap_1", "amount": "2500"}'::jsonb) #>> '{result,status}',
  'succeeded',
  'the worker applies the succeeded refund'
);
select is(
  (select p.refunded::text from better_supabase.payments p where p.id = current_setting('test.payment')::uuid)
    || ':' || (select i.paid_total::text from better_supabase.invoices i where i.id = current_setting('test.invoice')::uuid),
  '2500:7500',
  'a succeeded refund lowers what the invoice has been paid'
);
select is(
  better_supabase.apply_payment_event('stripe', '{"id": "evt_pgtap_4", "type": "dispute.created", "paymentId": "pi_pgtap_1", "dispute": {"id": "dp_pgtap_1", "status": "needs_response", "reason": "fraudulent"}, "amount": "7500"}'::jsonb) #>> '{result,status}',
  'needs_response',
  'a dispute is recorded against its payment'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;

select is(
  (select count(*)::integer from better_supabase.payments where id = current_setting('test.payment')::uuid),
  0,
  'another organization reads none of Acme''s payments'
);

select * from finish();
rollback;
