-- Release and transfer of a partly fulfilled allocation. The admin (…00a1) of
-- Acme (…0001) holds 6 of 10 bolts for an order, 4 on backorder, and ships 3.
-- Releasing the rest closes the allocation as fulfilled with the 3 it shipped,
-- so a cancelled shipment can still come back, and a transfer leaves what was
-- shipped with the old document.
begin;
select plan(6);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('t.product', better_supabase.upsert_product('00000000-0000-4000-8000-000000000001', null, 'Bolt', 'bolt', null, 'physical', null) ->> 'id', true);
select set_config('t.v', better_supabase.upsert_variant(current_setting('t.product')::uuid, null, 'BOLT-9', null, 'Bolt', null, null, true, false, null) ->> 'id', true);
select set_config('t.l', better_supabase.upsert_location('00000000-0000-4000-8000-000000000001', null, 'WH9', 'Warehouse 9', null, null) ->> 'id', true);
select better_supabase.adjust_stock(current_setting('t.v')::uuid, current_setting('t.l')::uuid, 6, 'receipt', 'in', null);
select set_config('t.a', (better_supabase.allocate_stock('00000000-0000-4000-8000-000000000001', current_setting('t.v')::uuid, current_setting('t.l')::uuid, 10, 'order', 'o1', 'l1', true) ->> 'id'), true);
select better_supabase.fulfill_allocation(current_setting('t.a')::uuid, 3, null);

select is(
  (select jsonb_build_array(x ->> 'status', (x ->> 'quantity')::numeric, (x ->> 'fulfilled')::numeric, (x ->> 'allocated')::numeric)
   from jsonb_array_elements(jsonb_build_array(better_supabase.release_allocation(current_setting('t.a')::uuid))) x),
  '["fulfilled", 3, 3, 0]'::jsonb,
  'releasing the rest of a partly fulfilled allocation closes it as fulfilled with what it shipped'
);
select is(
  (select (y ->> 'allocated')::numeric from jsonb_array_elements(better_supabase.inventory_levels('00000000-0000-4000-8000-000000000001', array[current_setting('t.v')::uuid])) y limit 1),
  0::numeric,
  'the release frees what the allocation held'
);
select is(
  better_supabase.restore_allocation(current_setting('t.a')::uuid, 1, null) ->> 'status',
  'open',
  'a cancelled shipment of a released order can still come back'
);

select is(
  (select jsonb_build_array(x ->> 'documentId', (x ->> 'quantity')::numeric, (x ->> 'fulfilled')::numeric)
   from jsonb_array_elements(jsonb_build_array(better_supabase.transfer_allocation(current_setting('t.a')::uuid, 'order', 'o2', 'l5'))) x),
  '["o2", 1, 0]'::jsonb,
  'a transfer moves only what is left to ship'
);
select is(
  (select jsonb_build_array(x ->> 'status', (x ->> 'quantity')::numeric, (x ->> 'fulfilled')::numeric)
   from jsonb_array_elements(better_supabase.list_allocations('00000000-0000-4000-8000-000000000001', 'order', 'o1')) x),
  '["fulfilled", 2, 2]'::jsonb,
  'the old order keeps what it shipped, as fulfilled'
);

select set_config('t.b', (better_supabase.allocate_stock('00000000-0000-4000-8000-000000000001', current_setting('t.v')::uuid, current_setting('t.l')::uuid, 2, 'order', 'o3', 'l1', true) ->> 'id'), true);
select is(
  better_supabase.release_allocation(current_setting('t.b')::uuid) ->> 'status',
  'released',
  'an allocation that shipped nothing is released'
);

select * from finish();
rollback;
