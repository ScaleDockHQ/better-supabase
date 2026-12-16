-- Dimension hierarchies, defaults, rules, blocked pairs and allocations
-- (BS-I20). The admin (…00a1) of Acme (…0001) books expenses by location,
-- rolls them up, then adds a required rule, a blocked pair, defaults and a
-- rent allocation; the member (…00a2) can't run it.
begin;
-- The file runs in a fresh organization made here instead of Acme, so the
-- rows other seeds add to Acme (supabase/seeds/*.sql) never change what it
-- reads. As in Acme, the admin (…a1) owns it on the pro plan and …a2 is a member.
insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-000000f10001', 'Acme', 'acme-pgtap');
insert into public.memberships (organization_id, user_id, role)
select '00000000-0000-4000-8000-000000f10001', m.user_id, r.id
from (values ('00000000-0000-4000-8000-0000000000a1'::uuid, 'owner'),
             ('00000000-0000-4000-8000-0000000000a2'::uuid, 'member')) m (user_id, role)
join better_supabase.roles r on r.key = m.role;
insert into public.subscriptions (organization_id, plan_key, status, current_period_end)
values ('00000000-0000-4000-8000-000000f10001', 'pro', 'active', now() + interval '18 days');
select plan(12);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f10001"}}',
  true
);
set local role authenticated;

select better_supabase.setup_accounting('00000000-0000-4000-8000-000000f10001', 'EUR');
select better_supabase.open_fiscal_year('00000000-0000-4000-8000-000000f10001', 2026);
select set_config('test.gen', (
  select id::text from better_supabase.accounting_journals
  where tenant_id = '00000000-0000-4000-8000-000000f10001' and code = 'GEN'
), true);

-- Dimensions: location (NL with children AMS and RTM), unit, project, region.
select better_supabase.upsert_accounting_dimension('00000000-0000-4000-8000-000000f10001', 'location', 'Location');
select better_supabase.upsert_accounting_dimension('00000000-0000-4000-8000-000000f10001', 'unit', 'Unit');
select better_supabase.upsert_accounting_dimension('00000000-0000-4000-8000-000000f10001', 'project', 'Project');
select better_supabase.upsert_accounting_dimension('00000000-0000-4000-8000-000000f10001', 'region', 'Region');
select set_config('test.location', (select id::text from better_supabase.accounting_dimensions where tenant_id = '00000000-0000-4000-8000-000000f10001' and key = 'location'), true);
select set_config('test.unit', (select id::text from better_supabase.accounting_dimensions where tenant_id = '00000000-0000-4000-8000-000000f10001' and key = 'unit'), true);
select set_config('test.project', (select id::text from better_supabase.accounting_dimensions where tenant_id = '00000000-0000-4000-8000-000000f10001' and key = 'project'), true);
select set_config('test.region', (select id::text from better_supabase.accounting_dimensions where tenant_id = '00000000-0000-4000-8000-000000f10001' and key = 'region'), true);
select better_supabase.upsert_accounting_dimension_value(current_setting('test.location')::uuid, 'NL', 'Netherlands');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.location')::uuid, 'AMS', 'Amsterdam');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.location')::uuid, 'RTM', 'Rotterdam');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.unit')::uuid, 'U1', 'Unit 1');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.unit')::uuid, 'U2', 'Unit 2');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.unit')::uuid, 'U3', 'Unit 3');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.project')::uuid, 'P1', 'Project 1');
select better_supabase.upsert_accounting_dimension_value(current_setting('test.region')::uuid, 'EU', 'Europe');
select set_config('test.nl', (select id::text from better_supabase.accounting_dimension_values where dimension_id = current_setting('test.location')::uuid and code = 'NL'), true);
select set_config('test.ams', (select id::text from better_supabase.accounting_dimension_values where dimension_id = current_setting('test.location')::uuid and code = 'AMS'), true);
select set_config('test.rtm', (select id::text from better_supabase.accounting_dimension_values where dimension_id = current_setting('test.location')::uuid and code = 'RTM'), true);

select is(
  better_supabase.set_accounting_dimension_value_parent(current_setting('test.ams')::uuid, current_setting('test.nl')::uuid) ->> 'parentId',
  current_setting('test.nl'),
  'a value sits under another value of its dimension'
);
select better_supabase.set_accounting_dimension_value_parent(current_setting('test.rtm')::uuid, current_setting('test.nl')::uuid);
select throws_ok(
  format($$select better_supabase.set_accounting_dimension_value_parent(%L::uuid, %L::uuid)$$, current_setting('test.nl'), current_setting('test.ams')),
  '22023',
  'a dimension value can''t sit under itself or its own descendants',
  'a value can''t sit under its own descendant'
);

-- Expenses by location: 100 euro in Amsterdam and 200 in Rotterdam.
select better_supabase.post_accounting_entry((better_supabase.upsert_accounting_entry(
  current_setting('test.gen')::uuid, '2026-03-05',
  '[{"accountCode":"6000","debit":"10000","dimensions":{"location":"AMS"}},{"accountCode":"1000","credit":"10000"}]') ->> 'id')::uuid);
select better_supabase.post_accounting_entry((better_supabase.upsert_accounting_entry(
  current_setting('test.gen')::uuid, '2026-03-06',
  '[{"accountCode":"6000","debit":"20000","dimensions":{"location":"RTM"}},{"accountCode":"1000","credit":"20000"}]') ->> 'id')::uuid);

select is(
  better_supabase.accounting_profit_and_loss('00000000-0000-4000-8000-000000f10001', null, null, '{"location":{"rollup":"NL"}}') ->> 'totalExpenses',
  '30000',
  'a profit and loss by a parent value equals the sum of its children'
);
select is(
  better_supabase.accounting_profit_and_loss('00000000-0000-4000-8000-000000f10001', null, null, '{"location":"NL"}') ->> 'totalExpenses',
  '0',
  'an exact filter on the parent still matches only lines tagged with it'
);

-- A location is required on operating expenses; Amsterdam and project P1 can't mix.
select set_config('test.opex', (select id::text from better_supabase.accounting_accounts where tenant_id = '00000000-0000-4000-8000-000000f10001' and code = '6000'), true);
select better_supabase.upsert_accounting_dimension_rule('00000000-0000-4000-8000-000000f10001', 'account', current_setting('test.opex'), 'location', 'code_mandatory');
select better_supabase.upsert_accounting_dimension_block('00000000-0000-4000-8000-000000f10001', 'location', 'AMS', 'project', 'P1');

select set_config('test.bare', better_supabase.upsert_accounting_entry(
  current_setting('test.gen')::uuid, '2026-03-07',
  '[{"accountCode":"6000","debit":"5000"},{"accountCode":"1000","credit":"5000"}]') ->> 'id', true);
select throws_ok(
  format($$select better_supabase.post_accounting_entry(%L::uuid)$$, current_setting('test.bare')),
  '22023',
  'account 6000 needs the location dimension',
  'a post to a Code Mandatory account without the dimension is rejected'
);

select set_config('test.pair', better_supabase.upsert_accounting_entry(
  current_setting('test.gen')::uuid, '2026-03-07',
  '[{"accountCode":"6000","debit":"5000","dimensions":{"location":"AMS","project":"P1"}},{"accountCode":"1000","credit":"5000"}]') ->> 'id', true);
select throws_ok(
  format($$select better_supabase.post_accounting_entry(%L::uuid)$$, current_setting('test.pair')),
  '22023',
  'a line carries dimension values that are blocked together',
  'a blocked pair is rejected'
);

-- A party defaults the location, and the location presets a region.
select better_supabase.upsert_accounting_dimension_default('00000000-0000-4000-8000-000000f10001', 'party', '00000000-0000-4000-8000-00000000c001', 'location', 'AMS');
select better_supabase.upsert_accounting_dimension_default('00000000-0000-4000-8000-000000f10001', 'dimension_value', current_setting('test.ams'), 'region', 'EU');
select set_config('test.inherit', better_supabase.upsert_accounting_entry(
  current_setting('test.gen')::uuid, '2026-03-08',
  '[{"accountCode":"6000","debit":"7000","partyId":"00000000-0000-4000-8000-00000000c001"},{"accountCode":"1000","credit":"7000"}]') ->> 'id', true);
select better_supabase.post_accounting_entry(current_setting('test.inherit')::uuid);

select is(
  (select dimensions from better_supabase.accounting_entry_lines
   where entry_id = current_setting('test.inherit')::uuid and debit > 0),
  '{"location":"AMS","region":"EU"}'::jsonb,
  'a line for a party with a default location inherits it and the region the location presets'
);

-- Rent of 3,000 euro on 6800 spread over three units by square meters.
select better_supabase.post_accounting_entry((better_supabase.upsert_accounting_entry(
  current_setting('test.gen')::uuid, '2026-03-10',
  '[{"accountCode":"6800","debit":"300000"},{"accountCode":"1000","credit":"300000"}]') ->> 'id')::uuid);
select set_config('test.rent', (select id::text from better_supabase.accounting_accounts where tenant_id = '00000000-0000-4000-8000-000000f10001' and code = '6800'), true);
select set_config('test.march', (select id::text from better_supabase.accounting_periods where tenant_id = '00000000-0000-4000-8000-000000f10001' and fiscal_year = 2026 and number = 3), true);
select set_config('test.rule', better_supabase.upsert_accounting_allocation_rule(
  '00000000-0000-4000-8000-000000f10001', 'Rent by square meters', current_setting('test.rent')::uuid, 'unit',
  '[{"code":"U1","weight":50},{"code":"U2","weight":30},{"code":"U3","weight":20}]') ->> 'id', true);
select set_config('test.run', better_supabase.run_accounting_allocation(current_setting('test.rule')::uuid, current_setting('test.march')::uuid)::text, true);

select is(
  current_setting('test.run')::jsonb ->> 'amount',
  '300000',
  'the run allocates the rent'
);
select is(
  (select count(*)::integer from better_supabase.accounting_entry_lines
   where entry_id = (current_setting('test.run')::jsonb ->> 'entryId')::uuid),
  4,
  'the allocation entry takes the cost off the source and books one line per unit'
);
select is(
  better_supabase.accounting_profit_and_loss('00000000-0000-4000-8000-000000f10001', null, null, '{"unit":"U1"}') ->> 'totalExpenses',
  '150000',
  'the first unit carries its half of the rent'
);
select is(
  (better_supabase.run_accounting_allocation(current_setting('test.rule')::uuid, current_setting('test.march')::uuid) ->> 'alreadyRun')::boolean
    and (select count(*) = 1 from better_supabase.accounting_entries where source_type = 'allocation'),
  true,
  'running it twice books it once'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000f10001"}}',
  true
);
select throws_ok(
  format($$select better_supabase.run_accounting_allocation(%L::uuid, %L::uuid)$$, current_setting('test.rule'), current_setting('test.march')),
  'P0002',
  'allocation rule not found',
  'a member who can''t read accounting can''t run an allocation'
);

select * from finish();
rollback;
