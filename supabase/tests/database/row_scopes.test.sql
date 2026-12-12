-- Row scopes: who sees and changes the assignments, and that a scoped member
-- gets only their own scope values, which the restrictive policies on scoped
-- record types read. Acme (…0001) has the owner …a1 and the member …a2;
-- Globex (…0002) has the owner …a3 (supabase/seed.sql). The fixture declares
-- no scope kind, so the assignments are inserted directly and assigning one
-- through the function stops at ROW_SCOPE_KIND_UNKNOWN.
begin;
select plan(15);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

insert into better_supabase.row_scopes (tenant_id, user_id, kind, value_id)
values
  ('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'branch', '00000000-0000-4000-8000-00000000b001'),
  ('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'branch', '00000000-0000-4000-8000-00000000b002'),
  ('00000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3', 'branch', '00000000-0000-4000-8000-00000000b003');
insert into ids
select case user_id
    when '00000000-0000-4000-8000-0000000000a2' then 'member'
    when '00000000-0000-4000-8000-0000000000a1' then 'owner'
    else 'globex'
  end, id
from better_supabase.row_scopes where kind = 'branch';

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  (select count(*)::int from better_supabase.row_scopes),
  1,
  'a member reads only their own assignment'
);
select results_eq(
  $$select better_supabase.row_scope_values('branch', null)$$,
  $$values ('00000000-0000-4000-8000-00000000b001'::uuid)$$,
  'a scoped member gets only the value they are assigned'
);
select results_eq(
  $$select better_supabase.row_scope_tenants('branch', null)$$,
  $$values ('00000000-0000-4000-8000-000000000001'::uuid)$$,
  'a scoped member is restricted only in their own organization'
);
select is(
  jsonb_array_length(api.list_row_scopes('00000000-0000-4000-8000-000000000001')),
  1,
  'a member lists their own row scopes'
);
select throws_ok(
  $$select api.list_row_scopes('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1')$$,
  '42501',
  null,
  'a member without row_scopes.manage cannot read another user''s row scopes'
);
select throws_ok(
  $$select api.assign_row_scope('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'branch', '00000000-0000-4000-8000-00000000b002')$$,
  '42501',
  'You need row_scopes.manage to assign a row scope',
  'a member without row_scopes.manage cannot assign a row scope'
);
select is(
  api.revoke_row_scope((select id from ids where name = 'owner')),
  false,
  'another user''s assignment answers as a missing one to a member'
);
select throws_ok(
  $$select api.revoke_row_scope((select id from ids where name = 'member'))$$,
  '42501',
  null,
  'a member cannot revoke their own assignment without row_scopes.manage'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;

select is(
  (select count(*)::int from better_supabase.row_scopes),
  2,
  'the owner reads every assignment in Acme and none in Globex'
);
select is(
  jsonb_array_length(api.list_row_scopes('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2')),
  1,
  'the owner lists the member''s row scopes'
);
select throws_ok(
  $$select api.assign_row_scope('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'branch', '00000000-0000-4000-8000-00000000b002')$$,
  '22023',
  'kind must be a scope kind declared in blocks.row-scopes.on',
  'assigning a kind the config does not declare is refused'
);
select throws_ok(
  $$select api.list_row_scopes('00000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3')$$,
  '42501',
  null,
  'the Acme owner, a plain member of Globex, cannot read Globex row scopes'
);
select is(
  api.revoke_row_scope((select id from ids where name = 'globex')),
  false,
  'another organization''s assignment answers as a missing one'
);
select is(
  api.revoke_row_scope((select id from ids where name = 'member')),
  true,
  'the owner revokes the member''s assignment'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
set local role authenticated;

select throws_ok(
  $$select api.list_row_scopes('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1')$$,
  '42501',
  null,
  'another organization cannot read Acme''s row scopes'
);
reset role;

select * from finish();
rollback;
