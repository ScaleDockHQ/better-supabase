-- better-supabase add --adopt: the rows and settings of queue, housekeeping that no data migration holds yet.

set lock_timeout = '5s';

-- queue
create extension if not exists "pgmq";

select better_supabase.index_job_queue(q.queue_name) from pgmq.list_queues() q;

insert into better_supabase.blocks (name, version, mode)
values ('queue', 17, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- housekeeping
insert into better_supabase.blocks (name, version, mode)
values ('housekeeping', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
