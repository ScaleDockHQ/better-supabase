-- Custom field values: setting a value again replaces it and seals it once,
-- and a value can be changed or removed by its id. The admin (…00a1) owns
-- Acme (…0001); …00a3 belongs to another organization.
begin;
select plan(29);

create temporary table acme_plan (id uuid) on commit drop;
create temporary table acme_visits (id uuid) on commit drop;
create temporary table acme_value (id uuid) on commit drop;
create temporary table acme_visit_value (id uuid) on commit drop;
grant all on acme_plan, acme_visits, acme_value, acme_visit_value to authenticated;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into acme_plan
select (better_supabase.upsert_field_definition(
  '00000000-0000-4000-8000-000000000001', 'person', 'plan', 'Plan', 'text', false
) ->> 'id')::uuid;
insert into acme_visits
select (better_supabase.upsert_field_definition(
  '00000000-0000-4000-8000-000000000001', 'person', 'bsn', 'BSN', 'bsn', false
) ->> 'id')::uuid;

insert into acme_value
select (better_supabase.set_field_value(
  '00000000-0000-4000-8000-000000000001', 'contact', 'c-1', (select id from acme_plan), 'basic'
) ->> 'id')::uuid;

select lives_ok(
  $$select better_supabase.set_field_value(
    '00000000-0000-4000-8000-000000000001', 'contact', 'c-1', (select id from acme_plan), 'pro'
  )$$,
  'setting the same field again does not fail on the key'
);
select is(
  (select e ->> 'text' from jsonb_array_elements(
    better_supabase.get_field_values('00000000-0000-4000-8000-000000000001', 'contact', 'c-1')) e
    where e ->> 'id' = (select id::text from acme_value)),
  'pro',
  'the replaced value reads back under the same row'
);

select is(
  better_supabase.update_field_value((select id from acme_value), 'team') ->> 'id',
  (select id::text from acme_value),
  'update_field_value returns the row id'
);
select is(
  (select e ->> 'text' from jsonb_array_elements(
    better_supabase.get_field_values('00000000-0000-4000-8000-000000000001', 'contact', 'c-1')) e
    where e ->> 'id' = (select id::text from acme_value)),
  'team',
  'the updated value reads back'
);
select throws_ok(
  $$select better_supabase.update_field_value(gen_random_uuid(), 'x')$$,
  'P0002',
  'field value not found',
  'updating an unknown value fails'
);

insert into acme_visit_value
select (better_supabase.set_field_value(
  '00000000-0000-4000-8000-000000000001', 'contact', 'c-1', (select id from acme_visits), '111222333'
) ->> 'id')::uuid;

select throws_ok(
  $$select better_supabase.update_field_value((select id from acme_visit_value), '123456789')$$,
  '22023',
  null,
  'a value the field format refuses is rejected'
);

-- The field's encryption seals an updated value once.
select lives_ok(
  $$select better_supabase.encrypt_field_definition((select id from acme_plan))$$,
  'the admin encrypts the plan field'
);
select lives_ok(
  $$select better_supabase.update_field_value((select id from acme_value), 'enterprise')$$,
  'the admin updates an encrypted value'
);
select is(
  (select e ->> 'text' from jsonb_array_elements(
    better_supabase.get_field_values('00000000-0000-4000-8000-000000000001', 'contact', 'c-1')) e
    where e ->> 'id' = (select id::text from acme_value)),
  'enterprise',
  'the encrypted value reads back as plaintext, so it was sealed once'
);

-- Another organization changes and removes nothing.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);

select throws_ok(
  $$select better_supabase.update_field_value((select id from acme_value), 'stolen')$$,
  'P0002',
  null,
  'a stranger cannot update the value, which answers as missing'
);
select throws_ok(
  $$select better_supabase.delete_field_value((select id from acme_value))$$,
  'P0002',
  null,
  'a stranger cannot delete the value, which answers as missing'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);

select is(
  better_supabase.delete_field_value((select id from acme_value)),
  true,
  'the admin deletes the value'
);
select throws_ok(
  $$select better_supabase.delete_field_value((select id from acme_value))$$,
  'P0002',
  'field value not found',
  'deleting it again fails'
);
reset role;

select is(
  (select count(*)::int from better_supabase.field_values where definition_id = (select id from acme_plan)),
  0,
  'no value is left for the field'
);

-- Batched reads: set-based projection with metadata, excluding sensitive and
-- encrypted definitions for every caller, with legal-entity fallback per
-- record and definition.
reset role;
insert into better_supabase.people (id, tenant_id, name, email, lifecycle) values
  ('00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-000000000001', 'Batch One', 'batch1@acme.test', 'lead'),
  ('00000000-0000-4000-8000-00000000cf02', '00000000-0000-4000-8000-000000000001', 'Batch Two', 'batch2@acme.test', 'lead');

create temporary table batch_defs (name text primary key, id uuid) on commit drop;
create temporary table batch_le (id uuid) on commit drop;
grant all on batch_defs, batch_le to authenticated;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

insert into batch_defs values
  ('tier', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'batch_tier', 'Tier', 'text', false) ->> 'id')::uuid),
  ('alpha', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'batch_alpha', 'Alpha', 'text', false) ->> 'id')::uuid),
  ('secret', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'batch_secret', 'Secret', 'text', true) ->> 'id')::uuid),
  ('enc', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'batch_enc', 'Encrypted', 'text', false) ->> 'id')::uuid),
  ('old', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'person', 'batch_old', 'Legacy', 'text', false) ->> 'id')::uuid),
  ('other', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'deal', 'batch_other', 'Deal only', 'text', false) ->> 'id')::uuid);

select better_supabase.rank_field_definition((select id from batch_defs where name = 'alpha'), 'A');
select better_supabase.rank_field_definition((select id from batch_defs where name = 'tier'), 'B');
select better_supabase.rank_field_definition((select id from batch_defs where name = 'old'), 'C');
select better_supabase.encrypt_field_definition((select id from batch_defs where name = 'enc'));

insert into batch_le
select (better_supabase.create_legal_entity('00000000-0000-4000-8000-000000000001', 'BATCH1', 'Acme Batch') ->> 'id')::uuid;

select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'tier'), 'org-gold');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'alpha'), 'org-a');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'secret'), 'top-secret');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'enc'), 'sealed');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'old'), 'kept');
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'tier'), 'le-platinum', (select id from batch_le));
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf02', (select id from batch_defs where name = 'tier'), 'org-silver');
-- Value linked to a definition whose entity is 'deal', not 'person'.
select better_supabase.set_field_value('00000000-0000-4000-8000-000000000001', 'person', '00000000-0000-4000-8000-00000000cf01', (select id from batch_defs where name = 'other'), 'wrong-entity');
select better_supabase.archive_field_definition((select id from batch_defs where name = 'old'));

-- 15. Empty batch returns {}.
select is(
  better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', '{}'::text[]),
  '{}'::jsonb,
  'empty batch returns an empty object'
);

-- 16. Deduplication, missing record -> [], metadata fields, rank-then-key order.
select is(
  (select jsonb_build_object(
    'keys', (select jsonb_agg(k order by k) from jsonb_object_keys(res) k),
    'b1Keys', (select jsonb_agg(e ->> 'key') from jsonb_array_elements(res -> '00000000-0000-4000-8000-00000000cf01') e),
    'b1First', jsonb_build_object(
      'key', res -> '00000000-0000-4000-8000-00000000cf01' -> 0 ->> 'key',
      'label', res -> '00000000-0000-4000-8000-00000000cf01' -> 0 ->> 'label',
      'type', res -> '00000000-0000-4000-8000-00000000cf01' -> 0 ->> 'type',
      'text', res -> '00000000-0000-4000-8000-00000000cf01' -> 0 ->> 'text',
      'rank', res -> '00000000-0000-4000-8000-00000000cf01' -> 0 ->> 'rank',
      'definitionId', res -> '00000000-0000-4000-8000-00000000cf01' -> 0 ->> 'definitionId'
    ),
    'missing', res -> '00000000-0000-4000-8000-00000000cf99'
  ) from (
    select better_supabase.get_field_values_for_subjects(
      '00000000-0000-4000-8000-000000000001',
      'person',
      array['00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-00000000cf02', '00000000-0000-4000-8000-00000000cf99', '00000000-0000-4000-8000-00000000cf01', null]
    ) as res
  ) q),
  jsonb_build_object(
    'keys', '["00000000-0000-4000-8000-00000000cf01", "00000000-0000-4000-8000-00000000cf02", "00000000-0000-4000-8000-00000000cf99"]'::jsonb,
    'b1Keys', '["batch_alpha", "batch_tier", "batch_old"]'::jsonb,
    'b1First', jsonb_build_object(
      'key', 'batch_alpha',
      'label', 'Alpha',
      'type', 'text',
      'text', 'org-a',
      'rank', 'A',
      'definitionId', (select id::text from batch_defs where name = 'alpha')
    ),
    'missing', '[]'::jsonb
  ),
  'batch read deduplicates ids, fills missing records with [], includes metadata and orders by rank then key'
);

-- 17. Second record in the same batch gets its own rows.
select is(
  (select jsonb_agg(jsonb_build_object('key', e ->> 'key', 'text', e ->> 'text'))
   from jsonb_array_elements(
     better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-00000000cf02']) -> '00000000-0000-4000-8000-00000000cf02'
   ) e),
  '[{"key": "batch_tier", "text": "org-silver"}]'::jsonb,
  'each record in the batch receives its own field values'
);

-- 18. Archived definition values remain readable.
select is(
  (select e ->> 'text' from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01']) -> '00000000-0000-4000-8000-00000000cf01'
  ) e where e ->> 'key' = 'batch_old'),
  'kept',
  'archived definition values stay readable in the batch read'
);

-- 19. Sensitive definitions are excluded for authenticated admin.
select is(
  (select count(*)::int from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01']) -> '00000000-0000-4000-8000-00000000cf01'
  ) e where e ->> 'key' = 'batch_secret'),
  0,
  'sensitive fields are excluded from batch reads even for holders of sensitive permission'
);

-- 20. Encrypted definitions are excluded for authenticated admin.
select is(
  (select count(*)::int from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01']) -> '00000000-0000-4000-8000-00000000cf01'
  ) e where e ->> 'key' = 'batch_enc'),
  0,
  'encrypted fields are excluded from batch reads'
);

-- 21. Sensitive and encrypted definitions are excluded even for service_role.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is(
  (select count(*)::int from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01']) -> '00000000-0000-4000-8000-00000000cf01'
  ) e where e ->> 'key' in ('batch_secret', 'batch_enc')),
  0,
  'sensitive and encrypted fields are excluded from batch reads even for service_role'
);

reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

-- 22. Definitions of another entity are excluded.
select is(
  (select count(*)::int from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01']) -> '00000000-0000-4000-8000-00000000cf01'
  ) e where e ->> 'key' = 'batch_other'),
  0,
  'values whose definition belongs to another entity are excluded'
);

-- 23. Legal-entity override wins per record and definition, with org fallback for other definitions.
select is(
  (select jsonb_object_agg(e ->> 'key', e ->> 'text') from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-00000000cf02'], (select id from batch_le)) -> '00000000-0000-4000-8000-00000000cf01'
  ) e),
  '{"batch_alpha": "org-a", "batch_tier": "le-platinum", "batch_old": "kept"}'::jsonb,
  'legal entity value overrides only the overridden definition on the record'
);

-- 24. Record without an entity override falls back to the organization value in the same batch.
select is(
  (select jsonb_object_agg(e ->> 'key', e ->> 'text') from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-00000000cf02'], (select id from batch_le)) -> '00000000-0000-4000-8000-00000000cf02'
  ) e),
  '{"batch_tier": "org-silver"}'::jsonb,
  'records without an entity override fall back to the organization value'
);

-- 25. Omitting legal_entity returns organization values only.
select is(
  (select e ->> 'text' from jsonb_array_elements(
    better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01']) -> '00000000-0000-4000-8000-00000000cf01'
  ) e where e ->> 'key' = 'batch_tier'),
  'org-gold',
  'omitting legal_entity reads the organization value'
);

-- 26. Exact 200 distinct ids (with duplicates) succeeds.
select is(
  (select count(*)::int from jsonb_object_keys(
    better_supabase.get_field_values_for_subjects(
      '00000000-0000-4000-8000-000000000001',
      'person',
      (select array_agg('r-' || i::text) from generate_series(1, 200) i) || array['r-1', 'r-2']
    )
  )),
  200,
  '200 distinct ids with duplicates succeeds'
);

-- 27. 201 distinct ids is rejected explicitly.
select throws_ok(
  $$select better_supabase.get_field_values_for_subjects(
    '00000000-0000-4000-8000-000000000001',
    'person',
    (select array_agg('r-' || i::text) from generate_series(1, 201) i)
  )$$,
  '22023',
  'at most 200 distinct subject ids per batch',
  'more than 200 distinct ids is rejected instead of truncated'
);

-- 28. Tenant isolation: another org gets [] for Acme records.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000002"}}',
  true
);

select is(
  better_supabase.get_field_values_for_subjects('00000000-0000-4000-8000-000000000001', 'person', array['00000000-0000-4000-8000-00000000cf01', '00000000-0000-4000-8000-00000000cf02']),
  '{"00000000-0000-4000-8000-00000000cf01": [], "00000000-0000-4000-8000-00000000cf02": []}'::jsonb,
  'another organization sees empty lists for Acme records'
);

-- 29. Subject read logging runs once per distinct nonempty record on logged types.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
insert into batch_defs values
  ('cust_note', (better_supabase.upsert_field_definition('00000000-0000-4000-8000-000000000001', 'customer', 'batch_cust_note', 'Note', 'text', false) ->> 'id')::uuid);
select better_supabase.set_field_value(
  '00000000-0000-4000-8000-000000000001', 'customer', '00000000-0000-4000-8000-00000000a001', (select id from batch_defs where name = 'cust_note'), 'vip'
);
select better_supabase.get_field_values_for_subjects(
  '00000000-0000-4000-8000-000000000001',
  'customer',
  array['00000000-0000-4000-8000-00000000a001', '00000000-0000-4000-8000-00000000a001', '00000000-0000-4000-8000-00000000cf99']
);

reset role;
select is(
  (select array_agg(record_id order by record_id)
   from better_supabase.audit_events
   where event_type = 'subject.accessed'
     and metadata ->> 'function' = 'get_field_values_for_subjects'
     and actor_id = '00000000-0000-4000-8000-0000000000a1'),
  array['00000000-0000-4000-8000-00000000a001'],
  'batch read logs subject.accessed once per distinct nonempty record and skips empty ones'
);

select * from finish();
rollback;
