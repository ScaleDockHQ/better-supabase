-- One document flow on the fixture's access contract: the owner (…00a1) of
-- Acme (…0001) takes a deal to a quote, an order, an invoice and a payment, and
-- traces the payment back. A trace never names a document the caller can't
-- read: not to a member (…00a2) without the quotes permission, not to the owner
-- of Globex (…00a3), and not through a link that points at another
-- organization's document.
begin;
select plan(23);

select set_config('t.acme', '00000000-0000-4000-8000-000000000001', true);
select set_config('t.globex', '00000000-0000-4000-8000-000000000002', true);
select set_config('t.owner', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
select set_config('t.member', '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}', true);
select set_config('t.other', '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}', true);

-- The member reads orders, invoices and payments, and no quotes or deals.
delete from better_supabase.role_permissions x
using better_supabase.roles r, better_supabase.permissions p
where x.role_id = r.id and x.permission_id = p.id and r.scope = 'tenant' and r.key = 'member'
  and split_part(p.key, '.', 1) in ('deals', 'quotes', 'orders', 'invoices', 'payments', 'document_links');
insert into better_supabase.role_permissions (role_id, permission_id)
select r.id, p.id
from better_supabase.roles r
join better_supabase.permissions p on p.key in ('orders.read', 'invoices.read', 'payments.read', 'document_links.read')
where r.scope = 'tenant' and r.key = 'member';

select set_config('request.jwt.claims', current_setting('t.owner'), true);
set local role authenticated;

select set_config('t.company', better_supabase.upsert_company(current_setting('t.acme')::uuid, null, '{"name": "Flow customer"}') ->> 'id', true);
select set_config('t.deal', better_supabase.create_deal(current_setting('t.acme')::uuid, '{"name": "Flow deal", "currency": "EUR", "closeOn": "2099-01-01"}', null) ->> 'id', true);
select set_config('t.quote', better_supabase.create_quote(current_setting('t.acme')::uuid,
  jsonb_build_object('title', 'Flow quote', 'currency', 'EUR', 'company', jsonb_build_object('id', current_setting('t.company')),
    'origin', jsonb_build_object('type', 'deal', 'id', current_setting('t.deal'))),
  '[{"description": "Chairs", "quantity": 4, "unitAmount": "1000"}]') ->> 'id', true);

reset role;
update better_supabase.quotes set status = 'sent' where id = current_setting('t.quote')::uuid;
update better_supabase.quotes set status = 'accepted' where id = current_setting('t.quote')::uuid;
set local role authenticated;

select set_config('t.order', better_supabase.order_from_quote(current_setting('t.quote')::uuid, null) ->> 'id', true);

reset role;
update better_supabase.order_lines set quantity_fulfilled = quantity where order_id = current_setting('t.order')::uuid;
set local role authenticated;

select throws_ok(
  format($$select better_supabase.invoice_from_order(%L, '{"lines": [{"id": "%s", "quantity": 5}]}')$$, current_setting('t.order'),
    (select id from better_supabase.order_lines where order_id = current_setting('t.order')::uuid)),
  '22023',
  null,
  'an invoice can''t take more than the order delivered'
);
select set_config('t.invoice', better_supabase.invoice_from_order(current_setting('t.order')::uuid) #>> '{invoices,0,id}', true);
select is(
  (select jsonb_build_array(quantity, kind) from better_supabase.document_links
    where source_type = 'order' and source_id = current_setting('t.order') and target_id = current_setting('t.invoice')),
  '[4, "copy"]'::jsonb,
  'the invoice took the order line, with its quantity'
);
select set_config('t.payment', better_supabase.open_payment(current_setting('t.acme')::uuid, 'invoice', current_setting('t.invoice'), 4000, 'EUR', 'stripe', 'flow-1') ->> 'id', true);

select is(
  (select string_agg(d ->> 'type', ' < ' order by (d ->> 'depth')::int) from jsonb_array_elements(
    better_supabase.trace_document(current_setting('t.acme')::uuid, 'payment', current_setting('t.payment')) -> 'documents') d),
  'invoice < order < quote < deal',
  'the owner traces the payment back to the deal'
);
select is(
  (select string_agg(d ->> 'type', ' > ' order by (d ->> 'depth')::int) from jsonb_array_elements(
    better_supabase.trace_document(current_setting('t.acme')::uuid, 'deal', current_setting('t.deal'), 'targets') -> 'documents') d),
  'quote > order > invoice > payment',
  'and the deal forward to the payment'
);
select is(
  better_supabase.trace_document(current_setting('t.acme')::uuid, 'payment', current_setting('t.payment'), max_depth => 2) ->> 'truncated',
  'true',
  'a trace that stops at max_depth says so'
);
select throws_ok(
  format($$select better_supabase.cancel_order(%L, 'No longer needed')$$, current_setting('t.order')),
  'PT409',
  null,
  'an order with a live invoice can''t be cancelled'
);

-- The member: the same trace ends where the quotes permission would start.
reset role;
select set_config('request.jwt.claims', current_setting('t.member'), true);
set local role authenticated;

select is(
  (select string_agg(d ->> 'type', ' < ' order by (d ->> 'depth')::int) from jsonb_array_elements(
    better_supabase.trace_document(current_setting('t.acme')::uuid, 'payment', current_setting('t.payment')) -> 'documents') d),
  'invoice < order',
  'a member without quotes.read traces the payment to the order'
);
select is(
  better_supabase.trace_document(current_setting('t.acme')::uuid, 'payment', current_setting('t.payment')) ->> 'truncated',
  'false',
  'and the trace doesn''t say that there is more'
);
select is(
  (select count(*) from better_supabase.document_links where source_type in ('quote', 'deal') or target_type in ('quote', 'deal')),
  0::bigint,
  'the link table hides the links of quotes and deals'
);
select ok(
  better_supabase.list_document_links(current_setting('t.acme')::uuid, '{"limit": 200}')::text !~ '"(quote|deal)"',
  'and so does the list'
);
select throws_ok(
  format($$select better_supabase.trace_document(%L, 'quote', %L, 'targets')$$, current_setting('t.acme'), current_setting('t.quote')),
  'P0002',
  null,
  'a trace can''t start at a document the caller can''t read'
);
select throws_ok(
  format($$select better_supabase.trace_document(%L, 'quote', gen_random_uuid()::text)$$, current_setting('t.acme')),
  'P0002',
  null,
  'which answers as a missing document does'
);
select throws_ok(
  format($$select better_supabase.get_document_lines(%L, 'quote', %L)$$, current_setting('t.acme'), current_setting('t.quote')),
  'P0002',
  null,
  'nor are its lines readable'
);

-- Globex: nothing, under its own organization or Acme's.
reset role;
select set_config('request.jwt.claims', current_setting('t.other'), true);
set local role authenticated;

select throws_ok(
  format($$select better_supabase.trace_document(%L, 'payment', %L)$$, current_setting('t.acme'), current_setting('t.payment')),
  '42501',
  null,
  'another organization''s owner can''t trace the payment'
);
select throws_ok(
  format($$select better_supabase.trace_document(%L, 'payment', %L)$$, current_setting('t.globex'), current_setting('t.payment')),
  'P0002',
  null,
  'nor by naming their own organization'
);
select is((select count(*) from better_supabase.document_links where target_id = current_setting('t.payment')), 0::bigint, 'and reads no link of it');
select throws_ok(
  format($$select better_supabase.invoice_from_order(%L)$$, current_setting('t.order')),
  'P0002',
  null,
  'nor can they invoice the order'
);
select set_config('t.foreign', better_supabase.create_quote(current_setting('t.globex')::uuid, '{"title": "Globex quote", "currency": "EUR"}', '[]') ->> 'id', true);

-- A link row that points across organizations, as bad data would.
reset role;
set constraints all immediate;
alter table better_supabase.document_links disable trigger bsb_document_links_check;
insert into better_supabase.document_links (tenant_id, source_type, source_id, target_type, target_id, kind)
values (current_setting('t.acme')::uuid, 'quote', current_setting('t.foreign'), 'deal', current_setting('t.deal'), 'lineage');
select set_config('request.jwt.claims', current_setting('t.owner'), true);
set local role authenticated;

select is(
  (select string_agg(d ->> 'type', ' < ' order by (d ->> 'depth')::int) from jsonb_array_elements(
    better_supabase.trace_document(current_setting('t.acme')::uuid, 'payment', current_setting('t.payment')) -> 'documents') d),
  'invoice < order < quote < deal',
  'a link to another organization''s document is passed over'
);

-- An automation links as the service role: without a member's permissions, but
-- never to a record of another organization.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select lives_ok(
  format($$select better_supabase.link(%L, 'created_from', 'order', %L, 'quote', %L, null)$$, current_setting('t.acme'), current_setting('t.order'), current_setting('t.quote')),
  'the service role links two records of one organization'
);
select throws_ok(
  format($$select better_supabase.link(%L, 'created_from', 'order', %L, 'quote', %L, null)$$, current_setting('t.acme'), current_setting('t.order'), current_setting('t.foreign')),
  '42501',
  null,
  'and no record of another organization'
);

-- Anonymous callers have no way in.
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select throws_ok(
  $$select better_supabase.trace_document('00000000-0000-4000-8000-000000000001', 'payment', 'x')$$,
  '42501',
  null,
  'an anonymous caller can''t trace'
);
select throws_ok(
  $$select better_supabase.record_document_flow('00000000-0000-4000-8000-000000000001', 'a', 'x', 'b', 'y')$$,
  '42501',
  null,
  'nor write a link'
);
reset role;
select set_config('request.jwt.claims', current_setting('t.owner'), true);
set local role authenticated;
select throws_ok(
  $$select better_supabase.record_document_flow('00000000-0000-4000-8000-000000000001', 'a', 'x', 'b', 'y')$$,
  '42501',
  null,
  'and a member links through link_documents only'
);

select * from finish();
rollback;
