-- The marker of generated text on content entries and posts, and the receipts
-- of the AI notice in a chat. The Acme owner (…a1) publishes, the Acme member
-- (…a2) writes, and Globex (…a3) sees nothing of it.
begin;
select plan(29);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant all on ids to authenticated, anon, service_role;

select is(
  (select rowsecurity from pg_catalog.pg_tables
   where schemaname = 'better_supabase' and tablename = 'ai_notice_receipts'),
  true,
  'ai_notice_receipts has RLS enabled'
);
select table_privs_are('better_supabase', 'ai_notice_receipts', 'anon', '{}'::text[],
  'anon has no privileges on the receipts');

-- Acme owner.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids
select 'entry', (better_supabase.create_content_entry('00000000-0000-4000-8000-000000000001',
  '{"type":"post","slug":"generated","title":"Generated","aiOrigin":{"model":"acme/writer-1","generatedAt":"2026-12-01T09:00:00Z"}}') ->> 'id')::uuid;

select is(
  better_supabase.get_content_entry((select id from ids where name = 'entry')) -> 'aiOrigin' ->> 'model',
  'acme/writer-1',
  'an entry keeps the model that wrote it'
);
select is(
  better_supabase.get_content_entry((select id from ids where name = 'entry')) -> 'aiOrigin' -> 'reviewedBy',
  null,
  'nobody reviewed it yet'
);
select is(
  better_supabase.update_content_entry((select id from ids where name = 'entry'), '{"aiOrigin":{"reviewed":true}}') -> 'aiOrigin' ->> 'reviewedBy',
  '00000000-0000-4000-8000-0000000000a1',
  'a review names the signed-in user'
);
select is(
  better_supabase.update_content_entry((select id from ids where name = 'entry'), '{"slug":"generated-2"}') -> 'aiOrigin' ->> 'reviewedBy',
  '00000000-0000-4000-8000-0000000000a1',
  'a change that leaves the text alone keeps the review'
);
select is(
  better_supabase.update_content_entry((select id from ids where name = 'entry'), '{"title":"Changed"}') -> 'aiOrigin' -> 'reviewedAt',
  null,
  'new text drops the review'
);
select is(
  better_supabase.update_content_entry((select id from ids where name = 'entry'), '{"title":"Checked","aiOrigin":{"reviewed":true}}') -> 'aiOrigin' ->> 'reviewedBy',
  '00000000-0000-4000-8000-0000000000a1',
  'new text and its review go in one call'
);
select throws_ok(
  $$select better_supabase.create_content_entry('00000000-0000-4000-8000-000000000001',
    '{"type":"post","slug":"half","title":"Half","aiOrigin":{"model":"acme/writer-1"}}')$$,
  '22023',
  null,
  'a marker needs the time as well as the model'
);
select lives_ok(
  format($$select better_supabase.publish_content_entry(%L)$$, (select id from ids where name = 'entry')),
  'the owner publishes it'
);

insert into ids
select 'board', (better_supabase.upsert_post_board('00000000-0000-4000-8000-000000000001',
  '{"key":"ai-posts","name":"AI posts"}') ->> 'id')::uuid;
insert into ids
select 'post', (better_supabase.create_post((select id from ids where name = 'board'),
  '{"title":"Generated","body":"Text","aiOrigin":{"model":"acme/writer-1","generatedAt":"2026-12-01T09:00:00Z","reviewed":true}}') ->> 'id')::uuid;

select is(
  better_supabase.get_post((select id from ids where name = 'post')) -> 'aiOrigin' ->> 'reviewedBy',
  '00000000-0000-4000-8000-0000000000a1',
  'a post is marked and reviewed as it is written'
);
select is(
  better_supabase.update_post((select id from ids where name = 'post'), '{"aiOrigin":null}') -> 'aiOrigin',
  'null'::jsonb,
  'null takes the marker away'
);

insert into ids
select 'chat', (better_supabase.create_ai_chat('00000000-0000-4000-8000-000000000001',
  '{"title":"Help","visibility":"organization"}') ->> 'id')::uuid;

select is(
  better_supabase.record_ai_notice((select id from ids where name = 'chat'), '2026-12', 'nl') ->> 'locale',
  'nl',
  'a notice leaves a receipt'
);
select is(
  better_supabase.record_ai_notice((select id from ids where name = 'chat'), '2026-12', 'en') ->> 'locale',
  'nl',
  'the first receipt stands'
);
select throws_ok(
  format($$select better_supabase.record_ai_notice(%L, '  ')$$, (select id from ids where name = 'chat')),
  '22023',
  null,
  'a receipt names the version of the notice'
);

-- Acme member: reads the chat, and sees their own receipts only.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select lives_ok(
  format($$select better_supabase.record_ai_notice(%L, '2026-12')$$, (select id from ids where name = 'chat')),
  'another reader of the chat leaves their own receipt'
);
select is(
  (select jsonb_path_query_array(better_supabase.list_ai_notices((select id from ids where name = 'chat')), '$[*].user_id')),
  '["00000000-0000-4000-8000-0000000000a2"]'::jsonb,
  'a person lists their own receipts'
);

-- Globex.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select throws_ok(
  format($$select better_supabase.record_ai_notice(%L, '2026-12')$$, (select id from ids where name = 'chat')),
  'P0002',
  null,
  'another organization leaves no receipt'
);

-- An agent acting for the owner holds the owner's permission, not their eyes.
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.update_content_entry(%L, '{"aiOrigin":{"reviewed":true}}')$$, (select id from ids where name = 'entry')),
  '42501',
  'Only the user may do this, not an agent or client acting for them',
  'an agent acting for a user records no review'
);
select throws_ok(
  $$select better_supabase.create_content_entry('00000000-0000-4000-8000-000000000001',
    '{"type":"post","slug":"agent","title":"Agent","aiOrigin":{"model":"acme/writer-1","generatedAt":"2026-12-01T09:00:00Z","reviewed":true}}')$$,
  '42501', 'Only the user may do this, not an agent or client acting for them', 'nor on an entry it writes'
);
select throws_ok(
  format($$select better_supabase.create_post(%L, '{"title":"Agent","body":"Text","aiOrigin":{"model":"acme/writer-1","generatedAt":"2026-12-01T09:00:00Z","reviewed":true}}')$$, (select id from ids where name = 'board')),
  '42501', 'Only the user may do this, not an agent or client acting for them', 'nor on a post it writes'
);
select throws_ok(
  format($$select better_supabase.update_post(%L, '{"aiOrigin":{"model":"acme/writer-1","generatedAt":"2026-12-01T09:00:00Z","reviewed":true}}')$$, (select id from ids where name = 'post')),
  '42501', 'Only the user may do this, not an agent or client acting for them', 'nor on a post it changes'
);
select is(
  better_supabase.create_content_entry('00000000-0000-4000-8000-000000000001',
    '{"type":"post","slug":"agent","title":"Agent","aiOrigin":{"model":"acme/writer-1","generatedAt":"2026-12-01T09:00:00Z"}}') -> 'aiOrigin' ->> 'model',
  'acme/writer-1',
  'an agent marks what it wrote'
);

-- Nobody who acts for the owner saw the notice.
reset role;
insert into better_supabase.support_sessions (
  id, admin_id, target_id, reason, read_only, expires_at
) values (
  '00000000-0000-4000-8000-0000000005e2',
  '00000000-0000-4000-8000-0000000000a2',
  '00000000-0000-4000-8000-0000000000a1',
  'ticket',
  false,
  now() + interval '1 hour'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.record_ai_notice(%L, '2027-01')$$, (select id from ids where name = 'chat')),
  '42501', 'Only the user may decide this, not an agent or client acting for them',
  'an agent leaves no receipt, because nobody saw the notice'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","client_id":"oauth-client","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.record_ai_notice(%L, '2027-01')$$, (select id from ids where name = 'chat')),
  '42501', 'Only the user may decide this, not an agent or client acting for them',
  'an OAuth client leaves no receipt, because nobody saw the notice'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"support","sub":"00000000-0000-4000-8000-0000000000a2","session_id":"00000000-0000-4000-8000-0000000005e2","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select throws_ok(
  format($$select better_supabase.record_ai_notice(%L, '2027-01')$$, (select id from ids where name = 'chat')),
  '42501', 'Only the user may decide this, not an agent or client acting for them',
  'a support session leaves no receipt, because nobody saw the notice'
);

-- The service role.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(
  jsonb_array_length(better_supabase.list_ai_notices((select id from ids where name = 'chat'))),
  2,
  'the service role lists every receipt'
);
select throws_ok(
  format($$select better_supabase.update_content_entry(%L, '{"aiOrigin":{"reviewed":true}}')$$, (select id from ids where name = 'entry')),
  '22023',
  null,
  'the service role records no review'
);

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select is(
  (select array_agg(k order by k) from jsonb_object_keys(
    better_supabase.public_content_entry('00000000-0000-4000-8000-000000000001', 'post', 'generated-2') -> 'aiOrigin') k),
  array['generatedAt', 'reviewedAt'],
  'anon sees the marker without the model or the reviewer'
);

select * from finish();
rollback;
