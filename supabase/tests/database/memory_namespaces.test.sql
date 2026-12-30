-- memory_search over a list of namespaces against the seed. Ada (…a1, owner)
-- and Bob (…a2, member) are in Acme (…001), Gina (…a3) owns Globex (…002).
-- One search reads several namespaces of one tenant and one user, and never
-- the memory of another user or another tenant.
-- Run with `supabase test db`.
begin;
select plan(13);

insert into better_supabase.memories (tenant_id, owner_id, scope, kind, content, origin) values
  ('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'user', 'archival', 'ada drinks green tea', 'user'),
  ('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'user', 'archival', 'bob drinks black tea', 'user'),
  ('00000000-0000-4000-8000-000000000001', null, 'organization', 'archival', 'acme serves tea at four', 'user'),
  ('00000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3', 'user', 'archival', 'gina drinks mint tea', 'user'),
  ('00000000-0000-4000-8000-000000000002', null, 'organization', 'archival', 'globex serves tea at five', 'user');

-- The contents a search for "tea" returns, in order of content.
create function pg_temp.found(tenant uuid, ns jsonb)
returns text language sql as $$
  select coalesce(string_agg(hit ->> 'content', ', ' order by hit ->> 'content'), '')
  from jsonb_array_elements(better_supabase.memory_search(found.tenant, null, 'tea', found.ns, 20)) hit
$$;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001', '{"scope":"user"}'),
  'bob drinks black tea',
  'one namespace, as before'
);
select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001', '[{"scope":"user"},{"scope":"organization"}]'),
  'acme serves tea at four, bob drinks black tea',
  'a list reads the user and the organization namespace in one search'
);
select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001', '[{"scope":"user"},{"scope":"user"},{"scope":"organization"}]'),
  'acme serves tea at four, bob drinks black tea',
  'a namespace named twice is read once'
);
select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001',
    '[{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a1"},{"scope":"organization"}]'),
  'acme serves tea at four, bob drinks black tea',
  'a signed-in caller reads their own memory, whatever owner a namespace names'
);
select throws_ok(
  $$select pg_temp.found('00000000-0000-4000-8000-000000000002', '[{"scope":"user"},{"scope":"organization"}]')$$,
  '42501', 'you may not use memory here',
  'a list does not reach another tenant'
);
select throws_ok(
  $$select pg_temp.found('00000000-0000-4000-8000-000000000001', '[]')$$,
  '22023', 'a memory search names 1 to 20 namespaces, not 0',
  'an empty list is refused'
);
select throws_ok(
  $$select pg_temp.found('00000000-0000-4000-8000-000000000001',
    (select jsonb_agg('{"scope":"user"}'::jsonb) from generate_series(1, 21)))$$,
  '22023', 'a memory search names 1 to 20 namespaces, not 21',
  'more than 20 namespaces are refused'
);
select throws_ok(
  $$select pg_temp.found('00000000-0000-4000-8000-000000000001', '[{"scope":"user"},{"scope":"project"}]')$$,
  '22023', null,
  'each namespace of a list is checked'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001',
    '[{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a1"},{"scope":"organization"}]'),
  'acme serves tea at four, ada drinks green tea',
  'the service role reads the namespaces of the user it names'
);
select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001',
    '[{"scope":"organization"},{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a1"}]'),
  'acme serves tea at four, ada drinks green tea',
  'a shared namespace may come before a personal one'
);
select throws_ok(
  $$select pg_temp.found('00000000-0000-4000-8000-000000000001',
    '[{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a1"},{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a2"}]')$$,
  '22023', 'ns {"scope": "user", "owner_id": "00000000-0000-4000-8000-0000000000a2"} names another user than the namespaces before it',
  'the service role does not read two users in one search'
);
select is(
  pg_temp.found('00000000-0000-4000-8000-000000000001',
    '[{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a3"},{"scope":"organization"}]'),
  'acme serves tea at four',
  'the memory of a user in another tenant is not in this one'
);
select is(
  pg_temp.found('00000000-0000-4000-8000-000000000002',
    '[{"scope":"user","owner_id":"00000000-0000-4000-8000-0000000000a3"},{"scope":"organization"}]'),
  'gina drinks mint tea, globex serves tea at five',
  'a search reads the one tenant it names'
);

select * from finish();
rollback;
