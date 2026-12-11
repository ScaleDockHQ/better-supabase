-- update_invoice: an expectedVersion that no longer matches the invoice's
-- updated_at refuses the update with the STALE_WRITE hint (SQLSTATE BS409), and
-- a matching one or none applies it (ADR 0809). Run with `supabase test db`.
begin;
select plan(4);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('test.draft', (better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001', '{"title": "Versioned", "currency": "EUR"}'::jsonb,
  '[{"description": "Work", "quantity": 1, "unitAmount": "10000"}]'::jsonb) ->> 'id'), true);
select set_config('test.seen', (select updated_at::text from better_supabase.invoices where id = current_setting('test.draft')::uuid), true);

select is(
  better_supabase.update_invoice(current_setting('test.draft')::uuid,
    jsonb_build_object('title', 'First', 'expectedVersion', current_setting('test.seen'))) ->> 'title',
  'First',
  'a matching expectedVersion applies the update'
);

-- The bsb_updated_at trigger stamps now(), which is fixed inside this
-- transaction, so triggers are off while the test moves updated_at.
reset role;
set local session_replication_role = replica;
update better_supabase.invoices set updated_at = updated_at + interval '1 second' where id = current_setting('test.draft')::uuid;
set local session_replication_role = origin;
set local role service_role;

select throws_ok(
  format($q$select better_supabase.update_invoice(%L::uuid, jsonb_build_object('title', 'Second', 'expectedVersion', %L))$q$,
    current_setting('test.draft'), current_setting('test.seen')),
  'BS409',
  'the invoice changed since it was read',
  'a stale expectedVersion is refused'
);

select is(
  (select title from better_supabase.invoices where id = current_setting('test.draft')::uuid),
  'First',
  'a refused update changes nothing'
);

select is(
  better_supabase.update_invoice(current_setting('test.draft')::uuid, jsonb_build_object('title', 'Third')) ->> 'title',
  'Third',
  'an update without expectedVersion still applies'
);

select * from finish();
rollback;
