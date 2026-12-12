-- ==== schema supabase/schemas/900_better_supabase_app_tables.sql
-- better-supabase module: app-tables
-- @bsb-tables
-- @bsb-hash sha256:a4da23a37b904c5da66ff586c3b024c395e56502182d3d5f56671b6a7e2a6a82
-- The tables the app owns, from `appTables`, in public.
-- Managed by `better-supabase upgrade`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `appTables` in better-supabase.config.ts.

-- Translatable columns: one text per locale in a jsonb object (ADR 1381).
create or replace function public.bsb_valid_translations(value jsonb, locales text[] default null)
returns boolean
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
    when value is null then true
    when jsonb_typeof(value) <> 'object' then false
    else not exists (
      select 1 from jsonb_each(value) e
      where jsonb_typeof(e.value) <> 'string'
        or e.key !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$'
        or (locales is not null and not exists (select 1 from unnest(locales) l where lower(l) = lower(e.key)))
    )
  end
$$;
revoke execute on function public.bsb_valid_translations(jsonb, text[]) from public, anon;
grant execute on function public.bsb_valid_translations(jsonb, text[]) to authenticated, service_role;

-- Every locale's text, joined in locale order, for the search column.
create or replace function public.bsb_translations_text(value jsonb)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case when jsonb_typeof(value) = 'object'
    then coalesce((select string_agg(e.value, ' ' order by e.key) from jsonb_each_text(value) e), '')
    else ''
  end
$$;
revoke execute on function public.bsb_translations_text(jsonb) from public, anon;
grant execute on function public.bsb_translations_text(jsonb) to authenticated, service_role;

-- The caller's locale: the bsb.locale setting when a transaction sets it,
-- otherwise the first tag of the Accept-Language header PostgREST passes.
create or replace function public.bsb_request_locale()
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    nullif(btrim(current_setting('bsb.locale', true)), ''),
    nullif(btrim(split_part(split_part(coalesce(nullif(current_setting('request.headers', true), '')::jsonb ->> 'accept-language', ''), ',', 1), ';', 1)), '')
  )
$$;
revoke execute on function public.bsb_request_locale() from public, anon;
grant execute on function public.bsb_request_locale() to authenticated, service_role;

-- The text for a locale: the tag, then its parents (nl-BE, nl), then the
-- fallback locale and its parents. A blank text counts as missing. The locale
-- is the caller's when it is null. Null when no locale of the chain has text.
create or replace function public.bsb_translate(value jsonb, locale text default null, fallback text default null)
returns text
language sql
stable
set search_path = ''
as $$
  with tags(pos, tag) as (
    select 1, coalesce(bsb_translate.locale, public.bsb_request_locale())
    union all
    select 2, bsb_translate.fallback
  ), chain(rank, tag) as (
    select t.pos * 100 + p.n,
      array_to_string((string_to_array(t.tag, '-'))[1:cardinality(string_to_array(t.tag, '-')) - p.n + 1], '-')
    from tags t
    cross join lateral generate_series(1, coalesce(cardinality(string_to_array(t.tag, '-')), 0)) p(n)
    where t.tag is not null
  )
  select e.value
  from chain c
  join jsonb_each_text(case when jsonb_typeof(bsb_translate.value) = 'object' then bsb_translate.value else '{}'::jsonb end) e
    on lower(e.key) = lower(c.tag)
  where btrim(e.value) <> ''
  order by c.rank
  limit 1
$$;
revoke execute on function public.bsb_translate(jsonb, text, text) from public, anon;
grant execute on function public.bsb_translate(jsonb, text, text) to authenticated, service_role;

create table if not exists "public"."products" (
  id uuid primary key default gen_random_uuid(),
  "organization_id" uuid not null references "better_supabase"."organizations" ("id") on delete cascade,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table "public"."products" add column if not exists "sku" text not null;
alter table "public"."products" add column if not exists "name" jsonb default '{}';
alter table "public"."products" add column if not exists "notes" jsonb;

alter table "public"."products" enable row level security;
revoke all on "public"."products" from public, anon, authenticated;
grant select, insert, update, delete on "public"."products" to authenticated;
grant all on "public"."products" to service_role;
create policy products_select on "public"."products"
  for select to authenticated
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));
create policy products_insert on "public"."products"
  for insert to authenticated
  with check (("organization_id" = any(array(select better_supabase.member_organization_ids()))) and (select better_supabase.actor_may_write()));
create policy products_update on "public"."products"
  for update to authenticated
  using (("organization_id" = any(array(select better_supabase.member_organization_ids()))) and (select better_supabase.actor_may_write()))
  with check (("organization_id" = any(array(select better_supabase.member_organization_ids()))) and (select better_supabase.actor_may_write()));
create policy products_delete on "public"."products"
  for delete to authenticated
  using (("organization_id" = any(array(select better_supabase.member_organization_ids()))) and (select better_supabase.actor_may_write()));
create policy bsb_tenant_scope_select on "public"."products" as restrictive
  for select to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "public"."products" as restrictive
  for insert to public
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "public"."products" as restrictive
  for update to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "public"."products" as restrictive
  for delete to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));
alter table "public"."products" add constraint "products_name_check" check (public.bsb_valid_translations("name", array['en', 'nl-BE']::text[]));
alter table "public"."products" add constraint "products_notes_check" check (public.bsb_valid_translations("notes"));
create index if not exists "products_organization_id_idx" on "public"."products" ("organization_id");
alter table "public"."products" add column if not exists search_tsv tsvector generated always as (to_tsvector('simple'::regconfig, coalesce("sku", '') || ' ' || coalesce(public.bsb_translations_text("name"), '') || ' ' || coalesce(public.bsb_translations_text("notes"), ''))) stored;
create index if not exists "products_search_tsv_idx" on "public"."products" using gin (search_tsv);
create trigger "bsb_updated_at" before update on "public"."products"
  for each row execute function better_supabase.set_updated_at();
create view "public"."products_view" with (security_invoker = true) as
select t.*,
  public.bsb_translate(t."name", null, 'en') as "name_localized",
  public.bsb_translate(t."notes", null, 'en') as "notes_localized"
from "public"."products" t
  ;
revoke all on "public"."products_view" from public, anon, authenticated;
grant select on "public"."products_view" to authenticated;
grant select on "public"."products_view" to service_role;
comment on view "public"."products_view" is 'The rollups and lookups of public.products, read with the caller''s row level security.';

-- ==== test supabase/tests/900_better_supabase_app_tables.test.sql
-- better-supabase module: app-tables
-- @bsb-block-test app-tables
-- @bsb-hash sha256:c980b13180d6a0da29ad971a3dfa3b7621503384f9d4f93f720e8a47d3963227
-- Managed by `better-supabase upgrade`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `appTables` in better-supabase.config.ts.

begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(14);

select extensions.has_table('public', 'products', 'public.products exists');
select extensions.ok((select c.relrowsecurity from pg_catalog.pg_class c where c.oid = '"public"."products"'::regclass), 'public.products has row level security on');
select extensions.policies_are('public', 'products', array['products_select', 'products_insert', 'products_update', 'products_delete', 'bsb_tenant_scope_select', 'bsb_tenant_scope_insert', 'bsb_tenant_scope_update', 'bsb_tenant_scope_delete'], 'public.products has the policies for its scope');
select extensions.col_has_check('public'::name, 'products'::name, 'name'::name, 'public.products.name has its check');
select extensions.col_has_check('public'::name, 'products'::name, 'notes'::name, 'public.products.notes has its check');
select extensions.table_privs_are('public', 'products', 'anon', array[]::text[], 'anon has no privileges on public.products');
select extensions.table_privs_are('public', 'products', 'authenticated', array['DELETE', 'INSERT', 'SELECT', 'UPDATE'], 'authenticated has the privileges for its scope on public.products');
select extensions.has_view('public', 'products_view', 'public.products_view exists');
select extensions.ok((select coalesce('security_invoker=true' = any(c.reloptions), false) from pg_catalog.pg_class c where c.oid = '"public"."products_view"'::regclass), 'public.products_view runs with the caller''s row level security');
select extensions.table_privs_are('public', 'products_view', 'anon', array[]::text[], 'anon has no privileges on public.products_view');
select extensions.table_privs_are('public', 'products_view', 'authenticated', array['SELECT'], 'authenticated only reads public.products_view');

with o as (
  insert into "better_supabase"."organizations" ("name", "slug")
  values ('bsb-app-tables-test', 'bsb-app-tables-' || substr(md5(random()::text), 1, 8))
  returning "id" as id
)
insert into "public"."products" ("organization_id", "sku") select o.id, repeat('x', 1) from o;

-- An app's own permissive policy can't widen the tenant scope.
create policy bsb_test_app_widens on "public"."products"
  for all to authenticated
  using (true)
  with check (true);

select set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated')::text, true);
set local role authenticated;
select extensions.is((select count(*)::integer from "public"."products"), 0, 'a signed-in user does not read a row of public.products outside their scope even through an app policy using (true)');
select extensions.throws_ok($$insert into "public"."products" ("organization_id") values (gen_random_uuid())$$, '42501', null, 'a signed-in user cannot insert a row of public.products outside their scope even through an app policy using (true)');
select extensions.is((select count(*)::integer from "public"."products_view"), 0, 'a stranger sees no rows of public.products_view');
reset role;

select * from extensions.finish();
rollback;
