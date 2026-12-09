-- cron_schedule_valid applies assertCron's rules: five cron fields inside
-- their ranges, a macro or an interval. The drain scheduler's schedule_job
-- refuses what it rejects with the hint SCHEDULE_INVALID.
begin;
select plan(6);

select ok(better_supabase.cron_schedule_valid('0 9-17/2 * * mon-fri'), 'ranges, steps and weekday names pass');
select ok(better_supabase.cron_schedule_valid('@daily'), 'a macro passes');
select ok(better_supabase.cron_schedule_valid('5 minutes'), 'an interval passes');
select ok(not better_supabase.cron_schedule_valid('abc 99 * * *'), 'text and an hour past 23 fail');
select ok(not better_supabase.cron_schedule_valid('0 0 31 13 *'), 'a month past 12 fails');
select ok(not better_supabase.cron_schedule_valid('* * * *'), 'four fields fail');

select * from finish();
rollback;
