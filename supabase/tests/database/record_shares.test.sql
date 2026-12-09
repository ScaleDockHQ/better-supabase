-- Internal record shares on work items. Ann (…a1) owns Acme (…0001) and is a
-- member of Globex (…0002), Mia (…a2) is an Acme member, Carl (…a3) owns
-- Globex (supabase/seed.sql). An override takes tasks.read, tasks.write and
-- tasks.share from Acme's member role, so Mia reaches a work item only
-- through a share.
begin;
select plan(21);

insert into better_supabase.permission_overrides (tenant_id, role_id, permission_id, granted)
select '00000000-0000-4000-8000-000000000001', r.id, p.id, false
from better_supabase.roles r, better_supabase.permissions p
where r.key = 'member' and p.key in ('tasks.read', 'tasks.write', 'tasks.share');

-- Ann creates a work item in Acme.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config(
  'test.item',
  api.create_work_item('00000000-0000-4000-8000-000000000001', '{"title":"Shared plan"}', null) ->> 'id',
  true
);

-- Mia, without the role, sees nothing.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (select count(*)::int from better_supabase.work_items where id = current_setting('test.item')::uuid),
  0,
  'a member without the role does not see the work item'
);
select throws_ok(
  format($$select better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'work_item', '%s', '00000000-0000-4000-8000-0000000000a2')$$, current_setting('test.item')),
  '42501',
  'not allowed to share this record',
  'sharing needs the share permission'
);

-- Ann shares it with Mia for reading.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config(
  'test.share',
  better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'work_item', current_setting('test.item'), '00000000-0000-4000-8000-0000000000a2') ->> 'id',
  true
);
select is(
  (select jsonb_array_length(better_supabase.list_record_shares('work_item', current_setting('test.item')))),
  1,
  'the sharer lists the share on the record'
);
select throws_ok(
  format($$select better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'work_item', '%s', '00000000-0000-4000-8000-0000000000a3')$$, current_setting('test.item')),
  '22023',
  'only a member of the organization can be given a share',
  'a user outside the organization cannot be given a share'
);
select throws_ok(
  $$select better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'customer', '00000000-0000-4000-8000-00000000a001', '00000000-0000-4000-8000-0000000000a2')$$,
  '22023',
  'this record type does not take shares',
  'a type that did not opt in takes no share'
);

-- Mia reads it now, but can't change it.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (select count(*)::int from better_supabase.work_items where id = current_setting('test.item')::uuid),
  1,
  'a read share grants read on that one work item'
);
select is(
  (select count(*)::int from better_supabase.work_items),
  1,
  'and only that one'
);
select is(
  jsonb_array_length(better_supabase.update_work_items(format('[{"workItemId":"%s","field":"title","value":"Renamed"}]', current_setting('test.item'))::jsonb) -> 'accepted'),
  0,
  'a read share does not allow an update'
);
select is(
  jsonb_array_length(better_supabase.list_shared_with_me('work_item')),
  1,
  'shared with me lists the share'
);

-- A write share allows the update, never the delete.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'work_item', current_setting('test.item'), '00000000-0000-4000-8000-0000000000a2', 'write') ->> 'level',
  'write',
  'sharing again replaces the level'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  jsonb_array_length(better_supabase.update_work_items(format('[{"workItemId":"%s","field":"title","value":"Renamed"}]', current_setting('test.item'))::jsonb) -> 'accepted'),
  1,
  'a write share allows an update'
);
select is(
  better_supabase.delete_work_item(current_setting('test.item')::uuid),
  false,
  'a write share does not allow a delete'
);
select is(
  (select title from better_supabase.work_items where id = current_setting('test.item')::uuid),
  'Renamed',
  'the update held and the item is still there'
);
select throws_ok(
  format($$select better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'work_item', '%s', '00000000-0000-4000-8000-0000000000a1')$$, current_setting('test.item')),
  '42501',
  'not allowed to share this record',
  'a grantee without the share permission cannot share it on'
);

-- An expired share grants nothing.
reset role;
update better_supabase.record_shares set expires_at = now() - interval '1 minute';
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  (select count(*)::int from better_supabase.work_items where id = current_setting('test.item')::uuid),
  0,
  'an expired share grants no read'
);
select is(
  jsonb_array_length(better_supabase.update_work_items(format('[{"workItemId":"%s","field":"title","value":"Again"}]', current_setting('test.item'))::jsonb) -> 'accepted'),
  0,
  'an expired share grants no write'
);

-- A share never crosses organizations.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
set local role authenticated;
select set_config(
  'test.globex',
  api.create_work_item('00000000-0000-4000-8000-000000000002', '{"title":"Globex plan"}', null) ->> 'id',
  true
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  format($$select better_supabase.share_record('00000000-0000-4000-8000-000000000001', 'work_item', '%s', '00000000-0000-4000-8000-0000000000a2')$$, current_setting('test.globex')),
  'P0002',
  'the record does not exist in this organization',
  'a record of another organization cannot be shared as one of this organization'
);
select throws_ok(
  format($$select better_supabase.share_record('00000000-0000-4000-8000-000000000002', 'work_item', '%s', '00000000-0000-4000-8000-0000000000a2')$$, current_setting('test.globex')),
  '22023',
  'only a member of the organization can be given a share',
  'a member of this organization cannot be given a share in another'
);

reset role;
select throws_ok(
  format($$insert into better_supabase.record_shares (tenant_id, subject_type, subject_id, user_id) values ('00000000-0000-4000-8000-000000000001', 'work_item', '%s', '00000000-0000-4000-8000-0000000000a2')$$, current_setting('test.globex')),
  'P0002',
  'the record does not exist in this organization',
  'a row written directly is held to the same tenant check'
);

-- Revoking takes the share back, and an event is recorded.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;
select is(
  better_supabase.revoke_record_share(current_setting('test.share')::uuid),
  true,
  'the sharer takes the share back'
);
reset role;
select is(
  (select count(*)::int from better_supabase.outbox_events where type in ('record_share.created', 'record_share.revoked')),
  3,
  'grants and the revoke are recorded as events'
);

select * from finish();
rollback;
