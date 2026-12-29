-- The credential list of a due purge reads every block's credential columns.
-- payment_accounts keeps the name of a credential as text, which is not a ref.
begin;

create extension if not exists pgtap with schema extensions;

select plan(2);

insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-0000000c4ed1', 'Credential names', 'credential-names');

insert into better_supabase.payment_accounts (tenant_id, provider, reference, credential_ref)
values ('00000000-0000-4000-8000-0000000c4ed1', 'stripe', 'acct_names', 'stripe-key');

insert into better_supabase.organization_deletions (tenant_id, purge_at)
values ('00000000-0000-4000-8000-0000000c4ed1', now() - interval '1 minute');

select lives_ok(
  $$ select better_supabase.organization_credential_refs('00000000-0000-4000-8000-0000000c4ed1') $$,
  'a text credential_ref does not stop the purge'
);

select is(
  better_supabase.organization_credential_refs('00000000-0000-4000-8000-0000000c4ed1'),
  '[]'::jsonb,
  'the name is not listed as a ref to revoke'
);

select * from finish();

rollback;
