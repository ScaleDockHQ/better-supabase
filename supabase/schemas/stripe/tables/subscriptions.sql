create table stripe.subscriptions (
  _raw_data jsonb not null,
  _last_synced_at timestamptz,
  _updated_at timestamptz not null default now(),
  _account_id text not null,
  id text generated always as (_raw_data ->> 'id') stored primary key,
  customer text generated always as (case when jsonb_typeof(_raw_data -> 'customer') = 'object' then _raw_data -> 'customer' ->> 'id' else _raw_data ->> 'customer' end) stored,
  status text generated always as (_raw_data ->> 'status') stored,
  created bigint generated always as ((_raw_data ->> 'created')::bigint) stored,
  cancel_at_period_end boolean generated always as ((_raw_data ->> 'cancel_at_period_end')::boolean) stored
);

alter table stripe.subscriptions enable row level security;

revoke all on stripe.subscriptions from anon, authenticated;

grant all on stripe.subscriptions to service_role;
