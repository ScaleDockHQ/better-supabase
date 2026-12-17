-- A submission to a lead form (options.leads.contact in the example config)
-- becomes a person with lifecycle lead, its company, a deal and a timeline
-- note. A second submission with the same email updates that person instead
-- of adding one, keeps the first source and records the new one. Run with
-- `supabase test db`.
begin;
select plan(13);

create function pg_temp.n(t text) returns integer language sql security definer as $$
  select count(*)::integer from better_supabase.outbox_events where type = t
$$;

select set_config(
  'request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","app_metadata":{"tenant_id":"00000000-0000-4000-8000-000000000001"}}',
  true
);
set local role authenticated;

create temporary table ids (name text primary key, id uuid) on commit drop;
insert into ids values ('form', (better_supabase.create_form(
  '00000000-0000-4000-8000-000000000001', 'contact', 'Contact us') ->> 'id')::uuid);
select better_supabase.publish_form_version(
  (select id from ids where name = 'form'),
  '{"steps": [{"key": "main", "title": "Main", "fields": [
    {"key": "name", "label": "Name", "type": "text"},
    {"key": "email", "label": "Email", "type": "text"},
    {"key": "phone", "label": "Phone", "type": "text"},
    {"key": "company", "label": "Company", "type": "text"},
    {"key": "message", "label": "Message", "type": "text"}
  ]}]}'::jsonb
);
select better_supabase.update_form((select id from ids where name = 'form'), null, null, 'open');

insert into ids values ('first', (better_supabase.submit_form((select id from ids where name = 'form'),
  '{"name": "Lead Tester", "email": "Lead.Tester@Initech.example", "phone": "06 12345678", "company": "Initech Leads", "message": "Call me"}'::jsonb) ->> 'id')::uuid);

reset role;
insert into ids select 'person', subject_id::uuid from better_supabase.form_submissions where id = (select id from ids where name = 'first');

select is(
  (select subject_type from better_supabase.form_submissions where id = (select id from ids where name = 'first')),
  'person', 'the submission links to the person it became'
);
select is(
  (select lifecycle::text from better_supabase.people where id = (select id from ids where name = 'person')),
  'lead', 'the person is a lead'
);
select is(
  (select email from better_supabase.people where id = (select id from ids where name = 'person')),
  'lead.tester@initech.example', 'the email is stored in lowercase'
);
select ok(
  (select phone from better_supabase.people where id = (select id from ids where name = 'person')) like '+31%',
  'the phone number is normalized with the configured region'
);
select ok(
  exists (select 1 from better_supabase.company_people l
    join better_supabase.companies c on c.id = l.company_id
    where l.person_id = (select id from ids where name = 'person') and c.name = 'Initech Leads'),
  'the person works at the company the form names'
);
select is(
  (select count(*)::int from better_supabase.deal_contacts
   where contact_type = 'person' and contact_id = (select id from ids where name = 'person')::text),
  1, 'a deal is opened with the person as its contact'
);

-- The second visit came from a newsletter, through the internal save that
-- submit_public_form calls with the attribution it cleaned.
insert into ids values ('second', (better_supabase.form_submission_save((select id from ids where name = 'form'),
  '{"name": "L. Tester", "email": "lead.tester@initech.example", "message": "Still interested"}'::jsonb,
  null, null, null, 'public', false, null, '{"utmSource": "newsletter"}'::jsonb) ->> 'id')::uuid);

select is(
  (select subject_id from better_supabase.form_submissions where id = (select id from ids where name = 'second')),
  (select id from ids where name = 'person')::text, 'the same email matches the same person'
);
select is(
  (select count(*)::int from better_supabase.people
   where tenant_id = '00000000-0000-4000-8000-000000000001' and email = 'lead.tester@initech.example'),
  1, 'no second person is added'
);
select is(
  (select metadata -> 'lastLeadSource' ->> 'utmSource' from better_supabase.people where id = (select id from ids where name = 'person')),
  'newsletter', 'the latest source carries the UTM parameters'
);
select is(
  (select metadata -> 'leadSource' ->> 'submissionId' from better_supabase.people where id = (select id from ids where name = 'person')),
  (select id from ids where name = 'first')::text, 'the first source is kept'
);
select is(
  (select count(*)::int from better_supabase.deal_contacts
   where contact_type = 'person' and contact_id = (select id from ids where name = 'person')::text),
  1, 'the open deal is kept instead of a second one'
);
select is(
  (select count(*)::int from better_supabase.activity_subjects
   where subject_type = 'person' and subject_id = (select id from ids where name = 'person')::text),
  2, 'each submission adds a note to the person''s timeline'
);
select is(pg_temp.n('form_submission.converted'), 2, 'each conversion records form_submission.converted');

select * from finish();
rollback;
