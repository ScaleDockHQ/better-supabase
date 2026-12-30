-- The coverage decisions and the quantity change that block operations call:
-- signed-in users run them through `api`, `anon` can't, an agent acting for the
-- owner may not decide or decide again, and a decision names a coverage of its
-- own organization. Acme's owner is …a1, a member without the
-- manage keys …a2, and Globex's owner …a3.
begin;
select plan(21);

select function_privs_are(s.name, f.name, f.args, r.name,
  case when r.name = 'anon' then '{}'::text[] else array['EXECUTE'] end,
  format('%s on %s.%s', r.name, s.name, f.name))
from (values ('better_supabase'), ('api')) s (name)
cross join (values
  ('decide_coverage', array['uuid', 'text', 'uuid', 'uuid', 'text', 'text', 'numeric', 'text']),
  ('redecide_coverage', array['uuid', 'text', 'text', 'text', 'numeric']),
  ('change_subscription_quantity', array['uuid', 'numeric', 'date', 'boolean'])
) f (name, args)
cross join (values ('anon'), ('authenticated')) r (name);

create temporary table ids (name text primary key, id uuid) on commit drop;
grant select, insert on ids to authenticated;

insert into better_supabase.contract_coverages (id, tenant_id, source, asset_id, starts_on, ends_on)
values
  ('00000000-0000-4000-8000-00000000cc01', '00000000-0000-4000-8000-000000000001', 'warranty', gen_random_uuid(), '2026-01-01', '2027-12-31'),
  ('00000000-0000-4000-8000-00000000cc02', '00000000-0000-4000-8000-000000000002', 'warranty', gen_random_uuid(), '2026-01-01', '2027-12-31');

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into ids values ('decision', api.decide_coverage(
  '00000000-0000-4000-8000-000000000001', 'work_order_line', gen_random_uuid(), null, 'customer', 'c1', 100
));
select is(
  (api.redecide_coverage((select id from ids where name = 'decision'), 'Agreed split', new_amount => 50) ->> 'amount')::numeric,
  50::numeric,
  'the owner decides coverage and decides it again'
);
select isnt(
  api.decide_coverage('00000000-0000-4000-8000-000000000001', 'work_order_line', gen_random_uuid(), '00000000-0000-4000-8000-00000000cc01', 'customer', 'c1', 100),
  null,
  'a decision names a coverage of its own organization'
);
select throws_ok(
  $$select api.decide_coverage('00000000-0000-4000-8000-000000000001', 'work_order_line', gen_random_uuid(), '00000000-0000-4000-8000-00000000cc02', 'customer', 'c1', 100)$$,
  'P0002',
  'no such coverage',
  'a coverage of another organization is not found'
);
select throws_ok(
  $$select api.decide_coverage('00000000-0000-4000-8000-000000000001', 'work_order_line', gen_random_uuid(), gen_random_uuid(), 'customer', 'c1', 100)$$,
  'P0002',
  'no such coverage',
  'a coverage that does not exist gives the same error'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","client_id":"agent","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select throws_ok(
  $$select api.decide_coverage('00000000-0000-4000-8000-000000000001', 'work_order_line', gen_random_uuid(), null, 'customer', 'c1', 100)$$,
  '42501',
  'Only the user may decide this, not an agent or client acting for them',
  'an OAuth client acting for the owner may not decide coverage'
);

-- This agent holds every scope of the owner, so only the human-only check stops it.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false},"app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select throws_ok(
  $$select api.redecide_coverage((select id from ids where name = 'decision'), 'Agent', new_amount => 1)$$,
  '42501',
  'Only the user may decide this, not an agent or client acting for them',
  'an agent with the scopes of the owner may not decide coverage again'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
select throws_ok(
  $$select api.decide_coverage('00000000-0000-4000-8000-000000000001', 'work_order_line', gen_random_uuid(), null, 'customer', 'c1', 100)$$,
  '42501',
  'not allowed to decide coverage',
  'a member without contracts.manage may not decide coverage'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);
select throws_ok(
  $$select api.redecide_coverage((select id from ids where name = 'decision'), 'Poached')$$,
  'P0002',
  'Coverage decision not found',
  'the owner of another organization does not find the decision'
);
select throws_ok(
  $$select api.change_subscription_quantity(gen_random_uuid(), 3)$$,
  'P0002',
  'Subscription not found',
  'a quantity change reaches the function through api'
);

select * from finish();
rollback;
