-- Stored import chunks (ADR 0437): store, claim, complete and process give a
-- worker batches that survive a retry. Processing a done chunk answers what it
-- answered, a claimed chunk is not taken twice, a stale claim is taken over, a
-- failure leaves the chunk pending, a worker can mark a chunk failed, and no API role can touch the table.
begin;
select plan(17);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('bsb.run', (better_supabase.start_import_run('00000000-0000-4000-8000-000000000001', 'chunks', '{}'::jsonb) ->> 'id'), true);
select better_supabase.mark_import_running(current_setting('bsb.run')::uuid);

select is(
  better_supabase.store_import_chunk(current_setting('bsb.run')::uuid, 'customer', 0,
    (select jsonb_agg(jsonb_build_object('key', 'c0-' || g, 'scope', '', 'data', jsonb_build_object('name', 'Chunk ' || g, 'kvk', 'c0' || g), 'refs', '{}'::jsonb)) from generate_series(1, 10) g)),
  true, 'a chunk is stored');
select better_supabase.store_import_chunk(current_setting('bsb.run')::uuid, 'customer', 1,
  (select jsonb_agg(jsonb_build_object('key', 'c1-' || g, 'scope', '', 'data', jsonb_build_object('name', 'Chunk b' || g, 'kvk', 'c1' || g), 'refs', '{}'::jsonb)) from generate_series(1, 10) g));
select is(better_supabase.import_chunk_progress(current_setting('bsb.run')::uuid), '{"pending": 2, "claimed": 0, "done": 0, "failed": 0, "stagingClosed": false}'::jsonb, 'two chunks wait');

select is(better_supabase.store_import_chunk(current_setting('bsb.run')::uuid, 'customer', 1, '[]'::jsonb), true, 'a pending chunk is replaced');
select is((select jsonb_array_length(items) from better_supabase.import_chunks where chunk = 1 and run_id = current_setting('bsb.run')::uuid), 0, 'with the new items');
select better_supabase.store_import_chunk(current_setting('bsb.run')::uuid, 'customer', 1,
  (select jsonb_agg(jsonb_build_object('key', 'c1-' || g, 'scope', '', 'data', jsonb_build_object('name', 'Chunk b' || g, 'kvk', 'c1' || g), 'refs', '{}'::jsonb)) from generate_series(1, 10) g));

-- Claiming: once, then not again while it is held.
select isnt(better_supabase.claim_import_chunk(current_setting('bsb.run')::uuid, 'customer', 0), null, 'a pending chunk is claimed');
select is(better_supabase.claim_import_chunk(current_setting('bsb.run')::uuid, 'customer', 0), null, 'a claimed chunk is not claimed again');
update better_supabase.import_chunks set claimed_at = now() - interval '1 hour' where run_id = current_setting('bsb.run')::uuid and chunk = 0;
select isnt(better_supabase.claim_import_chunk(current_setting('bsb.run')::uuid, 'customer', 0), null, 'a stale claim is taken over');

-- Processing writes the chunk and marks it done; again it answers the same.
select is((better_supabase.process_import_chunk(current_setting('bsb.run')::uuid, 'customer', 1) ->> 'inserted')::int, 10, 'processing writes the chunk');
select is(
  (select jsonb_build_array(count(*), min(status)) from better_supabase.import_chunks where run_id = current_setting('bsb.run')::uuid and chunk = 1),
  '[1, "done"]'::jsonb, 'and marks it done');
select is((better_supabase.process_import_chunk(current_setting('bsb.run')::uuid, 'customer', 1) ->> 'done')::boolean, true, 'processing a done chunk is a no-op');

-- A chunk of a canceled run is skipped and stays pending, so its queue job
-- ends without retrying against a run that will not finish.
select better_supabase.complete_import_chunk(current_setting('bsb.run')::uuid, 'customer', 0, '{}'::jsonb);
select better_supabase.store_import_chunk(current_setting('bsb.run')::uuid, 'customer', 2, '[]'::jsonb);
select better_supabase.cancel_import_run(current_setting('bsb.run')::uuid);
select is(
  better_supabase.process_import_chunk(current_setting('bsb.run')::uuid, 'customer', 2),
  '{"skipped": true}'::jsonb, 'a canceled run skips the chunk');
select is((select status from better_supabase.import_chunks where run_id = current_setting('bsb.run')::uuid and chunk = 2), 'pending', 'the failed chunk stays pending');

-- A worker that gives up marks the chunk failed; a queue sees it and stops retrying.
select is(better_supabase.fail_import_chunk(current_setting('bsb.run')::uuid, 'customer', 2, 'the file is not a customer list'), true, 'a pending chunk is marked failed');
select is(better_supabase.process_import_chunk(current_setting('bsb.run')::uuid, 'customer', 2),
  '{"failed": true, "message": "the file is not a customer list"}'::jsonb, 'processing a failed chunk answers the failure');
select is((better_supabase.import_chunk_progress(current_setting('bsb.run')::uuid) ->> 'failed')::int, 1, 'the progress counts the failed chunk');
select is(better_supabase.store_import_chunk(current_setting('bsb.run')::uuid, 'customer', 2, '[]'::jsonb), true, 'storing a failed chunk again');

reset role;
set local role authenticated;
select throws_ok($$select count(*) from better_supabase.import_chunks$$, '42501', null, 'an API role cannot read the chunks');

select * from finish();
rollback;
