-- The audience of a knowledge collection against the seed. Acme (…001) has an
-- internal, a customer, a restricted customer and a disabled customer
-- collection plus a document without one; Globex (…002) has a customer
-- collection of its own. A search reads only the audiences it names, for a
-- member under RLS and for the service role, and reads nothing without one.
-- Run with `supabase test db`.
begin;
select plan(17);

insert into better_supabase.knowledge_collections (id, tenant_id, name, visibility, audience) values
  ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-000000000001', 'Handbook', 'automatic', 'internal'),
  ('00000000-0000-4000-8000-0000000000c2', '00000000-0000-4000-8000-000000000001', 'Help centre', 'automatic', 'customer'),
  ('00000000-0000-4000-8000-0000000000c3', '00000000-0000-4000-8000-000000000001', 'Partner notes', 'restricted', 'customer'),
  ('00000000-0000-4000-8000-0000000000c4', '00000000-0000-4000-8000-000000000001', 'Old help', 'disabled', 'customer'),
  ('00000000-0000-4000-8000-0000000000c5', '00000000-0000-4000-8000-000000000002', 'Globex help', 'automatic', 'customer');

insert into better_supabase.knowledge_documents (id, tenant_id, scope, title, status, collection_id) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-000000000001', 'organization', 'Internal', 'ready', '00000000-0000-4000-8000-0000000000c1'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-000000000001', 'organization', 'Customer', 'ready', '00000000-0000-4000-8000-0000000000c2'),
  ('00000000-0000-4000-8000-0000000000d3', '00000000-0000-4000-8000-000000000001', 'organization', 'Restricted', 'ready', '00000000-0000-4000-8000-0000000000c3'),
  ('00000000-0000-4000-8000-0000000000d4', '00000000-0000-4000-8000-000000000001', 'organization', 'Disabled', 'ready', '00000000-0000-4000-8000-0000000000c4'),
  ('00000000-0000-4000-8000-0000000000d5', '00000000-0000-4000-8000-000000000002', 'organization', 'Globex', 'ready', '00000000-0000-4000-8000-0000000000c5'),
  ('00000000-0000-4000-8000-0000000000d6', '00000000-0000-4000-8000-000000000001', 'organization', 'Loose', 'ready', null);

insert into better_supabase.knowledge_chunks (document_id, idx, content)
select d.id, 0, 'refunds are paid in five days' from better_supabase.knowledge_documents d
where d.id::text like '00000000-0000-4000-8000-0000000000d%';

-- The titles a search for "refunds" returns, in order of title.
create function pg_temp.titles(tenant uuid, audiences text[], collections uuid[] default null)
returns text language sql as $$
  select coalesce(string_agg(hit ->> 'title', ',' order by hit ->> 'title'), '')
  from jsonb_array_elements(better_supabase.knowledge_search(
    titles.tenant, null, 'refunds', null, 20, null, titles.collections, false,
    audiences => titles.audiences)) hit
$$;

-- A member of Acme, under RLS.
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select throws_ok(
  $$select better_supabase.knowledge_search('00000000-0000-4000-8000-000000000001', null, 'refunds')$$,
  '22023', 'a knowledge search names the audiences it answers for',
  'a search without an audience reads nothing'
);
select throws_ok(
  $$select better_supabase.knowledge_search('00000000-0000-4000-8000-000000000001', null, 'refunds', audiences => '{}')$$,
  '22023', 'a knowledge search names the audiences it answers for',
  'an empty audience list reads nothing'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{internal}'),
  'Internal,Loose',
  'internal reads the internal collection and documents without a collection'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{customer}'),
  'Customer',
  'customer reads the customer collection; RLS hides the restricted one and disabled is never searched'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{internal,customer}'),
  'Customer,Internal,Loose',
  'two audiences read both'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{customer}', '{00000000-0000-4000-8000-0000000000c1}'),
  '',
  'naming a collection does not read past its audience'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{partner}'),
  '',
  'an audience no collection has reads nothing'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000002', '{customer}'),
  '',
  'a member of Acme reads nothing of Globex'
);
select throws_ok(
  $$select better_supabase.update_knowledge_collection('00000000-0000-4000-8000-0000000000c1', '{"audience":"customer"}')$$,
  'P0002', null,
  'a member does not change the audience of a collection'
);

-- The owner of Acme changes audiences.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

select is(
  better_supabase.create_knowledge_collection(
    '00000000-0000-4000-8000-000000000001', 'Partners', audience => 'partner') ->> 'audience',
  'partner',
  'a collection is created with an audience'
);
select is(
  better_supabase.create_knowledge_collection('00000000-0000-4000-8000-000000000001', 'Plain') ->> 'audience',
  'internal',
  'a collection is internal unless it says otherwise'
);
select throws_ok(
  $$select better_supabase.create_knowledge_collection('00000000-0000-4000-8000-000000000001', 'Bad', audience => 'All Customers')$$,
  '22023', null,
  'an audience is a lowercase slug'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{customer}'),
  'Customer,Restricted',
  'an admin reads the restricted collection of the audience too'
);

-- The service role skips RLS and keeps the audience filter.
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select throws_ok(
  $$select better_supabase.knowledge_search('00000000-0000-4000-8000-000000000001', null, 'refunds')$$,
  '22023', 'a knowledge search names the audiences it answers for',
  'the service role names an audience too'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{customer}'),
  'Customer,Restricted',
  'the service role reads the customer collections of one tenant, and no internal or disabled one'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000001', '{internal}'),
  'Internal,Loose',
  'the service role reads internal only when it names internal'
);
select is(
  pg_temp.titles('00000000-0000-4000-8000-000000000002', '{customer}'),
  'Globex',
  'the service role reads another tenant only by naming it'
);

select * from finish();
rollback;
