-- Cancelling an organization deletion lifts only the disable its own request
-- wrote: a suspension written during the grace period stays.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(3);

insert into large_app.organizations (id, name, slug)
values ('00000000-0000-4000-8000-00000000d001', 'Suspended', 'suspended-d001'),
  ('00000000-0000-4000-8000-00000000d002', 'Cancelled', 'cancelled-d002');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select better_supabase.request_organization_deletion('00000000-0000-4000-8000-00000000d001');
select better_supabase.request_organization_deletion('00000000-0000-4000-8000-00000000d002');

update large_app.organizations set disabled_at = now() + interval '1 second'
where id = '00000000-0000-4000-8000-00000000d001';

select better_supabase.cancel_organization_deletion('00000000-0000-4000-8000-00000000d001');
select better_supabase.cancel_organization_deletion('00000000-0000-4000-8000-00000000d002');

select extensions.ok(
  (select disabled_at is not null from large_app.organizations where id = '00000000-0000-4000-8000-00000000d001'),
  'a suspension written during the grace period survives the cancel'
);
select extensions.ok(
  (select disabled_at is null from large_app.organizations where id = '00000000-0000-4000-8000-00000000d002'),
  'the cancel lifts the disable its own request wrote'
);
select extensions.ok(
  (select disabled_at is not null from better_supabase.organization_deletions where tenant_id = '00000000-0000-4000-8000-00000000d002'),
  'the request keeps the value it wrote'
);

select * from extensions.finish();
rollback;
