-- The caller's own API keys: an OAuth client, an API key or an agent reaches
-- them only when its scopes carry api_keys.own, as create_api_key requires.
-- The owner's own session is not narrowed. …00a1 owns Acme (supabase/seed.sql).
begin;
select plan(6);

create function pg_temp.as_claims(claims jsonb) returns void
language sql as $$
  select set_config('request.jwt.claims', claims::text, true)
$$;

insert into better_supabase.api_keys (id, user_id, name, prefix, public_id, secret_hash, scopes)
values (
  '00000000-0000-4000-8000-0000000008a1',
  '00000000-0000-4000-8000-0000000000a1',
  'Own key',
  'sk',
  'a1a1a1a1a1a1a1a1',
  repeat('a', 64),
  '{}'
);

set local role authenticated;

select pg_temp.as_claims('{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}');
select is(
  (select count(*)::integer from jsonb_array_elements(api.list_api_keys()) k where k ->> 'id' = '00000000-0000-4000-8000-0000000008a1'),
  1,
  'the user lists their own key'
);

select pg_temp.as_claims('{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","client_id":"c1","scope":"mcp:read"}');
select is(
  (select count(*)::integer from jsonb_array_elements(api.list_api_keys()) k where k ->> 'id' = '00000000-0000-4000-8000-0000000008a1'),
  0,
  'an OAuth client without api_keys.own does not list the key'
);
select is(
  (select count(*)::integer from jsonb_array_elements(api.page_api_keys(null, '{}') -> 'items') k where k ->> 'id' = '00000000-0000-4000-8000-0000000008a1'),
  0,
  'nor page it'
);
select throws_ok(
  $$select api.revoke_api_key('00000000-0000-4000-8000-0000000008a1')$$,
  'P0002',
  'API key not found',
  'nor revoke it'
);

select pg_temp.as_claims('{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","api_key":{"id":"k1","scopes":["members.read"]}}');
select is(
  (select count(*)::integer from jsonb_array_elements(api.list_api_keys()) k where k ->> 'id' = '00000000-0000-4000-8000-0000000008a1'),
  0,
  'an API key without api_keys.own does not list it'
);

select pg_temp.as_claims('{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","client_id":"c1","scope":"api_keys.own"}');
select ok(
  api.revoke_api_key('00000000-0000-4000-8000-0000000008a1'),
  'an OAuth client holding api_keys.own revokes it'
);

select * from finish();
rollback;
