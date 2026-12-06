create table stripe.invoices (
  _raw_data jsonb not null,
  _last_synced_at timestamptz,
  _updated_at timestamptz not null default now(),
  _account_id text not null,
  id text generated always as (_raw_data ->> 'id') stored primary key,
  customer text generated always as (case when jsonb_typeof(_raw_data -> 'customer') = 'object' then _raw_data -> 'customer' ->> 'id' else _raw_data ->> 'customer' end) stored,
  number text generated always as (_raw_data ->> 'number') stored,
  status text generated always as (_raw_data ->> 'status') stored,
  currency text generated always as (_raw_data ->> 'currency') stored,
  total bigint generated always as ((_raw_data ->> 'total')::bigint) stored,
  created bigint generated always as ((_raw_data ->> 'created')::bigint) stored,
  hosted_invoice_url text generated always as (_raw_data ->> 'hosted_invoice_url') stored
);

alter table stripe.invoices enable row level security;

revoke all on stripe.invoices from anon, authenticated;

grant all on stripe.invoices to service_role;
