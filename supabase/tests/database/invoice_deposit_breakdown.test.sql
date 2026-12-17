-- An invoice counts VAT once per rate, takes a fixed line discount off a
-- credit line, and the final invoice of a quote deducts each deposit as the
-- deposit itself counts it per rate, its document discount included.
-- Ann (…a1) owns Acme (…0001).
begin;
select plan(7);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select set_config('test.per_rate', better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Small parts", "currency": "EUR"}',
  '[{"description": "A", "unitAmount": "5", "taxRateBps": 1000},
    {"description": "B", "unitAmount": "5", "taxRateBps": 1000},
    {"description": "C", "unitAmount": "5", "taxRateBps": 1000}]'
) ->> 'id', true);
select is(
  (select jsonb_build_array(subtotal, tax_total, total) from better_supabase.invoices where id = current_setting('test.per_rate')::uuid),
  '[15, 2, 17]'::jsonb,
  'VAT is counted once on the rate''s net, not per line'
);
select better_supabase.issue_invoice(current_setting('test.per_rate')::uuid, current_date);
select is(
  (select jsonb_agg(jsonb_build_array(tax_rate_bps, net, tax)) from better_supabase.invoice_tax_lines where invoice_id = current_setting('test.per_rate')::uuid),
  '[[1000, 15, 2]]'::jsonb,
  'the tax lines written on issue count VAT once per rate too'
);

select set_config('test.credit_line', better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Return", "currency": "EUR"}',
  '[{"description": "Goods", "unitAmount": "2000", "taxRateBps": 2100},
    {"description": "Returned", "unitAmount": "-500", "discountAmount": "100", "taxRateBps": 2100}]'
) ->> 'id', true);
select is(
  (select jsonb_build_array(subtotal, tax_total, total) from better_supabase.invoices where id = current_setting('test.credit_line')::uuid),
  '[1600, 336, 1936]'::jsonb,
  'a fixed discount on a credit line makes it less negative'
);

select set_config('test.allowance', better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Allowance", "currency": "EUR"}',
  '[{"description": "A", "unitAmount": "5", "discountBps": 1000, "taxRateBps": 0}]'
) ->> 'id', true);
select is(
  (select subtotal from better_supabase.invoices where id = current_setting('test.allowance')::uuid),
  4::bigint,
  'a percentage line discount is rounded as an amount of its own'
);

select set_config('test.quote', better_supabase.create_quote(
  '00000000-0000-4000-8000-000000000001',
  '{"title": "Kitchen", "currency": "EUR"}',
  '[{"description": "Work", "quantity": 1, "unitAmount": "10000", "taxRateBps": 2100}]'
) ->> 'id', true);
select better_supabase.send_quote(current_setting('test.quote')::uuid);
select better_supabase.decide_quote(current_setting('test.quote')::uuid, 'accepted', null, 'Ann');
select set_config('test.deposit', better_supabase.create_invoice(
  '00000000-0000-4000-8000-000000000001',
  jsonb_build_object('title', 'Deposit', 'currency', 'EUR', 'depositBps', 1000, 'discountBps', 1000,
    'origin', jsonb_build_object('type', 'quote', 'id', current_setting('test.quote'))),
  '[{"description": "Work", "unitAmount": "1000", "taxRateBps": 2100}]'
) ->> 'id', true);
select better_supabase.issue_invoice(current_setting('test.deposit')::uuid, current_date);
select set_config('test.final', better_supabase.invoice_from_quote(current_setting('test.quote')::uuid, null) ->> 'id', true);

select is(
  (select jsonb_agg(jsonb_build_array(tax_rate_bps, unit_amount)) from better_supabase.invoice_lines
    where parent_id = current_setting('test.final')::uuid and unit_amount < 0),
  '[[2100, -900]]'::jsonb,
  'the deduction is the deposit''s net after its document discount'
);
select is(
  (select total from better_supabase.invoices where id = current_setting('test.final')::uuid),
  (select q.total from better_supabase.quotes q where q.id = current_setting('test.quote')::uuid)
    - (select d.total from better_supabase.invoices d where d.id = current_setting('test.deposit')::uuid),
  'the final invoice and its deposit add up to the quote'
);
select is(
  (select count(*)::integer from better_supabase.invoice_lines where parent_id = current_setting('test.final')::uuid and unit_amount < 0),
  1,
  'one deduction line for the deposit''s one rate'
);

select * from finish();
rollback;
