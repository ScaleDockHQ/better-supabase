-- claim_jobs takes up to batch visible messages through pgmq.read, skips a
-- hidden one, and queue tables carry aggressive autovacuum settings. Needs the
-- queue module at version 17 or later, so run it after the fixture is
-- regenerated.
begin;
select plan(6);

do $$
begin
  perform better_supabase.ensure_job_queue('claim_order_test');
  perform better_supabase.enqueue_job('claim_order_test', jsonb_build_object('n', g))
  from generate_series(1, 5) g;
end;
$$;
-- The first message becomes visible only in an hour.
select null from pgmq.set_vt('claim_order_test', (select min(msg_id) from pgmq.q_claim_order_test), 3600);

select ok(
  (select reloptions @> array['autovacuum_vacuum_scale_factor=0', 'autovacuum_vacuum_threshold=1000']
   from pg_catalog.pg_class where oid = 'pgmq.q_claim_order_test'::regclass),
  'queue tables vacuum after 1,000 dead rows'
);

create temporary table claimed on commit drop as
select id from better_supabase.claim_jobs('claim_order_test', 60, 3);

select is((select count(*) from claimed), 3::bigint, 'a claim takes up to batch messages');
select is(
  (select array_agg(id order by id) from claimed),
  (select array_agg(msg_id order by msg_id) from (
     select msg_id from pgmq.q_claim_order_test order by msg_id offset 1 limit 3) s),
  'the oldest visible messages are claimed, and a hidden one is skipped'
);
select is(
  (select count(*) from pgmq.q_claim_order_test where read_ct = 1),
  3::bigint,
  'each claimed message counts one read'
);
select is(
  (select count(*) from better_supabase.claim_jobs('claim_order_test', 60, 10)),
  1::bigint,
  'the next claim takes what is left visible'
);
select is(
  (select count(*) from better_supabase.claim_jobs('claim_order_test', 60, 10)),
  0::bigint,
  'nothing is visible until the leases end'
);

select * from finish();
rollback;
