-- invoice_task_materials: a work item's billable, uninvoiced, priced material
-- lines become lines of a draft invoice and are marked invoiced with the
-- invoice line's id, all or nothing, and only within the invoice's
-- organization. Run with `supabase test db`.
begin;
select plan(6);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select set_config('test.task', (better_supabase.create_work_item(
  '00000000-0000-4000-8000-000000000001', '{"title": "Replace the pump"}', null) ->> 'id'), true);
select set_config('test.pump', (better_supabase.upsert_work_item_material_line(current_setting('test.task')::uuid, null,
  '{"description": "Pump", "quantity": 2, "unitAmount": 1250, "unitCost": 800, "taxRateBps": 2100}') ->> 'id'), true);
select set_config('test.spare', (better_supabase.upsert_work_item_material_line(current_setting('test.task')::uuid, null,
  '{"description": "Spare", "quantity": 1, "unitAmount": 999, "billable": false}') ->> 'id'), true);
select set_config('test.invoice', (better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001', '{"title": "Pump", "currency": "EUR"}'::jsonb, null) ->> 'id'), true);

select throws_ok(
  format($q$select better_supabase.invoice_task_materials(%L::uuid, %L::uuid, array[%L::uuid])$q$,
    current_setting('test.invoice'), current_setting('test.task'), current_setting('test.spare')),
  '22023',
  'each line must be a billable, uninvoiced, priced material line of this work item',
  'a line that is not billable is refused'
);

select is(
  (better_supabase.invoice_task_materials(current_setting('test.invoice')::uuid, current_setting('test.task')::uuid, null)
    -> 'invoice' ->> 'total')::bigint,
  3025::bigint,
  'the billable line is billed with its tax'
);

select is(
  (select invoice_ref from better_supabase.work_item_material_lines where id = current_setting('test.pump')::uuid),
  (select id::text from better_supabase.invoice_lines where parent_id = current_setting('test.invoice')::uuid),
  'the material line points at its invoice line'
);

select ok(
  (select invoiced_at is null from better_supabase.work_item_material_lines where id = current_setting('test.spare')::uuid),
  'a line that is not billable stays uninvoiced'
);

select throws_ok(
  format($q$select better_supabase.invoice_task_materials(%L::uuid, %L::uuid, null)$q$,
    current_setting('test.invoice'), current_setting('test.task')),
  '22023',
  'the work item has no billable, uninvoiced, priced material lines',
  'an invoiced line is not billed twice'
);

select set_config('test.foreign', (better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000002', '{"title": "Elsewhere", "currency": "EUR"}'::jsonb, null) ->> 'id'), true);

select throws_ok(
  format($q$select better_supabase.invoice_task_materials(%L::uuid, %L::uuid, null)$q$,
    current_setting('test.foreign'), current_setting('test.task')),
  '22023',
  'no such work item in this invoice''s organization',
  'a work item of another organization is refused'
);

select * from finish();
rollback;
