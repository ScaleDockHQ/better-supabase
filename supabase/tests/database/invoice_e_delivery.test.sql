-- Participant ids and the e-invoice delivery log. Ann (…a1) owns Acme (…0001);
-- Carl (…a3) owns Globex (…0002).
begin;
select plan(70);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.invoice', better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Fence", "currency": "EUR"}',
  '[{"description": "Panels", "quantity": 2, "unitAmount": "5000", "taxRateBps": 2100}]'
) ->> 'id', true);
select lives_ok(
  format($$select better_supabase.issue_invoice(%L, current_date)$$, current_setting('test.invoice')),
  'the invoice is issued'
);

select is(
  better_supabase.set_invoice_e_endpoint('00000000-0000-4000-8000-000000000001', 'organization', '00000000-0000-4000-8000-000000000001', '0106', '12345678'),
  '{"scheme": "0106", "id": "12345678"}'::jsonb,
  'the organization gets a participant id'
);
select is(
  better_supabase.e_invoice_endpoints(current_setting('test.invoice')::uuid) -> 'seller',
  '{"scheme": "0106", "id": "12345678"}'::jsonb,
  'the seller reads the organization id when its legal entity has none'
);
select throws_ok(
  $$select better_supabase.set_invoice_e_endpoint('00000000-0000-4000-8000-000000000001', 'organization', '00000000-0000-4000-8000-000000000001', '01', 'x')$$,
  '22023',
  null,
  'a scheme is four digits'
);

select is(
  better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'outbound', 'ap', 'm-1', 'peppol-bis-3', null, current_setting('test.invoice')::uuid, null, repeat('a', 64)) ->> 'created',
  'true',
  'a send is logged'
);
select is(
  better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'outbound', 'ap', 'm-1', 'peppol-bis-3', null, current_setting('test.invoice')::uuid, null, repeat('a', 64)) ->> 'created',
  'false',
  'the same message id is logged once'
);
select is(
  better_supabase.set_e_invoice_delivery_state(
    (better_supabase.list_e_invoice_deliveries('00000000-0000-4000-8000-000000000001', 'outbound', 'queued') -> 0 ->> 'id')::uuid,
    'delivered'
  ) ->> 'state',
  'delivered',
  'a queued delivery is delivered'
);
select throws_ok(
  format(
    $$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'pending')$$,
    better_supabase.list_e_invoice_deliveries('00000000-0000-4000-8000-000000000001', 'outbound', 'delivered') -> 0 ->> 'id'
  ),
  '55000',
  null,
  'a delivered one does not move back'
);
select is(
  better_supabase.set_e_invoice_delivery_state(
    (better_supabase.list_e_invoice_deliveries('00000000-0000-4000-8000-000000000001', 'outbound', 'delivered') -> 0 ->> 'id')::uuid,
    'approved'
  ) ->> 'retentionRequired',
  'true',
  'the buyer approves it, and the sent document is kept for retention'
);

select set_config('test.ready', better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'outbound', 'ap', null, 'peppol-bis-3', null, current_setting('test.invoice')::uuid) -> 'delivery' ->> 'id', true);
select is(
  (select state || ':' || retention_required::text from better_supabase.e_invoice_deliveries where id = current_setting('test.ready')::uuid),
  'ready:false',
  'a document not yet handed over is ready, without a message id or retention'
);
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'queued')$$, current_setting('test.ready')),
  '22023',
  null,
  'a ready delivery is queued only with a message id'
);
select is(
  better_supabase.set_e_invoice_delivery_state(current_setting('test.ready')::uuid, 'queued', null, null, 'm-3') ->> 'messageId',
  'm-3',
  'queuing names the channel''s message id'
);
select is(
  better_supabase.find_e_invoice_delivery('ap', 'm-3', '00000000-0000-4000-8000-000000000001') ->> 'state',
  'queued',
  'a message id finds its delivery'
);
select throws_ok(
  $$select better_supabase.find_e_invoice_delivery('ap', 'm-3')$$,
  '42501',
  null,
  'only the service role looks a message up across organizations'
);
select is(
  jsonb_array_length(better_supabase.list_e_invoice_deliveries('00000000-0000-4000-8000-000000000001', null, null, current_setting('test.invoice')::uuid)),
  2,
  'the log lists the invoice''s deliveries'
);
select is(
  better_supabase.set_e_invoice_registration('00000000-0000-4000-8000-000000000001', 'organization', '00000000-0000-4000-8000-000000000001', 'ap', 'receiver') ->> 'registration',
  'receiver',
  'the organization is registered to receive'
);
select is(
  better_supabase.list_e_invoice_registrations('00000000-0000-4000-8000-000000000001') -> 0 ->> 'registration',
  'receiver',
  'the registration is listed with the participant id'
);
select throws_ok(
  $$select better_supabase.set_e_invoice_registration('00000000-0000-4000-8000-000000000001', 'legal_entity', 'none', 'ap', 'receiver')$$,
  'P0002',
  null,
  'a party without a participant id cannot register'
);
select is(
  better_supabase.find_e_endpoint_party('00000000-0000-4000-8000-000000000001', '0106', '12345678') ->> 'partyKind',
  'organization',
  'a participant id finds its party'
);

-- Invoice responses: the queued delivery m-3 is answered, the approved m-1 paid.
select is(
  better_supabase.record_e_invoice_response(current_setting('test.ready')::uuid, 'UQ', 'REF: which order?') #>> '{delivery,state}',
  'delivered',
  'a query proves the document arrived and leaves it open'
);
select is(
  (select response_code || ':' || reason from better_supabase.e_invoice_deliveries where id = current_setting('test.ready')::uuid),
  'UQ:REF: which order?',
  'the log keeps the code and the reason'
);
select is(
  better_supabase.record_e_invoice_response(current_setting('test.ready')::uuid, 'AB') ->> 'changed',
  'false',
  'an older response changes nothing'
);
select is(
  better_supabase.record_e_invoice_response(current_setting('test.ready')::uuid, 're', 'PRI') #>> '{delivery,state}',
  'rejected',
  'a rejection ends it'
);
select is(
  better_supabase.record_e_invoice_response(current_setting('test.ready')::uuid, 'AP') ->> 'changed',
  'false',
  'an approval after a rejection changes nothing'
);
select is(
  better_supabase.record_e_invoice_response(
    (better_supabase.list_e_invoice_deliveries('00000000-0000-4000-8000-000000000001', 'outbound', 'approved') -> 0 ->> 'id')::uuid, 'PD'
  ) #>> '{delivery,responseCode}',
  'PD',
  'an approved delivery is paid'
);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'XX')$$, current_setting('test.ready')),
  '22023',
  null,
  'an unknown code is refused'
);
select set_config('test.unmatched', better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'inbound', 'ap', 'in-1') -> 'delivery' ->> 'id', true);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'RE')$$, current_setting('test.unmatched')),
  '55000',
  null,
  'a document that matched no supplier has no response'
);

reset role;
select is(
  (select array_agg(payload ->> 'responseCode' order by position) from better_supabase.outbox_events
    where payload ->> 'invoiceId' = current_setting('test.invoice') and type = 'invoice.e_invoice_responded'),
  array['UQ', 'RE', 'PD'],
  'each recorded response is an event with its code'
);
select is(
  (select count(*)::integer from better_supabase.outbox_events
    where payload ->> 'invoiceId' = current_setting('test.invoice') and type = 'invoice.e_invoice_rejected'),
  1,
  'the rejection records its own event'
);

-- An agent that acts for Ann says it is working on a supplier's invoice, and
-- can't accept it for her.
update better_supabase.e_invoice_deliveries set state = 'delivered', invoice_id = current_setting('test.invoice')::uuid
where id = current_setting('test.unmatched')::uuid;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select is(
  better_supabase.record_e_invoice_response(current_setting('test.unmatched')::uuid, 'IP') ->> 'changed',
  'true',
  'an agent may say an invoice is in process'
);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.unmatched')),
  '42501',
  'Only the user may do this, not an agent or client acting for them',
  'an agent may not accept a supplier''s invoice'
);
reset role;

-- An open support session that may write.
insert into better_supabase.support_sessions (
  id, admin_id, target_id, reason, read_only, expires_at
) values (
  '00000000-0000-4000-8000-0000000005e2',
  '00000000-0000-4000-8000-0000000000a2',
  '00000000-0000-4000-8000-0000000000a1',
  'ticket',
  false,
  now() + interval '1 hour'
);

-- The decision on a supplier's invoice, by every path, for everyone who may hold
-- Ann's rights. in-2 is a received draft bill.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select set_config('test.bill', better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Steel", "currency": "EUR", "direction": "purchase"}',
  '[{"description": "Beams", "quantity": 1, "unitAmount": "9000", "taxRateBps": 2100}]'
) ->> 'id', true);
select set_config('test.in', better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'inbound', 'ap', 'in-2', null, 'received', current_setting('test.bill')::uuid) -> 'delivery' ->> 'id', true);
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'approved')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an agent may not approve a received invoice by its state'
);
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'rejected')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an agent may not reject one by its state'
);
select throws_ok(
  format($$select better_supabase.accept_e_invoice(%L::uuid)$$, current_setting('test.in')),
  '42501', 'Only the user may decide this, not an agent or client acting for them',
  'an agent may not accept one with its bill'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an agent may not reserve an answer that accepts'
);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'RE')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an agent may not record an answer that rejects'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","client_id":"oauth-client","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'approved')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an OAuth client may not approve a received invoice by its state'
);
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'rejected')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an OAuth client may not reject one by its state'
);
select throws_ok(
  format($$select better_supabase.accept_e_invoice(%L::uuid)$$, current_setting('test.in')),
  '42501', 'Only the user may decide this, not an agent or client acting for them',
  'an OAuth client may not accept one with its bill'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an OAuth client may not reserve an answer that accepts'
);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'RE')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'an OAuth client may not record an answer that rejects'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"support","sub":"00000000-0000-4000-8000-0000000000a2","session_id":"00000000-0000-4000-8000-0000000005e2","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'approved')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'a support session may not approve a received invoice by its state'
);
select throws_ok(
  format($$select better_supabase.set_e_invoice_delivery_state(%L::uuid, 'rejected')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'a support session may not reject one by its state'
);
select throws_ok(
  format($$select better_supabase.accept_e_invoice(%L::uuid)$$, current_setting('test.in')),
  '42501', 'Only the user may decide this, not an agent or client acting for them',
  'a support session may not accept one with its bill'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'a support session may not reserve an answer that accepts'
);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'RE')$$, current_setting('test.in')),
  '42501', 'Only the user may do this, not an agent or client acting for them',
  'a support session may not record an answer that rejects'
);
reset role;
select is(
  (select d.state || ':' || i.status::text from better_supabase.e_invoice_deliveries d join better_supabase.invoices i on i.id = d.invoice_id
    where d.id = current_setting('test.in')::uuid),
  'received:draft',
  'nothing moved, and no bill was issued'
);

-- One answer at a time, the same id for a retry.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select set_config('test.response', better_supabase.reserve_e_invoice_response(current_setting('test.in')::uuid, 'UQ') ->> 'responseId', true);
select isnt(current_setting('test.response'), '', 'a person reserves an answer');
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.in')),
  'PT409', 'the answer UQ is being sent to the seller', 'another answer waits while one is being sent'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'UQ', true)$$, current_setting('test.in')),
  'PT409', 'the answer UQ is being sent to the seller', 'and so does the same one'
);
select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'RE')$$, current_setting('test.in')),
  'PT409', 'the answer UQ is being sent to the seller', 'another answer is not recorded meanwhile'
);
select lives_ok(
  format($$select better_supabase.release_e_invoice_response(%L::uuid, gen_random_uuid())$$, current_setting('test.in')),
  'a release with another id does nothing'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'UQ')$$, current_setting('test.in')),
  'PT409', null, 'so the answer is still reserved'
);
select lives_ok(
  format($$select better_supabase.release_e_invoice_response(%L::uuid, %L::uuid)$$, current_setting('test.in'), current_setting('test.response')),
  'a failed send releases it'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.in')),
  'PT409', 'the answer UQ failed to send but may have reached the seller; send it again, or replace it when you know it did not',
  'another answer could contradict the one that may have arrived'
);
select is(
  better_supabase.reserve_e_invoice_response(current_setting('test.in')::uuid, 'UQ') ->> 'responseId',
  current_setting('test.response'),
  'a retry sends the same answer with the same id'
);
select is(
  better_supabase.record_e_invoice_response(current_setting('test.in')::uuid, 'UQ') ->> 'changed',
  'true',
  'the sent answer is recorded'
);
select is(
  better_supabase.reserve_e_invoice_response(current_setting('test.in')::uuid, 'UQ') ->> 'reserved',
  'false',
  'an answer already given is not sent again'
);
select set_config('test.response', better_supabase.reserve_e_invoice_response(current_setting('test.in')::uuid, 'RE') ->> 'responseId', true);
select throws_ok(
  format($$select better_supabase.accept_e_invoice(%L::uuid)$$, current_setting('test.in')),
  'PT409', null, 'a bill is not accepted while its rejection is being sent'
);
select lives_ok(
  format($$select better_supabase.release_e_invoice_response(%L::uuid, %L::uuid)$$, current_setting('test.in'), current_setting('test.response')),
  'the rejection failed to send'
);
select isnt(
  better_supabase.reserve_e_invoice_response(current_setting('test.in')::uuid, 'AP', true) ->> 'responseId',
  current_setting('test.response'),
  'a person who knows it did not arrive replaces it'
);
reset role;
update better_supabase.e_invoice_deliveries set pending_response_at = now() - interval '6 minutes' where id = current_setting('test.in')::uuid;
set local role authenticated;
select is(
  better_supabase.reserve_e_invoice_response(current_setting('test.in')::uuid, 'AP') ->> 'reserved',
  'true',
  'a reservation nobody finished runs out'
);
select throws_ok(
  format($$select better_supabase.reserve_e_invoice_response(%L::uuid, 'PD')$$, current_setting('test.ready')),
  '22023', null, 'a document that was sent is not answered'
);
select results_eq(
  format($$select r -> 'invoice' ->> 'status', r -> 'delivery' ->> 'state' from better_supabase.accept_e_invoice(%L::uuid) r$$, current_setting('test.in')),
  $$values ('issued', 'approved')$$,
  'a person accepts it: the bill is issued and the document approved'
);
select throws_ok(
  $$select better_supabase.accept_e_invoice(gen_random_uuid())$$, 'P0002', null, 'an unknown delivery is not accepted'
);
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select set_config('test.in3', better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'inbound', 'ap', 'in-3', null, 'received', current_setting('test.bill')::uuid) -> 'delivery' ->> 'id', true);
select is(
  better_supabase.set_e_invoice_delivery_state(current_setting('test.in3')::uuid, 'rejected') ->> 'state',
  'rejected',
  'the service role records a decision made elsewhere'
);
reset role;

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(
  better_supabase.find_e_endpoint_party(null, '0106', '12345678') ->> 'organizationId',
  '00000000-0000-4000-8000-000000000001',
  'the service role finds the organization of a participant id'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.e_invoice_endpoints(%L)$$, current_setting('test.invoice')),
  'P0002',
  null,
  'another organization cannot read the invoice''s ids'
);
select throws_ok(
  $$select better_supabase.record_e_invoice_delivery('00000000-0000-4000-8000-000000000001', 'inbound', 'ap', 'm-2')$$,
  '42501',
  null,
  'another organization cannot log a delivery'
);

select throws_ok(
  format($$select better_supabase.record_e_invoice_response(%L::uuid, 'AP')$$, current_setting('test.ready')),
  'P0002',
  null,
  'another organization cannot answer for it'
);

select * from finish();
rollback;
