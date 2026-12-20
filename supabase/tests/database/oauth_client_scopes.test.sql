-- An OAuth client uses only the scopes blocks.permissions.clients lists for it
-- (apps/examples/nextjs/better-supabase.config.ts): fixture-partner may use
-- members.read, so organization.read in its scope claim grants nothing. A
-- client the map doesn't name keeps every scope here, because the fixture maps
-- no scopes, and a token without a client_id is not filtered.
begin;
select plan(5);

select ok(better_supabase.client_may_use('fixture-partner', 'members.read'), 'the partner may use members.read');
select ok(not better_supabase.client_may_use('fixture-partner', 'organization.read'), 'but not organization.read');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","client_id":"fixture-partner","scope":"members.read organization.read"}',
  true
);
set local role authenticated;

select ok(better_supabase.cap_allows('members.read'), 'the partner token reaches members.read');
select ok(not better_supabase.cap_allows('organization.read'), 'a scope its client may not use reaches nothing');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","client_id":"another-client","scope":"organization.read"}',
  true
);
select ok(better_supabase.cap_allows('organization.read'), 'an unnamed client keeps its scopes when the app maps none');

select * from finish();
rollback;
