-- The pipeline, pipeline_stage, deal and activity import targets write through
-- the pipelines, deals and activities functions. A re-import (subject_id set)
-- updates the record it wrote before, a won deal lands on a won stage, and an
-- item can't name another organization's records. Acme is …0001, Globex is
-- …0002. Run with `supabase test db`.
begin;
select plan(14);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

create temporary table ids (name text primary key, id text) on commit drop;

insert into ids
select 'pipeline', better_supabase.import_pipeline(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('name', 'Imported sales', 'key', 'imported_sales')), null) ->> 'subjectId';

select is(
  (select key from better_supabase.pipelines where id = (select id from ids where name = 'pipeline')::uuid),
  'imported_sales', 'a pipeline is written with its key'
);

select better_supabase.import_pipeline(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('name', 'Imported pipeline', 'key', 'imported_sales')),
  (select id from ids where name = 'pipeline'));
select is(
  (select count(*)::int from better_supabase.pipelines
   where tenant_id = '00000000-0000-4000-8000-000000000001' and key = 'imported_sales'),
  1, 'a re-imported pipeline is updated, not duplicated'
);
select is(
  (select name from better_supabase.pipelines where id = (select id from ids where name = 'pipeline')::uuid),
  'Imported pipeline', 'the re-import renames it'
);

insert into ids
select 'stage', better_supabase.import_pipeline_stage(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('name', 'Discovery call'),
  'resolved', jsonb_build_object('pipeline', (select id from ids where name = 'pipeline'))), null) ->> 'subjectId';

select is(
  (select outcome from better_supabase.pipeline_stages where id = (select id from ids where name = 'stage')::uuid),
  'open', 'a stage without a category is an open stage'
);
select ok(
  not exists (
    select 1 from better_supabase.pipeline_stages o
    join better_supabase.pipeline_stages c on c.pipeline_id = o.pipeline_id and c.outcome <> 'open'
    where o.pipeline_id = (select id from ids where name = 'pipeline')::uuid
      and o.outcome = 'open' and c.rank < o.rank),
  'won and lost stages stay after the open stages'
);

select throws_ok(
  format($$select better_supabase.import_pipeline_stage(gen_random_uuid(), jsonb_build_object(
    'tenant', '00000000-0000-4000-8000-000000000002',
    'data', jsonb_build_object('name', 'Planted'),
    'resolved', jsonb_build_object('pipeline', %L)), null)$$,
    (select id from ids where name = 'pipeline')),
  '22023', null, 'a stage can''t be added to another organization''s pipeline'
);

insert into ids
select 'person', better_supabase.upsert_person('00000000-0000-4000-8000-000000000001', null, '{"name": "Imported buyer"}') ->> 'id';
insert into ids
select 'globex_person', better_supabase.upsert_person('00000000-0000-4000-8000-000000000002', null, '{"name": "Globex buyer"}') ->> 'id';

insert into ids
select 'deal', better_supabase.import_deal(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('name', 'Imported deal', 'amount', 120000, 'currency', 'EUR', 'closeOn', '2026-12-31'),
  'resolved', jsonb_build_object(
    'pipeline', (select id from ids where name = 'pipeline'),
    'stage', (select id from ids where name = 'stage'),
    'person', (select id from ids where name = 'person'))), null) ->> 'subjectId';

select is(
  (select stage_id::text from better_supabase.deals where id = (select id from ids where name = 'deal')::uuid),
  (select id from ids where name = 'stage'), 'a deal lands on the stage it names'
);
select ok(
  exists (select 1 from better_supabase.deal_contacts
    where deal_id = (select id from ids where name = 'deal')::uuid and contact_id = (select id from ids where name = 'person')),
  'the person becomes a contact of the deal'
);

select better_supabase.import_deal(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('name', 'Imported deal', 'closeOn', '2026-12-31', 'status', 'won'),
  'resolved', jsonb_build_object('pipeline', (select id from ids where name = 'pipeline'))),
  (select id from ids where name = 'deal'));
select is(
  (select outcome::text from better_supabase.deals where id = (select id from ids where name = 'deal')::uuid),
  'won', 'a re-import with status won closes the deal on a won stage'
);
select is(
  (select count(*)::int from better_supabase.deals where tenant_id = '00000000-0000-4000-8000-000000000001' and name = 'Imported deal'),
  1, 'the re-imported deal is not duplicated'
);

select throws_ok(
  format($$select better_supabase.import_deal(gen_random_uuid(), jsonb_build_object(
    'tenant', '00000000-0000-4000-8000-000000000001',
    'data', jsonb_build_object('name', 'Planted deal', 'closeOn', '2026-12-31'),
    'resolved', jsonb_build_object('person', %L)), null)$$,
    (select id from ids where name = 'globex_person')),
  '22023', null, 'a deal can''t name another organization''s person'
);

insert into ids
select 'activity', better_supabase.import_activity(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('type', 'call', 'title', 'Intro call', 'doneAt', '2026-03-05T10:00:00Z'),
  'resolved', jsonb_build_object('deal', (select id from ids where name = 'deal'))), null) ->> 'subjectId';

select ok(
  exists (select 1 from better_supabase.activity_subjects
    where activity_id = (select id from ids where name = 'activity')::uuid
      and subject_type = 'deal' and subject_id = (select id from ids where name = 'deal')),
  'an activity is logged on the deal it names'
);

select better_supabase.import_activity(gen_random_uuid(), jsonb_build_object(
  'tenant', '00000000-0000-4000-8000-000000000001',
  'data', jsonb_build_object('type', 'call', 'title', 'Intro call, rescheduled'),
  'resolved', jsonb_build_object('deal', (select id from ids where name = 'deal'))),
  (select id from ids where name = 'activity'));
select is(
  (select title from better_supabase.activities where id = (select id from ids where name = 'activity')::uuid),
  'Intro call, rescheduled', 'a re-imported activity is updated'
);
select is(
  (select count(*)::int from better_supabase.activity_subjects
   where subject_type = 'deal' and subject_id = (select id from ids where name = 'deal')),
  1, 'and not logged twice'
);

select * from finish();
rollback;
