-- ready_job_queues names only the queues with a job claim_jobs takes now,
-- and job_queue_stats_many returns per-queue counts in one call.
begin;
select plan(6);

set local role service_role;

select better_supabase.enqueue_job('ready_test_due', '{}', 0, 5, null);
select better_supabase.enqueue_job('ready_test_later', '{}', 3600, 5, null);

select is(
  (select array_agg(queue order by queue) from better_supabase.ready_job_queues(array['ready_test_due', 'ready_test_later', 'ready_test_missing'])),
  array['ready_test_due'],
  'a due queue is ready; a delayed or missing one is not'
);

select is(
  (
    select jsonb_agg(
      jsonb_build_object('queue', queue, 'ready', ready, 'delayed', delayed, 'in_flight', in_flight, 'dead', dead)
      order by queue
    )
    from better_supabase.job_queue_stats_many(array['ready_test_due', 'ready_test_later', 'ready_test_missing'])
  ),
  '[{"dead":0,"delayed":0,"in_flight":0,"queue":"ready_test_due","ready":1},{"dead":0,"delayed":1,"in_flight":0,"queue":"ready_test_later","ready":0},{"dead":0,"delayed":0,"in_flight":0,"queue":"ready_test_missing","ready":0}]'::jsonb,
  'job_queue_stats_many returns counts for existing and missing queues in one call'
);

select is(
  (select count(*)::int from better_supabase.job_queue_stats_many('{}')),
  0,
  'job_queue_stats_many returns no rows for an empty list'
);

select is(
  (select count(*)::int from better_supabase.claim_jobs('ready_test_due', 60, 10)),
  1,
  'the ready queue has the job'
);

select is(
  (select count(*)::int from better_supabase.ready_job_queues(array['ready_test_due'])),
  0,
  'a claimed job leaves its queue not ready'
);

select is(
  (select count(*)::int from better_supabase.ready_job_queues('{}')),
  0,
  'no queues, no rows'
);

select * from finish();
rollback;
