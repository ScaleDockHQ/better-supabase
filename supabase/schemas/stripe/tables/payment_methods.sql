create table stripe.payment_methods (
  _raw_data jsonb not null,
  _last_synced_at timestamptz,
  _updated_at timestamptz not null default now(),
  _account_id text not null,
  id text generated always as (_raw_data ->> 'id') stored primary key,
  customer text generated always as (case when jsonb_typeof(_raw_data -> 'customer') = 'object' then _raw_data -> 'customer' ->> 'id' else _raw_data ->> 'customer' end) stored,
  type text generated always as (_raw_data ->> 'type') stored,
  created bigint generated always as ((_raw_data ->> 'created')::bigint) stored
);

alter table stripe.payment_methods enable row level security;

revoke all on stripe.payment_methods from anon, authenticated;

grant all on stripe.payment_methods to service_role;
