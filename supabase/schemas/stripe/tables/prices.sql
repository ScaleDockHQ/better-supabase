create table stripe.prices (
  _raw_data jsonb not null,
  _last_synced_at timestamptz,
  _updated_at timestamptz not null default now(),
  _account_id text not null,
  id text generated always as (_raw_data ->> 'id') stored primary key,
  product text generated always as (case when jsonb_typeof(_raw_data -> 'product') = 'object' then _raw_data -> 'product' ->> 'id' else _raw_data ->> 'product' end) stored,
  currency text generated always as (_raw_data ->> 'currency') stored,
  unit_amount bigint generated always as ((_raw_data ->> 'unit_amount')::bigint) stored,
  created bigint generated always as ((_raw_data ->> 'created')::bigint) stored
);

alter table stripe.prices enable row level security;

revoke all on stripe.prices from anon, authenticated;

grant all on stripe.prices to service_role;
