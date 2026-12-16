-- The exporter describes the files of a running export from the catalog: the
-- columns it exports, their types, the primary key and the references to other
-- exported tables. Only the service role reads it.
begin;
select plan(9);

insert into better_supabase.data_exports (id, subject, tenant_id, status) values
  ('00000000-0000-4000-8000-0000000e7001', 'organization', '00000000-0000-4000-8000-000000000001', 'running'),
  ('00000000-0000-4000-8000-0000000e7002', 'organization', '00000000-0000-4000-8000-000000000002', 'ready');

select function_privs_are(
  'better_supabase', 'data_export_columns', array['uuid'], 'authenticated', array[]::text[],
  'a signed-in user cannot describe an export'
);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

create temporary table described on commit drop as
select x.value ->> 'name' as name, x.value as entry
from jsonb_array_elements(better_supabase.data_export_columns('00000000-0000-4000-8000-0000000e7001')) x;

select is(
  (select array_agg(d.name order by d.name) from described d),
  (select array_agg(t.name order by t.name) from better_supabase.data_lifecycle_tables() t
   where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null),
  'it describes every table the export reads'
);
select is(
  (select c.value from described d, jsonb_array_elements(d.entry -> 'columns') c
   where d.name = 'better_supabase.tags' and c.value ->> 'name' = 'id'),
  '{"name": "id", "type": "uuid", "values": null, "nullable": false}'::jsonb,
  'a column has its type and whether it can be null'
);
select is(
  (select d.entry -> 'keyColumns' from described d where d.name = 'better_supabase.tags'),
  '["id"]'::jsonb,
  'a table has its primary key'
);
select is_empty(
  $$select d.name, r.value from described d, jsonb_array_elements(d.entry -> 'references') r
    where r.value ->> 'table' not in (select name from described)
      or jsonb_array_length(r.value -> 'columns') <> jsonb_array_length(r.value -> 'targetColumns')$$,
  'a reference points at an exported table with as many columns on both sides'
);
select isnt_empty(
  $$select 1 from described d, jsonb_array_elements(d.entry -> 'references') r$$,
  'references between exported tables are listed'
);
select is_empty(
  $$select d.name, c.value ->> 'name' from described d
    join better_supabase.data_lifecycle_tables() t on t.name = d.name and t.subject = 'organization'
    cross join jsonb_array_elements(d.entry -> 'columns') c
    where c.value ->> 'name' = any (t.omit)$$,
  'a column the export leaves out is not described'
);
select throws_ok(
  $$select better_supabase.data_export_columns('00000000-0000-4000-8000-0000000e7002')$$,
  'P0002', null, 'a finished export is not described'
);

select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select throws_ok(
  $$select better_supabase.data_export_columns('00000000-0000-4000-8000-0000000e7001')$$,
  '42501', null, 'a caller without the service role is refused'
);

select * from finish();
rollback;
