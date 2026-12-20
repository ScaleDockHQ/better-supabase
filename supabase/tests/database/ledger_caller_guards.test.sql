-- The ledger's write functions refuse a read-only session, holds included,
-- and list_ledger_accounts without a tenant reads only the caller's member
-- tenants: an account the caller owns in another organization stays out.
begin;
insert into public.organizations (id, name, slug)
values
  ('00000000-0000-4000-8000-000000f20001', 'Acme', 'acme-ledger-guards'),
  ('00000000-0000-4000-8000-000000f20002', 'Globex', 'globex-ledger-guards');
insert into public.memberships (organization_id, user_id, role)
select m.organization_id, m.user_id, r.id
from (values
  ('00000000-0000-4000-8000-000000f20001'::uuid, '00000000-0000-4000-8000-0000000000a1'::uuid, 'owner'),
  ('00000000-0000-4000-8000-000000f20002'::uuid, '00000000-0000-4000-8000-0000000000a2'::uuid, 'owner')
) m (organization_id, user_id, role)
join better_supabase.roles r on r.key = m.role;
insert into public.subscriptions (organization_id, plan_key, status, current_period_end)
values
  ('00000000-0000-4000-8000-000000f20001', 'pro', 'active', now() + interval '18 days'),
  ('00000000-0000-4000-8000-000000f20002', 'pro', 'active', now() + interval '18 days');
select plan(8);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('test.foreign', better_supabase.open_ledger_account(
  '00000000-0000-4000-8000-000000f20002', 'credit', 'credit:foreign', 'Foreign credit', 'EUR',
  owner_id => '00000000-0000-4000-8000-0000000000a1'
) ->> 'id', true);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f20001"}}',
  true
);
set local role authenticated;

select set_config('test.credit', better_supabase.open_ledger_account(
  '00000000-0000-4000-8000-000000f20001', 'credit', 'credit:guards', 'Store credit', 'EUR'
) ->> 'id', true);
select set_config('test.source', better_supabase.open_ledger_account(
  '00000000-0000-4000-8000-000000f20001', 'credit_source', 'credit:guards-source', 'Promotions', 'EUR',
  allow_negative => true
) ->> 'id', true);
select lives_ok(
  format($$select better_supabase.post_ledger_transaction('00000000-0000-4000-8000-000000f20001', 'credit.grant', '[{"account":"%s","amount":"2000"},{"account":"%s","amount":"-2000"}]')$$,
    current_setting('test.credit'), current_setting('test.source')),
  'the member posts with their own session'
);
select set_config('test.hold', better_supabase.place_ledger_hold(
  current_setting('test.credit')::uuid, 500
) ->> 'id', true);

select ok(
  not exists (
    select 1 from jsonb_array_elements(better_supabase.list_ledger_accounts(null)) x
    where x ->> 'id' = current_setting('test.foreign')
  ),
  'without a tenant, an account the caller owns in another organization is not listed'
);
select ok(
  exists (
    select 1 from jsonb_array_elements(better_supabase.list_ledger_accounts(null)) x
    where x ->> 'id' = current_setting('test.credit')
  ),
  'without a tenant, the accounts of the member tenants are listed'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f20001"},"act":{"kind":"agent","sub":"agent-7"}}',
  true
);

select throws_ok(
  format($$select better_supabase.place_ledger_hold('%s', 100)$$, current_setting('test.credit')),
  '42501',
  'This session is read-only',
  'a read-only agent cannot place a hold'
);
select throws_ok(
  format($$select better_supabase.release_ledger_hold('%s')$$, current_setting('test.hold')),
  '42501',
  'This session is read-only',
  'a read-only agent cannot release a hold'
);
select throws_ok(
  format($$select better_supabase.post_ledger_transaction('00000000-0000-4000-8000-000000f20001', 'credit.grant', '[{"account":"%s","amount":"1"},{"account":"%s","amount":"-1"}]')$$,
    current_setting('test.credit'), current_setting('test.source')),
  '42501',
  null,
  'a read-only agent cannot post'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f20001"},"act":{"kind":"support","sub":"00000000-0000-4000-8000-0000000000a2","session_id":"00000000-0000-4000-8000-0000000005e9","read_only":true}}',
  true
);

select throws_ok(
  format($$select better_supabase.release_ledger_hold('%s')$$, current_setting('test.hold')),
  '42501',
  'This session is read-only',
  'a read-only support session cannot release a hold'
);

reset role;
select is(
  (select status::text from better_supabase.ledger_holds where id = current_setting('test.hold')::uuid),
  'active',
  'the hold stays active'
);

select * from finish();
rollback;
