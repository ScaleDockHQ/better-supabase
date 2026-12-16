-- The status machine a block declares (ADR 1434), on quotes: each move gets a
-- history row and one event that names it, a member reads the history through
-- the record's own policies, and a move the machine doesn't have is refused.
-- Ann (…a1) owns Acme (…0001); Carl (…a3) owns Globex (…0002).
begin;
select plan(9);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select set_config('test.id', better_supabase.create_quote(
  '00000000-0000-4000-8000-000000000001', '{"title": "Fence", "currency": "EUR"}',
  '[{"description": "Panels", "quantity": 2, "unitAmount": "5000"}]') ->> 'id', true);
select better_supabase.send_quote(current_setting('test.id')::uuid);
select better_supabase.decide_quote(current_setting('test.id')::uuid, 'accepted', null, 'Cleo');

select is(
  (select jsonb_agg(jsonb_build_array(e ->> 'from', e ->> 'to') order by e ->> 'to' desc)
    from jsonb_array_elements(better_supabase.list_status_history('quote', current_setting('test.id'))) e),
  '[["draft", "sent"], ["sent", "accepted"]]'::jsonb,
  'the history has both moves'
);
select is(
  (select count(*)::integer from better_supabase.status_history where subject_type = 'quote' and subject_id = current_setting('test.id')),
  2,
  'a member reads the rows through the quote''s own policies'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
select is(
  (select count(*)::integer from better_supabase.status_history where subject_type = 'quote' and subject_id = current_setting('test.id')),
  0,
  'a member of another organization reads none of them'
);
select throws_ok(
  format($$select better_supabase.list_status_history('quote', %L)$$, current_setting('test.id')),
  'P0002', null,
  'and gets no such record from the reader'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(
  (select jsonb_agg(payload ->> 'transition' order by position) from better_supabase.outbox_events
    where type = 'quote.status_changed' and payload ->> 'id' = current_setting('test.id')),
  '["send", "accept"]'::jsonb,
  'each move records one event with its name'
);
select is(
  (select jsonb_agg(distinct tenant_id) from better_supabase.outbox_events
    where type = 'quote.status_changed' and payload ->> 'id' = current_setting('test.id')),
  '["00000000-0000-4000-8000-000000000001"]'::jsonb,
  'in the organization of the quote'
);

select throws_ok(
  format($$update better_supabase.quotes set status = 'draft' where id = %L$$, current_setting('test.id')),
  '22023', 'the quote can''t move from accepted to draft',
  'an accepted quote stays accepted, for the service role too'
);

select set_config('better_supabase.import_run', gen_random_uuid()::text, true);
select lives_ok(
  format($$update better_supabase.quotes set status = 'draft' where id = %L$$, current_setting('test.id')),
  'an import run may set any status'
);
select is(
  (select count(*)::integer from better_supabase.outbox_events
    where type = 'quote.status_changed' and payload ->> 'id' = current_setting('test.id')),
  2,
  'and records no event'
);

select * from finish();
rollback;
