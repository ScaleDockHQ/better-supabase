create table billing.invoices (
  id bigint primary key,
  total numeric not null,
  customer_id bigint,
  constraint invoices_total_positive check (total >= 0)
);

alter table billing.invoices
  add constraint invoices_customer_fk foreign key (customer_id)
    references billing.customers (id) not valid,
  add constraint "invoices_id_check" check (id > 0 and total < 1000000);

alter table lines add constraint lines_amount_check check (amount <> 0);

-- alter table billing.invoices add constraint invoices_ghost check (true);
alter table billing.invoices drop constraint if exists invoices_old_check;
