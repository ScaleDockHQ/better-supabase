-- The policy that blocks.subjects.options.reads.gate puts on an audited
-- record's table (packages/better-supabase/src/sql/modules/subjects-reads.ts),
-- checked on a probe table: a plain select is refused for authenticated and
-- anon, and not for the table owner. The generated subject_read function is
-- covered by the unit tests until the fixture config turns the gate on.
begin;
select plan(4);

create table public.bsb_gate_probe (id uuid primary key default gen_random_uuid(), name text);
insert into public.bsb_gate_probe (name) values ('client');
grant select on public.bsb_gate_probe to anon, authenticated;
alter table public.bsb_gate_probe enable row level security;
create policy open_read on public.bsb_gate_probe for select to anon, authenticated using (true);

select is((select count(*)::int from public.bsb_gate_probe), 1, 'the owner reads the row');

create policy bsb_read_gate on public.bsb_gate_probe as restrictive for select to anon, authenticated using (false);

select is((select count(*)::int from public.bsb_gate_probe), 1, 'the owner still reads the row behind the gate');

set local role authenticated;
select is((select count(*)::int from public.bsb_gate_probe), 0, 'an authenticated select returns no row behind the gate');

set local role anon;
select is((select count(*)::int from public.bsb_gate_probe), 0, 'an anon select returns no row behind the gate');

select * from finish();
rollback;
