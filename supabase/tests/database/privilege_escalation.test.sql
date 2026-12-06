-- Privilege escalation: every way a member, an admin or a token might widen
-- its own access is refused. Acme (…0001): owner …00a1 and member …00a2, made
-- an admin below, plus …00a9, a member added here. Globex (…0002): owner
-- …00a3, and …00a1 as a member (supabase/seed.sql).
begin;
select plan(22);

insert into auth.users (instance_id, id, aud, role, email, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('00000000-0000-0000-0000-000000000000', '00000000-0000-4000-8000-0000000000a9', 'authenticated', 'authenticated', 'nine@acme.test', now(), '{}', '{}', now(), now());
insert into public.memberships (organization_id, user_id, role)
select '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a9', r.id
from better_supabase.roles r where r.key = 'member' and r.scope = 'tenant';

-- Acme member …00a9: no write path reaches the role tables.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a9","role":"authenticated","email":"nine@acme.test","aal":"aal1"}',
  true
);
set local role authenticated;

select throws_ok(
  $$insert into public.memberships (organization_id, user_id, role) select '00000000-0000-4000-8000-000000000002', auth.uid(), r.id from better_supabase.roles r where r.key = 'owner'$$,
  '42501',
  null,
  'a member cannot add themselves to another organization by writing a row'
);
select throws_ok(
  $$update public.memberships set role = role where user_id = auth.uid()$$,
  '42501',
  null,
  'a member cannot change their own membership row'
);
select throws_ok(
  $$insert into better_supabase.role_permissions (role_id, permission_id) select r.id, p.id from better_supabase.roles r, better_supabase.permissions p where r.key = 'member' and p.key = 'members.update_role'$$,
  '42501',
  null,
  'a member cannot grant their role a key by writing the catalog'
);
select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a9', 'owner')$$,
  '42501',
  'Not allowed to change roles',
  'a member cannot promote themselves'
);
select throws_ok(
  $$select better_supabase.set_permission_override('00000000-0000-4000-8000-000000000001', 'member', 'members.update_role', true)$$,
  '42501',
  'Not allowed to change role permissions',
  'a member cannot give their role a key'
);

-- A permission claim the member forged into their token grants nothing: the
-- checks read the memberships, not the token.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a9","role":"authenticated","aal":"aal1","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"},"permissions":{"00000000-0000-4000-8000-000000000001":["members.update_role"],"00000000-0000-4000-8000-000000000002":["members.update_role"]}}',
  true
);
select is(
  (select count(*)::int from better_supabase.tenant_ids_with('members.update_role')),
  0,
  'a forged permission claim adds no tenant'
);
select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3', 'member')$$,
  '42501',
  'Not allowed to change roles',
  'a forged tenant claim does not reach an organization the user is not in'
);

-- Acme admin …00a2.
reset role;
update public.memberships set role = (select id from better_supabase.roles where key = 'admin' and scope = 'tenant')
where organization_id = '00000000-0000-4000-8000-000000000001' and user_id = '00000000-0000-4000-8000-0000000000a2';
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","email":"member@acme.test","aal":"aal1"}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a9', 'owner')$$,
  '42501',
  'That role is above your own',
  'an admin cannot make another member an owner'
);
select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'member')$$,
  '42501',
  'That role is above your own',
  'an admin cannot demote the owner'
);
select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'owner')$$,
  '42501',
  'You cannot change your own role',
  'an admin cannot change their own role'
);
select throws_ok(
  $$select better_supabase.invite_member('00000000-0000-4000-8000-000000000001', 'boss@acme.test', 'owner')$$,
  '42501',
  'That role is above your own',
  'an admin cannot invite an owner'
);
select throws_ok(
  $$select better_supabase.transfer_ownership('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2')$$,
  '42501',
  null,
  'an admin cannot take ownership'
);
select throws_ok(
  $$select better_supabase.set_permission_override('00000000-0000-4000-8000-000000000001', 'owner', 'members.read', false)$$,
  '42501',
  'That role is above your own',
  'an admin cannot change the owner role'
);
select throws_ok(
  $$select better_supabase.set_permission_override('00000000-0000-4000-8000-000000000001', 'member', 'flags.manage', true)$$,
  '42501',
  'You can only change keys you hold',
  'an admin cannot hand out a key they do not hold'
);
select throws_ok(
  $$select better_supabase.create_api_key('esc', '0123456789abcdef', repeat('a', 64), '00000000-0000-4000-8000-000000000001', false, array['organization.delete'])$$,
  '42501',
  'Only a signed-in user may use this permission, so an API key cannot carry it',
  'an API key cannot carry an interactive-only key'
);
select is(
  (select count(*)::int from better_supabase.tenant_ids_with('members.update_role')),
  1,
  'the admin holds members.update_role in Acme only'
);

-- A token from an API key with members.read and api_keys.own only.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","aal":"aal1","api_key":{"id":"00000000-0000-4000-8000-0000000000b1","name":"ci","scopes":["members.read","api_keys.own"],"organization_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select is(
  (select count(*)::int from better_supabase.tenant_ids_with('members.update_role')),
  0,
  'a key scoped to members.read does not carry its owner''s other keys'
);
select throws_ok(
  $$select better_supabase.create_api_key('wider', '0123456789abcdee', repeat('b', 64), '00000000-0000-4000-8000-000000000001', true, array['members.update_role'])$$,
  '42501',
  'A token may only give a key the scopes it holds itself',
  'a key cannot mint a key with more scopes'
);
select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a9', 'admin')$$,
  '42501',
  'Not allowed to change roles',
  'a key scoped to members.read cannot change roles'
);
select throws_ok(
  $$select better_supabase.invite_member('00000000-0000-4000-8000-000000000001', 'someone@acme.test', 'owner')$$,
  '42501',
  null,
  'a key cannot invite an owner'
);

-- Globex member …00a1, the owner of Acme: Acme's authority stops at Acme.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","email":"admin@acme.test","aal":"aal1"}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.update_member_role('00000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3', 'member')$$,
  '42501',
  'Not allowed to change roles',
  'an owner of one organization has no role rights in another'
);
select throws_ok(
  $$select better_supabase.invite_member('00000000-0000-4000-8000-000000000002', 'friend@acme.test', 'admin')$$,
  '42501',
  'Not allowed to invite members',
  'an owner of one organization cannot invite into another'
);

select * from finish();
rollback;
