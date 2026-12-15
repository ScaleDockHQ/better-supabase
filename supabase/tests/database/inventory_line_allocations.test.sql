-- Allocations released and moved by document line, and stock summed per
-- variant. The admin (…00a1) of Acme (…0001) holds stock for two quote lines,
-- moves part of it to an order line, releases it by line and reads the
-- variant's levels. Globex (…00b1) releases nothing of it.
begin;
select plan(12);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

-- Document and line ids of its own, so seeded or other allocations never match.
select set_config('t.q', gen_random_uuid()::text, true);
select set_config('t.ql', gen_random_uuid()::text, true);
select set_config('t.o', gen_random_uuid()::text, true);
select set_config('t.ol', gen_random_uuid()::text, true);
select set_config('t.product', better_supabase.upsert_product('00000000-0000-4000-8000-000000000001', null, 'Nut', 'nut', null, 'physical', null) ->> 'id', true);
select set_config('t.v', better_supabase.upsert_variant(current_setting('t.product')::uuid, null, 'NUT-1', null, 'Nut', null, null, true, false, null) ->> 'id', true);
select set_config('t.l', better_supabase.upsert_location('00000000-0000-4000-8000-000000000001', null, 'WH8', 'Warehouse 8', null, null) ->> 'id', true);
select better_supabase.adjust_stock(current_setting('t.v')::uuid, current_setting('t.l')::uuid, 10, 'receipt', 'in', null);

-- 6 held on quote line l1, then 6 more: 4 held and 2 on backorder.
select set_config('t.a1', better_supabase.allocate_stock('00000000-0000-4000-8000-000000000001', current_setting('t.v')::uuid, current_setting('t.l')::uuid, 6, 'quote', current_setting('t.q'), current_setting('t.ql'), true) ->> 'id', true);
select better_supabase.allocate_stock('00000000-0000-4000-8000-000000000001', current_setting('t.v')::uuid, current_setting('t.l')::uuid, 6, 'quote', current_setting('t.q'), current_setting('t.ql'), true);

-- Both allocations share the transaction's created_at; the first is made older
-- so oldest-first and newest-first are fixed rather than left to the ids.
reset role;
update better_supabase.stock_allocations set created_at = created_at - interval '1 minute'
  where id = current_setting('t.a1')::uuid;
set local role authenticated;

select is(
  (select jsonb_build_object('onHand', (x ->> 'onHand')::numeric, 'allocated', (x ->> 'allocated')::numeric, 'available', (x ->> 'available')::numeric, 'backordered', (x ->> 'backordered')::numeric, 'status', x ->> 'status')
   from jsonb_array_elements(better_supabase.inventory_variant_levels('00000000-0000-4000-8000-000000000001', array[current_setting('t.v')::uuid])) x),
  '{"onHand": 10, "allocated": 10, "available": 0, "backordered": 2, "status": "backordered"}'::jsonb,
  'inventory_variant_levels sums the variant over its locations with its backorder'
);
select is(
  (select jsonb_agg((t.x ->> 'onHand')::numeric order by t.n)
   from jsonb_array_elements(better_supabase.inventory_variant_levels('00000000-0000-4000-8000-000000000001', array[gen_random_uuid(), current_setting('t.v')::uuid])) with ordinality as t(x, n)),
  '[0, 10]'::jsonb,
  'an unknown variant reads as zero, in the order of the ids'
);

select is(
  better_supabase.transfer_line_allocations('00000000-0000-4000-8000-000000000001', 'quote', current_setting('t.ql'), 'order', current_setting('t.o'), current_setting('t.ol'), 8),
  8::numeric,
  'transfer_line_allocations moves held stock, oldest allocation first'
);
select is(
  (select jsonb_agg((x ->> 'allocated')::numeric order by x ->> 'createdAt', (x ->> 'allocated')::numeric desc)
   from jsonb_array_elements(better_supabase.list_allocations('00000000-0000-4000-8000-000000000001', 'order', current_setting('t.o'))) x),
  '[6, 2]'::jsonb,
  'each source allocation gives the order line what it held'
);
select is(
  (select jsonb_agg(jsonb_build_object('allocated', (x ->> 'allocated')::numeric, 'backordered', (x ->> 'backordered')::numeric, 'status', x ->> 'status') order by x ->> 'createdAt')
   from jsonb_array_elements(better_supabase.list_allocations('00000000-0000-4000-8000-000000000001', 'quote', current_setting('t.q'))) x),
  '[{"allocated": 2, "backordered": 2, "status": "open"}]'::jsonb,
  'the fully moved allocation leaves the quote and the backorder stays with it'
);
select is(
  better_supabase.transfer_line_allocations('00000000-0000-4000-8000-000000000001', 'quote', current_setting('t.ql'), 'order', current_setting('t.o'), current_setting('t.ol'), 0),
  0::numeric,
  'a transfer of nothing moves nothing'
);
select throws_ok(
  $$select better_supabase.transfer_line_allocations('00000000-0000-4000-8000-000000000001', 'quote', current_setting('t.ql'), 'order', null, current_setting('t.ol'), 1)$$,
  '22023',
  'a transfer names the target document type, id and line',
  'a transfer needs the target line'
);

select is(
  better_supabase.release_line_allocations('00000000-0000-4000-8000-000000000001', 'order', current_setting('t.ol'), 3),
  3::numeric,
  'release_line_allocations releases up to the quantity, newest allocation first'
);
select is(
  (select sum((x ->> 'allocated')::numeric)
   from jsonb_array_elements(better_supabase.list_allocations('00000000-0000-4000-8000-000000000001', 'order', current_setting('t.o'))) x
   where x ->> 'status' = 'open'),
  5::numeric,
  'the order line holds what it did not release'
);
select is(
  (select (x ->> 'allocated')::numeric
   from jsonb_array_elements(better_supabase.list_allocations('00000000-0000-4000-8000-000000000001', 'quote', current_setting('t.q'))) x
   where x ->> 'status' = 'open'),
  4::numeric,
  'the freed stock fills the quote backorder'
);
select is(
  better_supabase.release_line_allocations('00000000-0000-4000-8000-000000000001', 'order', current_setting('t.ol')),
  5::numeric,
  'without a quantity the whole line is released'
);

-- Another organization releases nothing.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select is(
  better_supabase.release_line_allocations('00000000-0000-4000-8000-000000000001', 'quote', current_setting('t.ql')),
  0::numeric,
  'a stranger sees no allocation of the line and releases nothing'
);

select * from finish();
rollback;
