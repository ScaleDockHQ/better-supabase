-- The restrictive policy blocks['mfa'].options.policies writes: a user with a
-- verified factor reaches the table only from an aal2 session, a user without
-- one keeps working, whatever client sends the request. The member …00a2 gets
-- a verified TOTP factor here; the owner …00a1 has none (supabase/seed.sql).
begin;
select plan(7);

create table public.mfa_probe (id int primary key);
alter table public.mfa_probe enable row level security;
create policy mfa_probe_all on public.mfa_probe for all to authenticated using (true) with check (true);
create policy bsb_mfa_satisfied on public.mfa_probe as restrictive
  for all to authenticated
  using ((select better_supabase.mfa_satisfied()))
  with check ((select better_supabase.mfa_satisfied()));
grant select, insert on public.mfa_probe to authenticated;
insert into public.mfa_probe values (1), (2);

insert into auth.mfa_factors (id, user_id, friendly_name, factor_type, status, created_at, updated_at)
values (gen_random_uuid(), '00000000-0000-4000-8000-0000000000a2', 'Phone', 'totp', 'verified', now(), now());

-- The member at aal1: the verified factor is not used yet.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","aal":"aal1"}', true);
set local role authenticated;

select is((select count(*)::int from public.mfa_probe), 0, 'aal1 with a verified factor reads no rows');
select throws_ok(
  $$insert into public.mfa_probe values (3)$$,
  '42501',
  null,
  'aal1 with a verified factor cannot write'
);
select ok(not better_supabase.mfa_satisfied(), 'mfa_satisfied() is false at aal1 with a verified factor');

-- The same member after the challenge.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","aal":"aal2"}', true);

select is((select count(*)::int from public.mfa_probe), 2, 'aal2 reads every row');
select lives_ok($$insert into public.mfa_probe values (3)$$, 'aal2 writes');

-- The owner never enrolled a factor.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","aal":"aal1"}', true);

select is((select count(*)::int from public.mfa_probe), 3, 'a user without a factor reads at aal1');

-- A token without an aal claim counts as aal1.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated"}', true);

select is((select count(*)::int from public.mfa_probe), 0, 'a token without aal is treated as aal1');

select * from finish();
rollback;
