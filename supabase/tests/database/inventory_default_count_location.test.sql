-- inventory.options.defaultCountLocation: an imported stock count without a
-- location, in an organization with no active location, goes to the default
-- location, which import_stock_count creates or reactivates by its code.
begin;
select plan(5);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

update better_supabase.inventory_locations set active = false, code = 'OLD-' || code
where tenant_id = '00000000-0000-4000-8000-000000000001';

select ok(
  better_supabase.import_stock_count(gen_random_uuid(),
    '{"tenant":"00000000-0000-4000-8000-000000000001","data":{"lines":[]}}'::jsonb, null) ->> 'subjectId' is not null,
  'a count without a location is imported'
);
select is(
  (select jsonb_build_object('code', code, 'name', name, 'active', active) from better_supabase.inventory_locations
    where tenant_id = '00000000-0000-4000-8000-000000000001' and code = 'MAIN'),
  '{"code":"MAIN","name":"Main warehouse","active":true}'::jsonb,
  'the default location is created'
);
select set_config('bsb.main', (select id::text from better_supabase.inventory_locations
  where tenant_id = '00000000-0000-4000-8000-000000000001' and code = 'MAIN'), true);

update better_supabase.inventory_locations set active = false
where tenant_id = '00000000-0000-4000-8000-000000000001' and code = 'MAIN';
select set_config('bsb.count', better_supabase.import_stock_count(gen_random_uuid(),
  '{"tenant":"00000000-0000-4000-8000-000000000001","data":{"lines":[]}}'::jsonb, null) ->> 'subjectId', true);
select is(
  (select location_id::text from better_supabase.stock_counts where id = current_setting('bsb.count')::uuid),
  current_setting('bsb.main'),
  'an archived default location is reactivated, not created twice'
);
select is(
  (select count(*)::int from better_supabase.inventory_locations
    where tenant_id = '00000000-0000-4000-8000-000000000001' and active),
  1,
  'only the default location is active'
);

insert into better_supabase.inventory_locations (tenant_id, code, name)
values ('00000000-0000-4000-8000-000000000001', 'SECOND', 'Second warehouse');
select throws_ok(
  $$select better_supabase.import_stock_count(gen_random_uuid(),
    '{"tenant":"00000000-0000-4000-8000-000000000001","data":{"lines":[]}}'::jsonb, null)$$,
  '22023',
  null,
  'with two active locations a count without one is still refused'
);

select * from finish();
rollback;
