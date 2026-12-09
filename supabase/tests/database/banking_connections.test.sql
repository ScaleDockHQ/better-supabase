-- Bank connections and cross-source import dedupe (ADR 1329). The Acme owner
-- (…a1) links a bank account to a feed provider with a tenant-bound
-- credential_ref, the renewal sweep announces a consent that ends soon once,
-- and an import over a day a feed already holds adds nothing. Run with
-- `supabase test db`.
begin;
select plan(10);

select table_privs_are('better_supabase', 'bank_connections', 'authenticated', '{}'::text[],
  'authenticated has no privileges on bank connections; the functions read them');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

create temporary table ids (name text primary key, id uuid) on commit drop;
insert into ids values ('account', (better_supabase.upsert_bank_account('00000000-0000-4000-8000-000000000001',
  '{"name": "Feed", "iban": "NL02ABNA0123456789", "currency": "EUR"}') ->> 'id')::uuid);

select throws_ok(
  $$select better_supabase.upsert_bank_connection((select id from ids where name = 'account'),
    '{"provider": "ponto", "providerRef": "acc-1", "credentialRef": {"provider": "vault", "secret": "ponto/1"}}')$$,
  '42501',
  null,
  'a credential_ref without the organization is refused'
);

select is(
  (better_supabase.upsert_bank_connection((select id from ids where name = 'account'),
    '{"provider": "ponto", "providerRef": "acc-1", "consentExpiresAt": "2099-01-01T00:00:00Z",
      "credentialRef": {"provider": "vault", "secret": "ponto/1", "tenant": "00000000-0000-4000-8000-000000000001"}}')
    ->> 'status'),
  'active',
  'the owner saves a connection with a tenant-bound credential_ref'
);
select is(
  (better_supabase.get_bank_connection((select id from ids where name = 'account')) ->> 'providerRef'),
  'acc-1',
  'the connection reads back through its function'
);
select throws_ok(
  $$select better_supabase.notify_bank_consents(14)$$,
  '42501',
  null,
  'only the service role runs the renewal sweep'
);

reset role;
grant select on ids to service_role;
update better_supabase.bank_connections set consent_expires_at = now() + interval '10 days';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(
  jsonb_array_length(better_supabase.notify_bank_consents(14)),
  1,
  'a consent that ends within the window is announced'
);
select is(
  jsonb_array_length(better_supabase.notify_bank_consents(14)),
  0,
  'and only once'
);
select is(
  (select count(*) from better_supabase.outbox_events where type = 'bank_connection.renewal_requested'),
  1::bigint,
  'the event is in the outbox'
);

-- A feed page and then a file over the same day: the file adds only the new line.
select better_supabase.import_bank_statement((select id from ids where name = 'account'),
  '{"reference": "feed:1", "format": "feed", "transactions": [
    {"externalId": "p-1", "bookedOn": "2026-10-01", "amount": "24200", "endToEndId": "E2E-42"}]}');
select is(
  (better_supabase.import_bank_statement((select id from ids where name = 'account'),
    '{"reference": "file:1", "format": "camt053", "transactions": [
      {"externalId": "BANK-1", "bookedOn": "2026-10-01", "amount": "24200", "endToEndId": "E2E-42"},
      {"externalId": "BANK-2", "bookedOn": "2026-10-02", "amount": "-500"}]}') ->> 'imported')::int,
  1,
  'a file over a day the feed holds adds only the new line'
);
select is(
  (select count(*) from better_supabase.bank_transactions
   where account_id = (select id from ids where name = 'account')),
  2::bigint,
  'the account holds each booking once'
);

select * from finish();
rollback;
