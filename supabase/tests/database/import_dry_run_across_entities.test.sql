-- A dry run across entities (ADR 1294), the client hash and the pull state of
-- the imports block, driven through the fixture targets `customer` and
-- `customer_note` (a note with a foreign key to a customer of the same run).
begin;
select plan(32);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

-- Per batch, a dry run rolls each batch back: the note's customer is gone by
-- the time the note batch runs, so its required foreign key fails.
select set_config(
  'bsb.batched',
  (better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'dry-batched', '{"dryRun":true}'::jsonb) ->> 'id'),
  true
);
select better_supabase.mark_import_running(current_setting('bsb.batched')::uuid);
select better_supabase.import_upsert_batch(
  current_setting('bsb.batched')::uuid, 'customer', '[{"key":"c1","data":{"name":"Dry batched","kvk":"1"}}]'::jsonb
);
select is(
  jsonb_array_length(better_supabase.import_upsert_batch(
    current_setting('bsb.batched')::uuid, 'customer_note', '[{"key":"n1","data":{"body":"hello"},"refs":{"customer":"c1"}}]'::jsonb
  ) -> 'errors'),
  1,
  'per batch, a dry-run note cannot reach the customer an earlier batch rolled back'
);
select better_supabase.cancel_import_run(current_setting('bsb.batched')::uuid);

-- process_import_dry_run writes every stored chunk in one transaction and rolls
-- it back at the end, so the note resolves its customer.
select set_config(
  'bsb.held',
  (better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'dry-held',
    '{"dryRun":true,"plan":{"waves":[["customer"],["customer_note"]]}}'::jsonb) ->> 'id'),
  true
);
select better_supabase.mark_import_running(current_setting('bsb.held')::uuid);
select better_supabase.store_import_chunk(current_setting('bsb.held')::uuid, 'customer_note', 0,
  '[{"key":"n1","data":{"body":"hello"},"refs":{"customer":"c1"}}]'::jsonb);
select better_supabase.store_import_chunk(current_setting('bsb.held')::uuid, 'customer', 0,
  '[{"key":"c1","data":{"name":"Dry held","kvk":"2"}}]'::jsonb);
select throws_ok(
  $$select better_supabase.process_import_dry_run((better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'real', '{}'::jsonb) ->> 'id')::uuid)$$,
  '22023',
  null,
  'a real run is refused'
);
select is(
  better_supabase.process_import_dry_run(current_setting('bsb.held')::uuid) - 'counts',
  '{"processed":2,"failed":0}'::jsonb,
  'both chunks are written in the plan''s wave order, whatever order they were stored in'
);
select is(
  (select counts from better_supabase.import_runs where id = current_setting('bsb.held')::uuid),
  '{"customer":{"inserted":1,"updated":0,"unchanged":0,"conflicted":0,"missing":0},"customer_note":{"inserted":1,"updated":0,"unchanged":0,"conflicted":0,"missing":0}}'::jsonb,
  'the note counts as inserted: its foreign key resolved'
);
select is(
  (select count(*)::int from better_supabase.import_run_issues where run_id = current_setting('bsb.held')::uuid and kind = 'error'),
  0,
  'the dry run reports no error'
);
select is(
  (select count(*)::int from better_supabase.import_dry_run_keys
    where run_id = current_setting('bsb.held')::uuid and action = 'create'),
  2,
  'the key map keeps both keys it would create'
);
select is(
  (select count(*)::int from public.customers where name = 'Dry held')
    + (select count(*)::int from public.notes where body = 'hello')
    + (select count(*)::int from better_supabase.import_records where source = 'dry-held'),
  0,
  'nothing the dry run wrote is kept'
);
select is(
  (select count(*)::int from better_supabase.import_chunks
    where run_id = current_setting('bsb.held')::uuid and status = 'done' and items is null),
  2,
  'the chunks are done and drop their items'
);
select ok(
  (better_supabase.finish_import_run(current_setting('bsb.held')::uuid)) is not null,
  'the dry run finishes'
);

-- clientHash: an item's own hash is its content hash.
select set_config(
  'bsb.hashed',
  (better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'hashed', '{}'::jsonb) ->> 'id'),
  true
);
select better_supabase.mark_import_running(current_setting('bsb.hashed')::uuid);
select better_supabase.import_upsert_batch(current_setting('bsb.hashed')::uuid, 'customer',
  '[{"key":"h1","hash":"v1","data":{"name":"Hashed","kvk":"3"}},{"key":"h2","data":{"name":"Unhashed","kvk":"4"}}]'::jsonb);
select is(
  (select content_hash from better_supabase.import_records where source = 'hashed' and external_key = 'h1'),
  'v1',
  'an item with hash stores it'
);
select is(
  length((select content_hash from better_supabase.import_records where source = 'hashed' and external_key = 'h2')),
  64,
  'an item without hash is hashed as before'
);
select is(
  better_supabase.import_upsert_batch(current_setting('bsb.hashed')::uuid, 'customer',
    '[{"key":"h1","hash":"v1","data":{"name":"Changed but same hash","kvk":"3"}}]'::jsonb) ->> 'unchanged',
  '1',
  'the same client hash is unchanged, whatever the data'
);
select is(
  better_supabase.import_hashes('00000000-0000-4000-8000-000000000001', 'hashed', 'customer', '["h1","missing"]'::jsonb),
  '{"h1":"v1"}'::jsonb,
  'import_hashes answers the stored hash of the keys it knows'
);

-- Pull state per tenant and source.
select set_config(
  'bsb.claim',
  (better_supabase.claim_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', 60) ->> 'claim'),
  true
);
select ok(current_setting('bsb.claim') <> '', 'the first claim creates the pull');
select is(
  better_supabase.claim_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', 60),
  null,
  'a live claim is not handed out twice'
);
select ok(
  better_supabase.advance_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', current_setting('bsb.claim')::uuid,
    '"page-2"'::jsonb,
    jsonb_build_object('run', current_setting('bsb.hashed'), 'entity', 'customer', 'chunk', 0, 'items', '[{"key":"p1","data":{"name":"Pulled","kvk":"5"}}]'::jsonb)),
  'advancing stores the chunk'
);
select is(
  (select cursor from better_supabase.import_pulls where source = 'hashed'),
  '"page-2"'::jsonb,
  'and moves the cursor in the same transaction'
);
select is(
  (select count(*)::int from better_supabase.import_chunks where run_id = current_setting('bsb.hashed')::uuid and status = 'pending'),
  1,
  'the staged chunk is pending'
);
select throws_ok(
  $$select better_supabase.advance_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', gen_random_uuid(), '"x"'::jsonb)$$,
  'PT409',
  null,
  'another claim cannot advance the pull'
);
select ok(
  better_supabase.fail_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', current_setting('bsb.claim')::uuid, 'timeout', now() - interval '1 minute'),
  'a held pull fails'
);
select is(
  (select jsonb_build_object('status', status, 'cursor', cursor, 'failures', failures, 'error', last_error)
    from better_supabase.import_pulls where source = 'hashed'),
  '{"status":"failed","cursor":"page-2","failures":1,"error":"timeout"}'::jsonb,
  'a failure keeps the cursor and records the error'
);
select is(
  better_supabase.due_import_pulls() -> 0 ->> 'source',
  'hashed',
  'the failed pull is due again'
);
select set_config(
  'bsb.claim',
  (better_supabase.claim_import_pull('00000000-0000-4000-8000-000000000001', 'hashed') ->> 'claim'),
  true
);
select ok(
  better_supabase.complete_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', current_setting('bsb.claim')::uuid, '"page-3"'::jsonb, now() + interval '1 hour'),
  'the next claim completes'
);

-- A member with the manage permission reads the pull; another tenant's does not.
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
set local role authenticated;
select is(
  (select jsonb_build_object('status', status, 'cursor', cursor, 'failures', failures) from better_supabase.import_pulls where source = 'hashed'),
  '{"status":"idle","cursor":"page-3","failures":0}'::jsonb,
  'the admin reads the completed pull'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);
select is(
  (select count(*)::int from better_supabase.import_pulls where source = 'hashed'),
  0,
  'the owner of another organization does not read the pull'
);

-- The claim checks: lease bounds, a stage of another source, a wrong claim on
-- complete and fail, and a lease that ran out.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select throws_ok(
  $$select better_supabase.claim_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', 3601)$$,
  '22023',
  null,
  'a lease over an hour is refused'
);
select set_config(
  'bsb.claim',
  (better_supabase.claim_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', 60) ->> 'claim'),
  true
);
select throws_ok(
  format($$select better_supabase.advance_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', %L::uuid, '"x"'::jsonb,
    jsonb_build_object('run', %L, 'entity', 'customer', 'chunk', 9, 'items', '[]'::jsonb))$$,
    current_setting('bsb.claim'), current_setting('bsb.held')),
  '22023',
  null,
  'a stage of a run of another source is refused'
);
select throws_ok(
  $$select better_supabase.complete_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', gen_random_uuid())$$,
  'PT409',
  null,
  'another claim cannot complete the pull'
);
select throws_ok(
  $$select better_supabase.fail_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', gen_random_uuid(), 'x')$$,
  'PT409',
  null,
  'another claim cannot fail the pull'
);
reset role;
update better_supabase.import_pulls set lease_expires_at = now() - interval '1 second' where source = 'hashed';
set local role service_role;
select throws_ok(
  format($$select better_supabase.advance_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', %L::uuid, '"y"'::jsonb)$$,
    current_setting('bsb.claim')),
  'PT409',
  null,
  'a claim whose lease ran out cannot advance'
);
select isnt(
  better_supabase.claim_import_pull('00000000-0000-4000-8000-000000000001', 'hashed', 60) ->> 'claim',
  current_setting('bsb.claim'),
  'the next worker takes over an expired lease with a new claim'
);

-- Every pull function, old and new, runs for the service role only.
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'better_supabase' and p.proname in ('claim_import_pull', 'advance_import_pull',
     'complete_import_pull', 'fail_import_pull', 'due_import_pulls', 'delete_import_pull')
     and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
       or not has_function_privilege('service_role', p.oid, 'execute'))),
  0,
  'the pull functions are service-role only'
);

select * from finish();
rollback;
