create table stripe.subscription_items (
  _raw_data jsonb not null,
  _last_synced_at timestamptz,
  _updated_at timestamptz not null default now(),
  _account_id text not null,
  id text generated always as (_raw_data ->> 'id') stored primary key,
  subscription text generated always as (_raw_data ->> 'subscription') stored,
  price jsonb generated always as (_raw_data -> 'price') stored,
  quantity bigint generated always as ((_raw_data ->> 'quantity')::bigint) stored,
  created bigint generated always as ((_raw_data ->> 'created')::bigint) stored,
  deleted boolean generated always as ((_raw_data ->> 'deleted')::boolean) stored
);

alter table stripe.subscription_items enable row level security;

revoke all on stripe.subscription_items from anon, authenticated;

grant all on stripe.subscription_items to service_role;
