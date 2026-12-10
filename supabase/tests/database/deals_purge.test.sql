-- purge_deal is the hard delete of a deal (ADR 1293), and delete_deal stays one
-- minor release as its deprecated alias. Both return true for a deal they
-- remove and false for one that is gone. Run with `supabase test db`.
begin;
select plan(5);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
insert into better_supabase.deals (id, tenant_id, number, identifier, name, amount, currency, expected_close_on)
values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-000000000001', 9301, 'PG-1', 'Purged deal', 1000, 'EUR', current_date),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-000000000001', 9302, 'PG-2', 'Deleted deal', 1000, 'EUR', current_date);

select is(
  better_supabase.purge_deal('00000000-0000-4000-8000-0000000000d1'),
  true,
  'purge_deal removes a deal'
);
select is(
  (select count(*)::integer from better_supabase.deals where id = '00000000-0000-4000-8000-0000000000d1'),
  0,
  'the purged deal is gone'
);
select is(
  better_supabase.purge_deal('00000000-0000-4000-8000-0000000000d1'),
  false,
  'purging a gone deal returns false'
);
select is(
  better_supabase.delete_deal('00000000-0000-4000-8000-0000000000d2'),
  true,
  'the deprecated delete_deal still removes a deal'
);
select is(
  better_supabase.delete_deal('00000000-0000-4000-8000-0000000000d2'),
  false,
  'deleting a gone deal returns false'
);

select * from finish();
rollback;
