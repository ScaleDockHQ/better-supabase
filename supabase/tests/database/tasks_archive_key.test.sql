-- The fixture names tasks.manage as the work items' archive key. A table the
-- app owns lets members update rows directly, so this file grants update to
-- authenticated in its own transaction: Ann (…a1, Acme owner) holds
-- tasks.manage, Bob (…a2, Acme member) holds only tasks.write.
begin;
select plan(14);

grant update on better_supabase.work_items to authenticated;
create policy pgtap_work_items_update on better_supabase.work_items
  for update to authenticated using (true) with check (true);

create function public.pgtap_app_archive(item uuid, archived boolean) returns boolean
language sql security definer set search_path = '' as $$
  update better_supabase.work_items set archived_at = case when archived then now() end where id = item returning true
$$;
grant execute on function public.pgtap_app_archive(uuid, boolean) to authenticated;

create function pg_temp.as_user(id text) returns void language sql as $$
  select set_config(
    'request.jwt.claims',
    format('{"sub":"%s","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', id),
    true
  );
$$;

create function pg_temp.archived() returns boolean language sql security definer as $$
  select archived_at is not null from better_supabase.work_items where id = current_setting('test.item')::uuid
$$;

select pg_temp.as_user('00000000-0000-4000-8000-0000000000a1');
set local role authenticated;
select set_config(
  'test.item',
  api.create_work_item('00000000-0000-4000-8000-000000000001', '{"title":"Archive key"}', null) ->> 'id',
  true
);

reset role;
select pg_temp.as_user('00000000-0000-4000-8000-0000000000a2');
set local role authenticated;

select lives_ok(
  format($$update better_supabase.work_items set title = 'Edited' where id = %L$$, current_setting('test.item')),
  'a member without the archive key still updates the item'
);
select throws_ok(
  format($$update better_supabase.work_items set archived_at = now() where id = %L$$, current_setting('test.item')),
  '42501',
  'not allowed to archive or restore work items',
  'a direct update does not archive without the archive key'
);
select ok(
  not api.archive_work_item(current_setting('test.item')::uuid, true),
  'nor does archive_work_item'
);
select ok(
  public.pgtap_app_archive(current_setting('test.item')::uuid, true),
  'the app''s definer function archives for a member without the key'
);
select throws_ok(
  format($$update better_supabase.work_items set archived_at = now() - interval '1 day' where id = %L$$, current_setting('test.item')),
  '42501',
  'not allowed to archive or restore work items',
  'a direct update does not rewrite the archive time without the archive key'
);
select ok(
  public.pgtap_app_archive(current_setting('test.item')::uuid, false),
  'and restores it'
);
select ok(not pg_temp.archived(), 'so the item is live again');

reset role;
select pg_temp.as_user('00000000-0000-4000-8000-0000000000a1');
set local role authenticated;

select lives_ok(
  format($$update better_supabase.work_items set archived_at = now() where id = %L$$, current_setting('test.item')),
  'the archive key archives by a direct update'
);
select ok(pg_temp.archived(), 'and the item is archived');

reset role;
select pg_temp.as_user('00000000-0000-4000-8000-0000000000a2');
set local role authenticated;

select throws_ok(
  format($$update better_supabase.work_items set archived_at = null where id = %L$$, current_setting('test.item')),
  '42501',
  'not allowed to archive or restore work items',
  'a direct update does not restore without the archive key'
);

reset role;
select pg_temp.as_user('00000000-0000-4000-8000-0000000000a1');
set local role authenticated;

select lives_ok(
  format($$update better_supabase.work_items set archived_at = null where id = %L$$, current_setting('test.item')),
  'the archive key restores by a direct update'
);
select ok(not pg_temp.archived(), 'and the item is live again');

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select lives_ok(
  format($$update better_supabase.work_items set archived_at = now() where id = %L$$, current_setting('test.item')),
  'the service role archives by a direct update'
);
select lives_ok(
  format($$update better_supabase.work_items set archived_at = null where id = %L$$, current_setting('test.item')),
  'and restores'
);

select * from finish();
rollback;
