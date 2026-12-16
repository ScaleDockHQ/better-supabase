-- The migration sets lock_timeout before it locks a table.
set lock_timeout = '5s';

create index invoices_customer_idx on public.invoices (customer_id);
alter table public.invoices add constraint invoices_total check (total >= 0) not valid;
alter table public.invoices validate constraint invoices_total;
alter table public.orders validate constraint orders_total;
