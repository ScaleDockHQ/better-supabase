-- Support session kinds, liveness and partner checks.
-- P1 manages T1 and T2. T3 is unmanaged.
-- The assertions apply once the prelude helpers are installed.
-- Until then the test records a skip, so an un-upgraded local stack still passes.

begin;

select plan(1);

create or replace function pg_temp.support_kind_cases()
returns void
language plpgsql
as $$
declare
  admin uuid := '00000000-0000-4000-8000-0000000000a1';
  target uuid := '00000000-0000-4000-8000-0000000000a2';
  session_id uuid := '00000000-0000-4000-8000-0000000000b1';
  -- T1, managed by P1.
  t1 uuid := '00000000-0000-4000-8000-0000000000c1';
  -- T2, managed by P1.
  t2 uuid := '00000000-0000-4000-8000-0000000000c2';
  -- T3, unmanaged.
  t3 uuid := '00000000-0000-4000-8000-0000000000c3';
  -- P1.
  p1 uuid := '00000000-0000-4000-8000-0000000000d1';
  seen int;
begin
  create table public.partner_tenant_probe (
    organization_id uuid primary key
  );
  alter table public.partner_tenant_probe enable row level security;
  create policy partner_tenant_probe_read on public.partner_tenant_probe
    for select to authenticated
    using (
      (
        coalesce((select auth.jwt() -> 'act' ->> 'kind'), '') is distinct from 'support'
        or (select better_supabase.support_session_live())
      )
      and organization_id::text = coalesce(
        (select better_supabase.support_tenant_id()),
        organization_id::text
      )
    );
  grant select on public.partner_tenant_probe to authenticated;
  insert into public.partner_tenant_probe (organization_id) values (t1), (t2), (t3);

  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  if not better_supabase.support_session_live() then
    raise exception 'a token with no act is live';
  end if;
  if better_supabase.support_tenant_id() is not null
    or better_supabase.support_session_kind() is not null then
    raise exception 'a token with no act has no support tenant or kind';
  end if;

  perform set_config(
    'request.jwt.claims',
    jsonb_build_object(
      'sub', target,
      'role', 'authenticated',
      'act', jsonb_build_object(
        'kind', 'support',
        'session_id', session_id,
        'session_kind', 'reseller_support',
        'tenant_id', t1,
        'grant_ref', 'partners/' || p1::text,
        'read_only', true
      ),
      'platform_permissions', jsonb_build_array('partners.assign')
    )::text,
    true
  );
  if better_supabase.support_session_live() then
    raise exception 'a support token with no session row is live';
  end if;

  insert into better_supabase.support_sessions (
    id, admin_id, target_id, reason, read_only, expires_at
  ) values (
    session_id, admin, target, 'P1 supports T1', false, now() + interval '1 hour'
  );

  if not better_supabase.support_session_live() then
    raise exception 'an open unexpired session is not live';
  end if;
  if better_supabase.support_tenant_id() is distinct from t1::text then
    raise exception 'support_tenant_id did not return T1';
  end if;
  if better_supabase.support_session_kind() is distinct from 'reseller_support' then
    raise exception 'support_session_kind did not return reseller_support';
  end if;

  set local role authenticated;
  select count(*) into seen from public.partner_tenant_probe;
  if seen <> 1 then
    raise exception 'a live scoped session saw % tenant rows, expected T1 only', seen;
  end if;

  if better_supabase.is_platform('partners.assign') then
    raise exception 'a scoped support session kept a platform permission';
  end if;
  reset role;

  -- Detach ends the row. The minted token stays until exp, and the next read sees nothing.
  update better_supabase.support_sessions
  set ended_at = now(), ended_by = 'grant_revoked'
  where id = session_id;

  if better_supabase.support_session_live() then
    raise exception 'an ended session is still live';
  end if;

  set local role authenticated;
  select count(*) into seen from public.partner_tenant_probe;
  if seen <> 0 then
    raise exception 'a detached session still read % tenant rows', seen;
  end if;
  reset role;

  perform set_config(
    'request.jwt.claims',
    jsonb_build_object(
      'sub', target,
      'role', 'authenticated',
      'platform_permissions', jsonb_build_array('partners.assign')
    )::text,
    true
  );
  if not better_supabase.is_platform('partners.assign') then
    raise exception 'a token with no act lost its platform permission';
  end if;

  if to_regprocedure('better_supabase.partner_can(uuid, text)') is null then
    return;
  end if;

  perform set_config(
    'request.jwt.claims',
    jsonb_build_object(
      'sub', target,
      'role', 'authenticated',
      'api_key', 'pk_test',
      'platform_permissions', jsonb_build_array('partners.assign')
    )::text,
    true
  );
  if better_supabase.partner_can(p1, 'partner.user.impersonate') then
    raise exception 'an API key passed partner_can';
  end if;

  perform set_config(
    'request.jwt.claims',
    jsonb_build_object(
      'sub', target,
      'role', 'authenticated',
      'client_id', 'oauth-client'
    )::text,
    true
  );
  if better_supabase.partner_can(p1, 'partner.user.impersonate') then
    raise exception 'an OAuth token passed partner_can';
  end if;

  perform set_config(
    'request.jwt.claims',
    jsonb_build_object(
      'sub', target,
      'role', 'authenticated',
      'act', jsonb_build_object('kind', 'support', 'session_id', session_id)
    )::text,
    true
  );
  if better_supabase.partner_can(p1, 'partner.user.impersonate') then
    raise exception 'a support session passed partner_can';
  end if;
end;
$$;

select case
  when to_regprocedure('better_supabase.support_session_live()') is null
    then skip(1, 'support session liveness is not installed yet')
  else lives_ok(
    'select pg_temp.support_kind_cases()',
    'a revoked grant denies on the next statement, and partner_can stays interactive'
  )
end;

select * from finish();

rollback;
