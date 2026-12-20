-- avatar_path names a Storage object: the API roles may not set it to a URL or
-- to a path that leaves its folder, through update_my_profile or a direct
-- update. A reserved username is refused too. …00a1 is a seeded user.
begin;
select plan(6);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}',
  true
);
set local role authenticated;

select lives_ok(
  $$select api.update_my_profile('{"avatar_path":"00000000-0000-4000-8000-0000000000a1/avatar.png"}')$$,
  'a Storage path is accepted'
);
select throws_ok(
  $$select api.update_my_profile('{"avatar_path":"https://tracker.example/p.png"}')$$,
  '22023',
  'avatar_path is a Storage object path, not a URL',
  'a URL is refused'
);
select throws_ok(
  $$update better_supabase.profiles set avatar_path = '//tracker.example/p.png' where id = '00000000-0000-4000-8000-0000000000a1'$$,
  '22023',
  'avatar_path is a Storage object path, not a URL',
  'a protocol-relative URL is refused on a direct update'
);
select throws_ok(
  $$select api.update_my_profile('{"avatar_path":"00000000-0000-4000-8000-0000000000a1/../other/avatar.png"}')$$,
  '22023',
  'avatar_path is a Storage object path, not a URL',
  'a path that climbs out of its folder is refused'
);
select throws_ok(
  $$select api.update_my_profile('{"username":"admin"}')$$,
  '23514',
  null,
  'a reserved username is refused'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select lives_ok(
  $$update better_supabase.profiles set avatar_path = 'https://cdn.example/a.png' where id = '00000000-0000-4000-8000-0000000000a1'$$,
  'the service role may still write any value'
);

select * from finish();
rollback;
