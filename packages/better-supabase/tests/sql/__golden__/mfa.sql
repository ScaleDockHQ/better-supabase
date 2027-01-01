-- ==== alone: schema supabase/schemas/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:500e77a17b5127363807c0b5f60d739d95e753ad6c483e312534850ca4e9e550
-- mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block-data mfa
-- @bsb-hash sha256:9d4b5127d519e3599828ad8e00823159b8b2ab5ac1a9e736125a63a738f7c611
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mfa', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:f72389ba92fbfd474f918f697b66f72db065702d3028580400536c401ea804df
-- mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));

-- What mfa declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_mfa"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"mfa","level":0,"tables":[
  {"name":"better_supabase.sign_in_policies","table":"\"better_supabase\".\"sign_in_policies\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_mfa"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_mfa"() to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block-data mfa
-- @bsb-hash sha256:9d4b5127d519e3599828ad8e00823159b8b2ab5ac1a9e736125a63a738f7c611
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mfa', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:8cc4c01e39bf26519c13fae08280d834265a2a52afb612b5c8ec1c600fb7d8b8
-- mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;

-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block-data mfa
-- @bsb-hash sha256:9d4b5127d519e3599828ad8e00823159b8b2ab5ac1a9e736125a63a738f7c611
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mfa', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:acda099f08070ef0967d89a17844341f9385baf7229ba0d22f415f0d5c73a5ea
-- mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));

-- blocks.mfa.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.




-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block-data mfa
-- @bsb-hash sha256:9d4b5127d519e3599828ad8e00823159b8b2ab5ac1a9e736125a63a738f7c611
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mfa', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:500e77a17b5127363807c0b5f60d739d95e753ad6c483e312534850ca4e9e550
-- mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block-data mfa
-- @bsb-hash sha256:9d4b5127d519e3599828ad8e00823159b8b2ab5ac1a9e736125a63a738f7c611
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mfa', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:500e77a17b5127363807c0b5f60d739d95e753ad6c483e312534850ca4e9e550
-- mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_015_mfa.sql
-- better-supabase module: mfa
-- @bsb-block-data mfa
-- @bsb-hash sha256:9d4b5127d519e3599828ad8e00823159b8b2ab5ac1a9e736125a63a738f7c611
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mfa', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
