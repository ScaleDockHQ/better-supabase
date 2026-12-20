-- better-supabase module: mfa
-- @bsb-block mfa@1 managed
-- @bsb-hash sha256:7df762c217d151edc32c0ee6fb23ad1b5b85795dae7b48d51f56205a5e7ed9e6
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
create or replace function better_supabase.mfa_satisfied (
  phishing_resistant boolean,
  max_age            interval
)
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
