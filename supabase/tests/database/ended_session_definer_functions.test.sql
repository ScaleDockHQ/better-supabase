-- A security definer function skips the restrictive bsb_session_active
-- policies, so the tags, webhooks and invitations functions check the session
-- themselves: an access token whose session was signed out stops working
-- before it expires. Acme (…0001) owner a1 (supabase/seed.sql).
begin;
select plan(8);

insert into auth.sessions (id, user_id, created_at, updated_at, not_after)
values
  ('00000000-0000-4000-8000-0000000007e1', '00000000-0000-4000-8000-0000000000a1', now(), now(), null),
  ('00000000-0000-4000-8000-0000000007e2', '00000000-0000-4000-8000-0000000000a1', now(), now(), null);

-- A live session works as before.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000007e1","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select ok(
  jsonb_typeof(api.list_tags('00000000-0000-4000-8000-000000000001', null)) = 'array',
  'a live session lists tags'
);

-- Sign the other session out, then call with its token.
reset role;
delete from auth.sessions where id = '00000000-0000-4000-8000-0000000007e2';
select set_config('bsb.session_active', '', true);
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","session_id":"00000000-0000-4000-8000-0000000007e2","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select api.list_tags('00000000-0000-4000-8000-000000000001', null)$$,
  '28000',
  'This session has ended',
  'an ended session cannot list tags'
);
select throws_ok(
  $$select api.create_tag('00000000-0000-4000-8000-000000000001', 'customer', 'Ended', null, null)$$,
  '28000',
  'This session has ended',
  'nor create one'
);
select throws_ok(
  $$select api.list_webhook_endpoints('00000000-0000-4000-8000-000000000001')$$,
  '28000',
  'This session has ended',
  'nor list webhook endpoints'
);
select throws_ok(
  $$select api.create_webhook_endpoint('00000000-0000-4000-8000-000000000001', '{"url":"https://example.com/hook","events":["*"]}'::jsonb)$$,
  '28000',
  'This session has ended',
  'nor create a webhook endpoint'
);
select throws_ok(
  $$select api.invite_member('00000000-0000-4000-8000-000000000001', 'ended-session@example.com', 'admin')$$,
  '28000',
  'This session has ended',
  'nor invite a member'
);
select throws_ok(
  $$select api.my_invitations()$$,
  '28000',
  'This session has ended',
  'nor list their invitations'
);

-- The service role has no session and passes.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select ok(
  jsonb_typeof(api.list_tags('00000000-0000-4000-8000-000000000001', null)) = 'array',
  'the service role is not refused'
);

select * from finish();
rollback;
