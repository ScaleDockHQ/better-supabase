begin;
select plan(5);

insert into better_supabase.permissions (key)
values ('data_lifecycle.export')
on conflict do nothing;
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id from better_supabase.roles r, better_supabase.permissions p
where r.key = 'member' and p.key = 'data_lifecycle.export'
on conflict do nothing;

insert into better_supabase.companies (id, tenant_id, name, lifecycle, created_by) values
  ('00000000-0000-4000-8000-00000000cf11', '00000000-0000-4000-8000-000000000001', 'Export Co', 'customer', '00000000-0000-4000-8000-0000000000a1');
insert into better_supabase.conversations (id, tenant_id, kind, access, title, created_by) values
  ('00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-000000000001', 'channel', 'members', 'private', '00000000-0000-4000-8000-0000000000a2'),
  ('00000000-0000-4000-8000-00000000cf02', '00000000-0000-4000-8000-000000000001', 'channel', 'tenant', 'open', '00000000-0000-4000-8000-0000000000a1');
insert into better_supabase.conversation_members (conversation_id, tenant_id, user_id, role) values
  ('00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a2', 'owner');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.request_subject_export('conversation', '00000000-0000-4000-8000-00000000cf01')$$,
  '42501',
  'You may not export this record',
  'the export permission does not export a private conversation the caller is not in'
);
select lives_ok(
  $$select better_supabase.request_subject_export('conversation', '00000000-0000-4000-8000-00000000cf02')$$,
  'a conversation open to the organization still exports'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select lives_ok(
  $$select better_supabase.request_subject_export('conversation', '00000000-0000-4000-8000-00000000cf01')$$,
  'a member of the private conversation exports it'
);

reset role;
delete from better_supabase.role_permissions rp
using better_supabase.roles r, better_supabase.permissions p
where rp.role_id = r.id and rp.permission_id = p.id
  and r.key = 'member' and p.key = 'contacts.read';
set local role authenticated;

select throws_ok(
  $$select better_supabase.request_subject_export('company', '00000000-0000-4000-8000-00000000cf11')$$,
  '42501',
  'You may not export this record',
  'the export permission does not export a record the caller cannot read'
);

reset role;
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id from better_supabase.roles r, better_supabase.permissions p
where r.key = 'member' and p.key = 'contacts.read'
on conflict do nothing;
set local role authenticated;

select lives_ok(
  $$select better_supabase.request_subject_export('company', '00000000-0000-4000-8000-00000000cf11')$$,
  'with the read permission it does'
);

select * from finish();
rollback;
