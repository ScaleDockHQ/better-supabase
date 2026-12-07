begin;
select plan(7);

set local role service_role;

create temporary table ids (name text primary key, id bigint) on commit drop;
insert into ids
select 'permanent', better_supabase.enqueue_job('job_outcome_test', '{"n":1}', 0, 5, null);
select count(*) from better_supabase.claim_jobs('job_outcome_test', 60, 1);

select is(
  (select better_supabase.fail_job('job_outcome_test', id, 1, 'unknown customer', null, true) from ids where name = 'permanent'),
  'dead',
  'a permanent failure is dead on its first attempt'
);
select is(
  (select better_supabase.get_job('job_outcome_test', id) ->> 'state' from ids where name = 'permanent'),
  'dead',
  'the permanent failure is a dead letter'
);
select is(
  (select d.message ->> 'dead_reason' from better_supabase.list_dead_jobs('job_outcome_test') d),
  'permanent',
  'the dead letter records why it died'
);

insert into ids
select 'skipped', better_supabase.enqueue_job('job_outcome_test', '{"n":2}', 0, 5, null);
select count(*) from better_supabase.claim_jobs('job_outcome_test', 60, 1);

select ok(
  (select better_supabase.complete_job('job_outcome_test', id, 1, 'skipped', 'nothing to send') from ids where name = 'skipped'),
  'a skipped job completes'
);
select is(
  (select better_supabase.get_job('job_outcome_test', id) - 'enqueuedAt' - 'finishedAt' - 'id' from ids where name = 'skipped'),
  '{"queue": "job_outcome_test", "state": "done", "attempts": 1, "outcome": "skipped", "lastError": null, "skipReason": "nothing to send", "maxAttempts": 5}'::jsonb,
  'the run record keeps the outcome and the reason'
);
select is(
  (select count(*)::int from better_supabase.claim_jobs('job_outcome_test', 60, 10)),
  0,
  'neither job is claimed again'
);

select throws_ok(
  $$select better_supabase.complete_job('job_outcome_test', 1, 1, 'done', null)$$,
  '22023',
  'outcome must be skipped or null',
  'an unknown outcome is refused'
);

select * from finish();
rollback;
