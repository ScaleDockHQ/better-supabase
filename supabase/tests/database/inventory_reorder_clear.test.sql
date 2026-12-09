-- Clearing a level's reorder setting, and the reorder supplier's record check.
-- The admin (…00a1) of Acme (…0001) manages Acme's inventory; a company of
-- Acme is a registered supplier record, one of Globex (…0002) is not Acme's.
begin;
select plan(8);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('t.product', better_supabase.upsert_product('00000000-0000-4000-8000-000000000001', null, 'Saw', 'saw', null, 'physical', null) ->> 'id', true);
select set_config('t.v', better_supabase.upsert_variant(current_setting('t.product')::uuid, null, 'SAW-1', null, 'Saw', null, null, true, false, null) ->> 'id', true);
select set_config('t.l', better_supabase.upsert_location('00000000-0000-4000-8000-000000000001', null, 'WH8', 'Warehouse 8', null, null) ->> 'id', true);
select set_config('t.supplier', better_supabase.upsert_company('00000000-0000-4000-8000-000000000001', null, '{"name": "Saw supplier"}') ->> 'id', true);

select throws_ok(
  format($$select better_supabase.set_reorder_supplier(%L, %L, 'company', %L)$$, current_setting('t.v'), current_setting('t.l'), gen_random_uuid()),
  'P0002',
  null,
  'a supplier of a registered type that does not exist is refused'
);
select throws_ok(
  format($$select better_supabase.set_reorder_supplier(%L, %L, 'company', 'not-a-uuid')$$, current_setting('t.v'), current_setting('t.l')),
  'P0002',
  null,
  'an id that is not of the type''s key type is refused the same way'
);
select is(
  better_supabase.set_reorder_supplier(current_setting('t.v')::uuid, current_setting('t.l')::uuid, 'company', current_setting('t.supplier')),
  true,
  'a supplier of the organization is stored'
);
select throws_ok(
  format($$select better_supabase.clear_reorder_supplier('company', %L)$$, current_setting('t.supplier')),
  '55000',
  null,
  'a signed-in caller cannot clear a supplier that still exists'
);

select better_supabase.set_reorder_quantity(current_setting('t.v')::uuid, current_setting('t.l')::uuid, 12);
select better_supabase.set_reorder_point(current_setting('t.v')::uuid, current_setting('t.l')::uuid, 4);
select better_supabase.adjust_stock(current_setting('t.v')::uuid, current_setting('t.l')::uuid, 9, 'receipt', 'in');

select is(
  better_supabase.clear_level_reorder(current_setting('t.v')::uuid, current_setting('t.l')::uuid),
  true,
  'a level''s reorder setting is cleared in one call'
);
select is(
  (select row(reorder_point, reorder_quantity, reorder_supplier_type, reorder_supplier_id, on_hand = 9)::text
   from better_supabase.stock_levels
   where variant_id = current_setting('t.v')::uuid and location_id = current_setting('t.l')::uuid),
  row(null::numeric, null::numeric, null::text, null::text, true)::text,
  'the level keeps its stock and loses its reorder setting'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select throws_ok(
  format($$select better_supabase.clear_level_reorder(%L, %L)$$, current_setting('t.v'), current_setting('t.l')),
  '42501',
  null,
  'another organization''s member cannot clear it'
);
select throws_ok(
  $$select better_supabase.clear_reorder_supplier('vendor', 'v-1')$$,
  '42501',
  null,
  'a signed-in caller cannot clear a supplier type the block cannot look up'
);

select * from finish();
rollback;
