begin;
select plan(3);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.id', (better_supabase.create_quote(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Evidence", "currency": "EUR"}',
  '[{"description": "Install", "unitAmount": "12100"}]'
) ->> 'id'), true);
select better_supabase.send_quote(current_setting('test.id')::uuid);

select throws_ok(
  format($$select better_supabase.decide_quote(%L::uuid, 'accepted', null, 'Ann', null, null, '{"title": "Changed"}'::jsonb)$$, current_setting('test.id')),
  '22023',
  'fields takes only the columns blocks.quotes.options.decisionFields lists',
  'a field outside decisionFields is refused'
);
select is(
  (select status::text from better_supabase.quotes where id = current_setting('test.id')::uuid),
  'sent',
  'the refused answer leaves the quote open'
);
select is(
  better_supabase.decide_quote(current_setting('test.id')::uuid, 'accepted', null, 'Ann', null, null, '{}'::jsonb) ->> 'status',
  'accepted',
  'empty fields decide as before'
);

select * from finish();
rollback;
