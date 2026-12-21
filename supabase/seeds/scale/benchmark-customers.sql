-- Import mode would queue one search document per customer. The DDL and
-- insert commit together, so no other session sees the trigger disabled.
begin;
alter table public.customers disable trigger bsb_search_customer_insert;
insert into public.customers (id, organization_id, name, status, metadata, created_at)
select ('ba5e0000-0000-4000-a000-' || lpad(to_hex(g), 12, '0'))::uuid,
       ('ba5e0000-0000-4000-9000-' || lpad(to_hex((g - 1) / {{perTenant}} + 1), 12, '0'))::uuid,
       'Scale ' || lpad(g::text, 8, '0'),
       case when g % 3 = 0 then 'active' else 'lead' end,
       '{"source":"bsb-customer-benchmark"}',
       timestamptz '2025-01-01 00:00:00+00' + g * interval '1 second'
from generate_series({{from}}, {{to}}) g;
alter table public.customers enable trigger bsb_search_customer_insert;
commit;
