begin;
select plan(7);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

create function pg_temp.details()
returns jsonb
language sql
as $$
  select jsonb_build_object('title', p.title, 'manufacturer', p.manufacturer, 'model', p.model, 'taxCode', p.tax_code)
  from better_supabase.products p
  where p.id = current_setting('t.product')::uuid
$$;

select set_config('t.product', better_supabase.upsert_product(
  tenant => '00000000-0000-4000-8000-000000000001', product => null, title => 'Detail drill',
  slug => 'detail-drill', description => null, kind => 'physical',
  manufacturer => 'Bosch', model => 'GSR 18V', tax_code => 'high'
) ->> 'id', true);

select is(
  pg_temp.details(),
  '{"title": "Detail drill", "manufacturer": "Bosch", "model": "GSR 18V", "taxCode": "high"}'::jsonb,
  'upsert_product writes manufacturer, model and tax code on create'
);

select better_supabase.upsert_product(
  tenant => '00000000-0000-4000-8000-000000000001', product => current_setting('t.product')::uuid,
  title => 'Detail drill 2', slug => null, description => null, kind => null
);
select is(
  pg_temp.details(),
  '{"title": "Detail drill 2", "manufacturer": "Bosch", "model": "GSR 18V", "taxCode": "high"}'::jsonb,
  'an update that leaves them out keeps them'
);

select better_supabase.upsert_product(
  tenant => '00000000-0000-4000-8000-000000000001', product => current_setting('t.product')::uuid,
  title => null, slug => null, description => null, kind => null, manufacturer => 'Makita'
);
select is(
  pg_temp.details(),
  '{"title": "Detail drill 2", "manufacturer": "Makita", "model": "GSR 18V", "taxCode": "high"}'::jsonb,
  'an update writes the manufacturer it passes and keeps the rest'
);

select better_supabase.upsert_product(
  tenant => '00000000-0000-4000-8000-000000000001', product => current_setting('t.product')::uuid,
  title => null, slug => null, description => null, kind => null, model => 'DDF484', tax_code => 'low'
);
select is(
  pg_temp.details(),
  '{"title": "Detail drill 2", "manufacturer": "Makita", "model": "DDF484", "taxCode": "low"}'::jsonb,
  'an update writes the model and tax code it passes'
);

select better_supabase.upsert_product(
  tenant => '00000000-0000-4000-8000-000000000001', product => current_setting('t.product')::uuid,
  title => null, slug => null, description => null, kind => null, clear => array['model', 'taxCode']
);
select is(
  pg_temp.details(),
  '{"title": "Detail drill 2", "manufacturer": "Makita", "model": null, "taxCode": null}'::jsonb,
  'clear empties the model and tax code'
);

select better_supabase.upsert_product('00000000-0000-4000-8000-000000000001', current_setting('t.product')::uuid, null, null, null, null, array['manufacturer']);
select is(
  pg_temp.details(),
  '{"title": "Detail drill 2", "manufacturer": null, "model": null, "taxCode": null}'::jsonb,
  'a call by position keeps clear in its place'
);

select throws_ok(
  $$select better_supabase.upsert_product('00000000-0000-4000-8000-000000000001', current_setting('t.product')::uuid, null, null, null, null, array['sku'])$$,
  '22023',
  null,
  'clear refuses a column upsert_product does not write'
);

select * from finish();
rollback;
