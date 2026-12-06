create table stripe.customers (
  _raw_data jsonb not null,
  _last_synced_at timestamptz,
  _updated_at timestamptz not null default now(),
  _account_id text not null,
  id text generated always as (_raw_data ->> 'id') stored primary key,
  email text generated always as (_raw_data ->> 'email') stored,
  name text generated always as (_raw_data ->> 'name') stored,
  created bigint generated always as ((_raw_data ->> 'created')::bigint) stored
);

alter table stripe.customers enable row level security;

revoke all on stripe.customers from anon, authenticated;

grant all on stripe.customers to service_role;
