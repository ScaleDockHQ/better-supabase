-- ==== alone: schema supabase/schemas/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block advisories@1 managed
-- @bsb-hash sha256:6e134870a373860e2611067f10cfd46ecd69a88a4c4601cb933d4914bfa39769
-- Security advisories for a software vendor: products and versions with CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV catalog on a schedule, OpenVEX statements per version, and CSAF 2.0 advisories with a /.well-known/csaf handler, linked to incidents and risks through relations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Security advisories for a software vendor: products and versions with their
-- CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV
-- catalog, OpenVEX statements per version and CSAF 2.0 advisories.

create table "better_supabase"."advisory_products" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- Names the product in OpenVEX and CSAF documents.
  "key" text not null constraint bsb_advisory_products_key_check check ("key" ~ '^[a-z0-9][a-z0-9._-]{0,62}$'),
  "name" text not null constraint bsb_advisory_products_name_check check (length("name") >= 1 and length("name") <= 200),
  "vendor" text constraint bsb_advisory_products_vendor_check check ("vendor" is null or length("vendor") <= 200),
  "description" text constraint bsb_advisory_products_description_check check ("description" is null or length("description") <= 5000),
  -- The OpenVEX document version: one more each time a statement changes.
  "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check check ("vex_version" >= 0),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisory_products_key_idx" on "better_supabase"."advisory_products" ("tenant_id", "key");
alter table "better_supabase"."advisory_products" enable row level security;
revoke all on "better_supabase"."advisory_products" from public, anon, authenticated;
grant select on "better_supabase"."advisory_products" to authenticated;
grant all on "better_supabase"."advisory_products" to service_role;
create policy bsb_advisory_products_read on "better_supabase"."advisory_products"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_product_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  "version" text not null constraint bsb_advisory_product_versions_version_check check (length("version") >= 1 and length("version") <= 100),
  "released_at" timestamptz,
  "end_of_support_at" timestamptz,
  -- The BOM the components came from: its serial (a CycloneDX urn:uuid or
  -- an SPDX id) and its format version.
  "sbom_serial" text,
  "sbom_spec" text,
  "sbom_component_count" integer not null default 0,
  "sbom_imported_at" timestamptz,
  "created_at" timestamptz not null default now()
);
create unique index "advisory_product_versions_product_idx" on "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version");
alter table "better_supabase"."advisory_product_versions" enable row level security;
revoke all on "better_supabase"."advisory_product_versions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_product_versions" to authenticated;
grant all on "better_supabase"."advisory_product_versions" to service_role;
create policy bsb_advisory_product_versions_read on "better_supabase"."advisory_product_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."sbom_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "version_id" uuid not null,
  "bom_ref" text,
  "component_type" text not null default 'library',
  "name" text not null constraint bsb_sbom_components_name_check check (length("name") >= 1 and length("name") <= 500),
  "component_version" text,
  "purl" text,
  -- The purl without version, qualifiers and subpath, which vulnerabilities match on.
  "package_purl" text,
  "cpe" text,
  "supplier" text,
  "licenses" text[] not null default '{}',
  "hashes" jsonb not null default '[]'
);
create index "sbom_components_version_idx" on "better_supabase"."sbom_components" ("tenant_id", "version_id");
create index "sbom_components_package_idx" on "better_supabase"."sbom_components" ("tenant_id", "package_purl") where "package_purl" is not null;
alter table "better_supabase"."sbom_components" enable row level security;
revoke all on "better_supabase"."sbom_components" from public, anon, authenticated;
grant select on "better_supabase"."sbom_components" to authenticated;
grant all on "better_supabase"."sbom_components" to service_role;
create policy bsb_sbom_components_read on "better_supabase"."sbom_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vulnerabilities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "vuln_id" text not null constraint bsb_vulnerabilities_vuln_id_check check ("vuln_id" ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$'),
  "aliases" text[] not null default '{}',
  "summary" text constraint bsb_vulnerabilities_summary_check check ("summary" is null or length("summary") <= 1000),
  "details" text constraint bsb_vulnerabilities_details_check check ("details" is null or length("details") <= 20000),
  "cvss_vector" text constraint bsb_vulnerabilities_cvss_vector_check check ("cvss_vector" is null or length("cvss_vector") <= 300),
  "cvss_version" text constraint bsb_vulnerabilities_cvss_version_check check ("cvss_version" is null or "cvss_version" in ('3.0', '3.1', '4.0')),
  "cvss_score" numeric(3, 1) constraint bsb_vulnerabilities_cvss_score_check check ("cvss_score" is null or "cvss_score" >= 0 and "cvss_score" <= 10),
  "severity" text constraint bsb_vulnerabilities_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "epss_score" numeric(6, 5) constraint bsb_vulnerabilities_epss_score_check check ("epss_score" is null or "epss_score" >= 0 and "epss_score" <= 1),
  "epss_percentile" numeric(6, 5) constraint bsb_vulnerabilities_epss_percentile_check check ("epss_percentile" is null or "epss_percentile" >= 0 and "epss_percentile" <= 1),
  "epss_date" date,
  "kev" boolean not null default false,
  "kev_added_on" date,
  "kev_due_on" date,
  "kev_ransomware" boolean not null default false,
  -- Package URLs without a version, from OSV; exposure matches components on them.
  "affected_purls" text[] not null default '{}',
  "reference_links" jsonb not null default '[]',
  "published_at" timestamptz,
  "modified_at" timestamptz,
  "enriched_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vulnerabilities_vuln_idx" on "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id");
create index "vulnerabilities_purls_idx" on "better_supabase"."vulnerabilities" using gin ("affected_purls");
create index "vulnerabilities_due_idx" on "better_supabase"."vulnerabilities" ("enriched_at" nulls first);
alter table "better_supabase"."vulnerabilities" enable row level security;
revoke all on "better_supabase"."vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."vulnerabilities" to authenticated;
grant all on "better_supabase"."vulnerabilities" to service_role;
create policy bsb_vulnerabilities_read on "better_supabase"."vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vex_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  -- Null: the statement covers every version of the product.
  "version_id" uuid,
  "vulnerability_id" uuid not null,
  "status" text not null constraint bsb_vex_statements_status_check check ("status" in ('not_affected', 'affected', 'fixed', 'under_investigation')),
  "justification" text constraint bsb_vex_statements_justification_check check ("justification" is null or "justification" in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')),
  "impact_statement" text constraint bsb_vex_statements_impact_statement_check check ("impact_statement" is null or length("impact_statement") <= 5000),
  "action_statement" text constraint bsb_vex_statements_action_statement_check check ("action_statement" is null or length("action_statement") <= 5000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vex_statements_scope_idx" on "better_supabase"."vex_statements" ("tenant_id", "product_id", "vulnerability_id", coalesce("version_id", '00000000-0000-0000-0000-000000000000'::uuid));
alter table "better_supabase"."vex_statements" enable row level security;
revoke all on "better_supabase"."vex_statements" from public, anon, authenticated;
grant select on "better_supabase"."vex_statements" to authenticated;
grant all on "better_supabase"."vex_statements" to service_role;
create policy bsb_vex_statements_read on "better_supabase"."vex_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisories" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The CSAF tracking id, such as ACME-SA-2026-001.
  "tracking_id" text not null constraint bsb_advisories_tracking_id_check check ("tracking_id" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$'),
  "title" text not null constraint bsb_advisories_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_advisories_summary_check check ("summary" is null or length("summary") <= 10000),
  "product_id" uuid not null,
  "severity" text constraint bsb_advisories_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "status" text not null default 'draft' constraint bsb_advisories_status_check check ("status" in ('draft', 'interim', 'final')),
  -- The CSAF document version: 0 for a draft, then one more per publication.
  "revision" integer not null default 0 constraint bsb_advisories_revision_check check ("revision" >= 0),
  "initial_release_at" timestamptz,
  "current_release_at" timestamptz,
  -- [{ number, date, summary }], one entry per publication.
  "revision_history" jsonb not null default '[]' constraint bsb_advisories_revision_history_check check (jsonb_typeof("revision_history") = 'array'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisories_tracking_idx" on "better_supabase"."advisories" ("tenant_id", "tracking_id");
create index "advisories_status_idx" on "better_supabase"."advisories" ("tenant_id", "status", "created_at" desc);
alter table "better_supabase"."advisories" enable row level security;
revoke all on "better_supabase"."advisories" from public, anon, authenticated;
grant select on "better_supabase"."advisories" to authenticated;
grant all on "better_supabase"."advisories" to service_role;
create policy bsb_advisories_read on "better_supabase"."advisories"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_vulnerabilities" (
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "vulnerability_id" uuid not null,
  "created_at" timestamptz not null default now(),
  primary key ("advisory_id", "vulnerability_id")
);
create index "advisory_vulnerabilities_vuln_idx" on "better_supabase"."advisory_vulnerabilities" ("tenant_id", "vulnerability_id");
alter table "better_supabase"."advisory_vulnerabilities" enable row level security;
revoke all on "better_supabase"."advisory_vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."advisory_vulnerabilities" to authenticated;
grant all on "better_supabase"."advisory_vulnerabilities" to service_role;
create policy bsb_advisory_vulnerabilities_read on "better_supabase"."advisory_vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- One immutable snapshot of the CSAF document per publication: the public
-- handler serves these, so a later edit of the draft never changes what was
-- published. A new publication adds a revision.
create table "better_supabase"."advisory_revisions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "revision" integer not null constraint bsb_advisory_revisions_revision_check check ("revision" >= 1),
  "document" jsonb not null constraint bsb_advisory_revisions_document_check check (jsonb_typeof("document") = 'object'),
  "published_by" uuid,
  "published_at" timestamptz not null default now(),
  unique ("advisory_id", "revision")
);
create index "advisory_revisions_tenant_idx" on "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision" desc);
alter table "better_supabase"."advisory_revisions" enable row level security;
revoke all on "better_supabase"."advisory_revisions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_revisions" to authenticated;
grant all on "better_supabase"."advisory_revisions" to service_role;
create policy bsb_advisory_revisions_read on "better_supabase"."advisory_revisions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));
create or replace function "better_supabase"."keep_advisory_revision"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a published revision can''t change; publish a new one' using errcode = '55000', hint = 'ADVISORY_REVISION_IMMUTABLE';
end;
$$;
revoke execute on function "better_supabase"."keep_advisory_revision"() from public, anon, authenticated;
create trigger "bsb_advisory_revision_immutable" before update on "better_supabase"."advisory_revisions"
  for each row execute function "better_supabase"."keep_advisory_revision"();


-- The organization's products, the newest first.
create or replace function "better_supabase"."list_advisory_products"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisory_products.tenant is not null and coalesce(better_supabase.can('tenant', list_advisory_products.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'key', y."key", 'name', y."name", 'vendor', y."vendor", 'description', y."description", 'vexVersion', y."vex_version", 'archivedAt', y."archived_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisory_products" y where y."tenant_id" = list_advisory_products.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisory_products"(uuid) from public, anon;
grant execute on function "better_supabase"."list_advisory_products"(uuid) to authenticated, service_role;

-- Creates a product or, with product_id, changes one. The key is lowercase
-- letters, digits, dots, dashes and underscores; it names the product in OpenVEX
-- and CSAF documents. archived true takes the product off the lists.
create or replace function "better_supabase"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_products";
  v_old "better_supabase"."advisory_products";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory_product.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory_product.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory_product.key, '') !~ '^[a-z0-9][a-z0-9._-]{0,62}$' then
    raise exception 'key must be lowercase letters, digits, dots, dashes and underscores, 1 to 63 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory_product.name)), 0) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_advisory_product.vendor) > 200 or length(upsert_advisory_product.description) > 5000 then
    raise exception 'vendor is at most 200 characters and description at most 5000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory_product.product_id is not null then
    select * into v_old from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory_product.product_id and y."tenant_id" = upsert_advisory_product.tenant
    for update;
    if not found then
      raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisory_products" ("tenant_id", "key", "name", "vendor", "description", "created_by")
    values (upsert_advisory_product.tenant, upsert_advisory_product.key, trim(upsert_advisory_product.name), nullif(trim(upsert_advisory_product.vendor), ''), nullif(trim(upsert_advisory_product.description), ''), (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisory_products" y set
      "key" = upsert_advisory_product.key,
      "name" = trim(upsert_advisory_product.name),
      "vendor" = nullif(trim(upsert_advisory_product.vendor), ''),
      "description" = nullif(trim(upsert_advisory_product.description), ''),
      "archived_at" = case
        when upsert_advisory_product.archived is null then y."archived_at"
        when upsert_advisory_product.archived then coalesce(y."archived_at", now())
        else null end,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'vendor', v_row."vendor", 'description', v_row."description", 'vexVersion', v_row."vex_version", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'another product of this organization has this key' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Adds a version to a product. Versions are free text, such as 2.4.1.
create or replace function "better_supabase"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_product_version.tenant is not null and coalesce(better_supabase.can('tenant', create_product_version.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(length(trim(create_product_version.version)), 0) not between 1 and 100 then
    raise exception 'version must be 1 to 100 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = create_product_version.product_id and y."tenant_id" = create_product_version.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  insert into "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version", "released_at", "end_of_support_at")
  values (create_product_version.tenant, create_product_version.product_id, trim(create_product_version.version), create_product_version.released_at, create_product_version.end_of_support_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
exception when unique_violation then
  raise exception 'this product already has this version' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

-- The versions of a product, the newest first.
create or replace function "better_supabase"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_product_versions.tenant is not null and coalesce(better_supabase.can('tenant', list_product_versions.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'productId', y."product_id", 'version', y."version", 'releasedAt', y."released_at", 'endOfSupportAt', y."end_of_support_at", 'sbomSerial', y."sbom_serial", 'sbomSpec', y."sbom_spec", 'sbomComponents', y."sbom_component_count", 'sbomImportedAt', y."sbom_imported_at", 'createdAt', y."created_at") order by y."created_at" desc, y."version")
    from "better_supabase"."advisory_product_versions" y
    where y."tenant_id" = list_product_versions.tenant and y."product_id" = list_product_versions.product_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_product_versions"(uuid, uuid) to authenticated, service_role;

-- Replaces the components of a version with a parsed SBOM. components
-- is [{ bomRef, type, name, version, purl, cpe, supplier, licenses, hashes }];
-- the TypeScript client parses the document, this function validates and stores
-- the result. package_purl is the purl without version, qualifiers and subpath,
-- the key vulnerabilities match on.
create or replace function "better_supabase"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (import_sbom.tenant is not null and coalesce(better_supabase.can('tenant', import_sbom.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(import_sbom.components) is distinct from 'array' or jsonb_array_length(import_sbom.components) > 20000 then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(import_sbom.components) e
    where jsonb_typeof(e) <> 'object' or coalesce(length(trim(e ->> 'name')), 0) not between 1 and 500
      or length(e ->> 'purl') > 2000 or length(e ->> 'version') > 200
      or (e ? 'licenses' and jsonb_typeof(e -> 'licenses') <> 'array')
      or (e ? 'hashes' and jsonb_typeof(e -> 'hashes') <> 'array')
  ) then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_row from "better_supabase"."advisory_product_versions" y
  where y."id" = import_sbom.version_id and y."tenant_id" = import_sbom.tenant
  for update;
  if not found then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  delete from "better_supabase"."sbom_components" z where z."tenant_id" = import_sbom.tenant and z."version_id" = import_sbom.version_id;
  insert into "better_supabase"."sbom_components" ("tenant_id", "version_id", "bom_ref", "component_type", "name", "component_version", "purl", "package_purl", "cpe", "supplier", "licenses", "hashes")
  select import_sbom.tenant, import_sbom.version_id,
    nullif(e ->> 'bomRef', ''), coalesce(nullif(e ->> 'type', ''), 'library'), trim(e ->> 'name'),
    nullif(e ->> 'version', ''), nullif(e ->> 'purl', ''),
    case when nullif(e ->> 'purl', '') is null then null
      else regexp_replace(regexp_replace(e ->> 'purl', '[?#].*$', ''), '@[^@/]*$', '') end,
    nullif(e ->> 'cpe', ''), nullif(e ->> 'supplier', ''),
    case when jsonb_typeof(e -> 'licenses') = 'array' then array(select jsonb_array_elements_text(e -> 'licenses')) else '{}'::text[] end,
    case when jsonb_typeof(e -> 'hashes') = 'array' then e -> 'hashes' else '[]'::jsonb end
  from jsonb_array_elements(import_sbom.components) e;
  get diagnostics v_count = row_count;
  update "better_supabase"."advisory_product_versions" y set
    "sbom_serial" = nullif(import_sbom.serial_number, ''),
    "sbom_spec" = nullif(import_sbom.spec_version, ''),
    "sbom_component_count" = v_count,
    "sbom_imported_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

-- The components of a version by name.
create or replace function "better_supabase"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_sbom_components.tenant is not null and coalesce(better_supabase.can('tenant', list_sbom_components.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'bomRef', t."bom_ref", 'type', t."component_type", 'name', t."name", 'version', t."component_version", 'purl', t."purl", 'cpe', t."cpe", 'supplier', t."supplier", 'licenses', to_jsonb(t."licenses"), 'hashes', t."hashes") order by t."name", t."component_version")
    from (
      select z.* from "better_supabase"."sbom_components" z
      where z."tenant_id" = list_sbom_components.tenant and z."version_id" = list_sbom_components.version_id
      order by z."name", z."component_version"
      limit least(greatest(coalesce(list_sbom_components.max_count, 1000), 1), 5000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

-- Registers a vulnerability the organization tracks, or changes what a person
-- entered. A null argument keeps the stored value. cvss_version is 3.0, 3.1 or
-- 4.0; the TypeScript client parses the vector and passes the version and score.
create or replace function "better_supabase"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  v_id text := case when upper(trim(upsert_vulnerability.vuln_id)) like 'CVE-%' then upper(trim(upsert_vulnerability.vuln_id)) else trim(upsert_vulnerability.vuln_id) end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vulnerability.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vulnerability.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(v_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$' then
    raise exception 'vuln_id must be a CVE, GHSA or other vulnerability id of 3 to 128 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vulnerability.summary) > 1000 or length(upsert_vulnerability.details) > 20000 or length(upsert_vulnerability.cvss_vector) > 300 then
    raise exception 'summary is at most 1000 characters, details 20000 and the CVSS vector 300' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_version is not null and upsert_vulnerability.cvss_version not in ('3.0', '3.1', '4.0') then
    raise exception 'cvss_version must be 3.0, 3.1 or 4.0' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_score is not null and upsert_vulnerability.cvss_score not between 0 and 10 then
    raise exception 'cvss_score must be between 0 and 10' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = upsert_vulnerability.tenant and y."vuln_id" = v_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id", "summary", "details", "aliases", "cvss_vector", "cvss_version", "cvss_score", "severity", "affected_purls")
    values (upsert_vulnerability.tenant, v_id, nullif(trim(upsert_vulnerability.summary), ''), nullif(trim(upsert_vulnerability.details), ''),
      coalesce(upsert_vulnerability.aliases, '{}'::text[]), upsert_vulnerability.cvss_vector, upsert_vulnerability.cvss_version, upsert_vulnerability.cvss_score,
      (case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), coalesce(upsert_vulnerability.affected_purls, '{}'::text[]))
    returning * into v_row;
    null;
  else
    update "better_supabase"."vulnerabilities" y set
      "summary" = coalesce(nullif(trim(upsert_vulnerability.summary), ''), y."summary"),
      "details" = coalesce(nullif(trim(upsert_vulnerability.details), ''), y."details"),
      "aliases" = coalesce(upsert_vulnerability.aliases, y."aliases"),
      "cvss_vector" = coalesce(upsert_vulnerability.cvss_vector, y."cvss_vector"),
      "cvss_version" = coalesce(upsert_vulnerability.cvss_version, y."cvss_version"),
      "cvss_score" = coalesce(upsert_vulnerability.cvss_score, y."cvss_score"),
      "severity" = coalesce((case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), y."severity"),
      "affected_purls" = coalesce(upsert_vulnerability.affected_purls, y."affected_purls"),
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

-- Stores what the vulnerability feed found for a tracked vulnerability: OSV
-- fields, the EPSS score and the CISA KEV entry. enrichment is { summary,
-- details, aliases, affectedPurls, cvssVector, cvssVersion, cvssScore, severity,
-- publishedAt, modifiedAt, epss: { score, percentile, date }, kev: { addedOn,
-- dueOn, ransomware }, references }. A summary or details a person wrote stay;
-- every other key replaces the stored value when it is present.
create or replace function "better_supabase"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  e jsonb := coalesce(record_vulnerability_enrichment.enrichment, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (record_vulnerability_enrichment.tenant is not null and coalesce(better_supabase.can('tenant', record_vulnerability_enrichment.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(e) <> 'object' then
    raise exception 'enrichment must be an object' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = record_vulnerability_enrichment.tenant and y."vuln_id" = record_vulnerability_enrichment.vuln_id
  for update;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  update "better_supabase"."vulnerabilities" y set
    "summary" = coalesce(y."summary", left(nullif(trim(e ->> 'summary'), ''), 1000)),
    "details" = coalesce(y."details", left(nullif(trim(e ->> 'details'), ''), 20000)),
    "aliases" = case when jsonb_typeof(e -> 'aliases') = 'array'
      then (select coalesce(array_agg(distinct a order by a), '{}'::text[]) from unnest(y."aliases" || array(select jsonb_array_elements_text(e -> 'aliases'))) a)
      else y."aliases" end,
    "affected_purls" = case when jsonb_typeof(e -> 'affectedPurls') = 'array'
      then array(select jsonb_array_elements_text(e -> 'affectedPurls'))
      else y."affected_purls" end,
    "cvss_vector" = coalesce(e ->> 'cvssVector', y."cvss_vector"),
    "cvss_version" = coalesce(e ->> 'cvssVersion', y."cvss_version"),
    "cvss_score" = coalesce((e ->> 'cvssScore')::numeric, y."cvss_score"),
    "severity" = coalesce(e ->> 'severity', (case when (e ->> 'cvssScore')::numeric is null then null when (e ->> 'cvssScore')::numeric = 0 then 'none' when (e ->> 'cvssScore')::numeric < 4 then 'low' when (e ->> 'cvssScore')::numeric < 7 then 'medium' when (e ->> 'cvssScore')::numeric < 9 then 'high' else 'critical' end), y."severity"),
    "published_at" = coalesce((e ->> 'publishedAt')::timestamptz, y."published_at"),
    "modified_at" = coalesce((e ->> 'modifiedAt')::timestamptz, y."modified_at"),
    "epss_score" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'score')::numeric else y."epss_score" end,
    "epss_percentile" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'percentile')::numeric else y."epss_percentile" end,
    "epss_date" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'date')::date else y."epss_date" end,
    "kev" = y."kev" or jsonb_typeof(e -> 'kev') = 'object',
    "kev_added_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'addedOn')::date else y."kev_added_on" end,
    "kev_due_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'dueOn')::date else y."kev_due_on" end,
    "kev_ransomware" = case when jsonb_typeof(e -> 'kev') = 'object' then coalesce((e -> 'kev' ->> 'ransomware')::boolean, false) else y."kev_ransomware" end,
    "reference_links" = case when jsonb_typeof(e -> 'references') = 'array' then e -> 'references' else y."reference_links" end,
    "enriched_at" = now(),
    "updated_at" = now()
  where y."id" = v_old."id"
  returning * into v_row;
  null;
  if v_row."kev" and not v_old."kev" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
  raise exception 'enrichment holds a number or date that doesn''t parse' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

-- The vulnerabilities to enrich next, never enriched first: { organizationId,
-- vulnId } rows for a cron. The service role may pass a null tenant to cover
-- every organization. stale_after defaults to one day.
create or replace function "better_supabase"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (vulnerabilities_due.tenant is not null and coalesce(better_supabase.can('tenant', vulnerabilities_due.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', t."tenant_id", 'vulnId', t."vuln_id") order by t."enriched_at" nulls first, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where (vulnerabilities_due.tenant is null or y."tenant_id" = vulnerabilities_due.tenant)
        and (y."enriched_at" is null or y."enriched_at" < now() - coalesce(vulnerabilities_due.stale_after, interval '1 day'))
      order by y."enriched_at" nulls first, y."vuln_id"
      limit least(greatest(coalesce(vulnerabilities_due.max_count, 25), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

-- The tracked vulnerabilities: exploited ones first, then the likeliest to be
-- exploited (EPSS), then the highest CVSS score.
create or replace function "better_supabase"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', list_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'organizationId', t."tenant_id", 'vulnId', t."vuln_id", 'aliases', to_jsonb(t."aliases"), 'summary', t."summary", 'details', t."details", 'cvssVector', t."cvss_vector", 'cvssVersion', t."cvss_version", 'cvssScore', t."cvss_score", 'severity', t."severity", 'epssScore', t."epss_score", 'epssPercentile', t."epss_percentile", 'epssDate', t."epss_date", 'kev', t."kev", 'kevAddedOn', t."kev_added_on", 'kevDueOn', t."kev_due_on", 'kevRansomware', t."kev_ransomware", 'affectedPurls', to_jsonb(t."affected_purls"), 'references', t."reference_links", 'publishedAt', t."published_at", 'modifiedAt', t."modified_at", 'enrichedAt', t."enriched_at", 'createdAt', t."created_at", 'updatedAt', t."updated_at") order by t."kev" desc, t."epss_score" desc nulls last, t."cvss_score" desc nulls last, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = list_vulnerabilities.tenant
        and (not coalesce(list_vulnerabilities.kev_only, false) or y."kev")
      order by y."kev" desc, y."epss_score" desc nulls last, y."cvss_score" desc nulls last, y."vuln_id"
      limit least(greatest(coalesce(list_vulnerabilities.max_count, 200), 1), 1000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

-- The tracked vulnerabilities that match components of a version by package,
-- with the product's VEX status for each. A version without its own statement
-- falls back to the statement for every version. Matching is by package, not by
-- affected version range, so each row is a candidate to triage.
create or replace function "better_supabase"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (version_exposure.tenant is not null and coalesce(better_supabase.can('tenant', version_exposure.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = version_exposure.version_id and y."tenant_id" = version_exposure.tenant
  ) then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'vulnerabilityId', t.vulnerability_id, 'vulnId', t.vuln_id, 'severity', t.severity, 'cvssScore', t.cvss_score,
      'epssScore', t.epss_score, 'kev', t.kev, 'componentId', t.component_id, 'componentName', t.component_name,
      'componentVersion', t.component_version, 'purl', t.purl, 'vexStatus', t.vex_status
    ) order by t.kev desc, t.cvss_score desc nulls last, t.vuln_id, t.component_name)
    from (
      select y."id" as vulnerability_id, y."vuln_id" as vuln_id, y."severity" as severity,
        y."cvss_score" as cvss_score, y."epss_score" as epss_score, y."kev" as kev,
        z."id" as component_id, z."name" as component_name, z."component_version" as component_version,
        z."purl" as purl,
        (select w."status" from "better_supabase"."vex_statements" w
          where w."tenant_id" = y."tenant_id" and w."vulnerability_id" = y."id"
            and w."product_id" = ver."product_id"
            and (w."version_id" = ver."id" or w."version_id" is null)
          order by (w."version_id" is null) limit 1) as vex_status
      from "better_supabase"."advisory_product_versions" ver
      join "better_supabase"."sbom_components" z on z."tenant_id" = ver."tenant_id" and z."version_id" = ver."id"
      join "better_supabase"."vulnerabilities" y on y."tenant_id" = ver."tenant_id" and z."package_purl" = any (y."affected_purls")
      where ver."id" = version_exposure.version_id and ver."tenant_id" = version_exposure.tenant
      limit 5000
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."version_exposure"(uuid, uuid) to authenticated, service_role;

-- Sets the product's statement for a vulnerability, for one version or, with a
-- null version_id, for every version. not_affected needs a justification; the
-- other statuses take none. affected needs an action_statement, as OpenVEX
-- requires. A change raises the product's OpenVEX document version.
create or replace function "better_supabase"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vex_statements";
  v_old "better_supabase"."vex_statements";
  v_vuln text;
  v_label text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vex_statement.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vex_statement.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_vex_statement.status, '') not in ('not_affected', 'affected', 'fixed', 'under_investigation') then
    raise exception 'status must be one of not_affected, affected, fixed, under_investigation' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'not_affected' and (upsert_vex_statement.justification is null and nullif(trim(upsert_vex_statement.impact_statement), '') is null) then
    raise exception 'not_affected needs a justification or an impact statement' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'affected' and nullif(trim(upsert_vex_statement.action_statement), '') is null then
    raise exception 'affected needs an action_statement: what users should do about it' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.justification is not null and (upsert_vex_statement.status <> 'not_affected' or upsert_vex_statement.justification not in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')) then
    raise exception 'a justification applies to not_affected and is one of the OpenVEX justifications' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vex_statement.impact_statement) > 5000 or length(upsert_vex_statement.action_statement) > 5000 then
    raise exception 'impact_statement and action_statement are at most 5000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_vex_statement.product_id and y."tenant_id" = upsert_vex_statement.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select y."vuln_id" into v_vuln from "better_supabase"."vulnerabilities" y
  where y."id" = upsert_vex_statement.vulnerability_id and y."tenant_id" = upsert_vex_statement.tenant;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_vex_statement.version_id is not null and not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = upsert_vex_statement.version_id and y."tenant_id" = upsert_vex_statement.tenant
      and y."product_id" = upsert_vex_statement.product_id
  ) then
    raise exception 'no such version of this product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."vex_statements" w
  where w."tenant_id" = upsert_vex_statement.tenant and w."product_id" = upsert_vex_statement.product_id
    and w."vulnerability_id" = upsert_vex_statement.vulnerability_id
    and w."version_id" is not distinct from upsert_vex_statement.version_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vex_statements" ("tenant_id", "product_id", "version_id", "vulnerability_id", "status", "justification", "impact_statement", "action_statement", "created_by")
    values (upsert_vex_statement.tenant, upsert_vex_statement.product_id, upsert_vex_statement.version_id, upsert_vex_statement.vulnerability_id, upsert_vex_statement.status,
      upsert_vex_statement.justification, nullif(trim(upsert_vex_statement.impact_statement), ''), nullif(trim(upsert_vex_statement.action_statement), ''), (select auth.uid()))
    returning * into v_row;
  else
    update "better_supabase"."vex_statements" w set
      "status" = upsert_vex_statement.status,
      "justification" = upsert_vex_statement.justification,
      "impact_statement" = nullif(trim(upsert_vex_statement.impact_statement), ''),
      "action_statement" = nullif(trim(upsert_vex_statement.action_statement), ''),
      "updated_at" = now()
    where w."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null
    or (v_old."status", v_old."justification", v_old."impact_statement", v_old."action_statement")
      is distinct from (v_row."status", v_row."justification", v_row."impact_statement", v_row."action_statement") then
    update "better_supabase"."advisory_products" y set "vex_version" = y."vex_version" + 1
    where y."id" = v_row."product_id" and y."tenant_id" = v_row."tenant_id";
  end if;
  null;
  select y."version" into v_label from "better_supabase"."advisory_product_versions" y where y."id" = v_row."version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'version', v_label, 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status", 'justification', v_row."justification", 'impactStatement', v_row."impact_statement", 'actionStatement', v_row."action_statement", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

-- The product's statements, with the vulnerability id and version they name.
-- With version_id: the ones for that version and for every version.
create or replace function "better_supabase"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vex_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_vex_statements.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', w."id", 'organizationId', w."tenant_id", 'productId', w."product_id", 'versionId', w."version_id", 'version', ver."version", 'vulnerabilityId', w."vulnerability_id", 'vulnId', y."vuln_id", 'status', w."status", 'justification', w."justification", 'impactStatement', w."impact_statement", 'actionStatement', w."action_statement", 'createdBy', w."created_by", 'createdAt', w."created_at", 'updatedAt', w."updated_at") order by y."vuln_id", ver."version" nulls first)
    from "better_supabase"."vex_statements" w
    join "better_supabase"."vulnerabilities" y on y."id" = w."vulnerability_id" and y."tenant_id" = w."tenant_id"
    left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
    where w."tenant_id" = list_vex_statements.tenant and w."product_id" = list_vex_statements.product_id
      and (list_vex_statements.version_id is null or w."version_id" is null or w."version_id" = list_vex_statements.version_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

-- Creates a draft advisory about a product and the vulnerabilities it covers,
-- or, with advisory_id, changes one. The tracking id (the CSAF tracking.id,
-- such as ACME-SA-2026-001) can't change after the first publication.
create or replace function "better_supabase"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_ids uuid[] := coalesce(upsert_advisory.vulnerability_ids, '{}'::uuid[]);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory.tracking_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$' then
    raise exception 'tracking_id must be 3 to 100 letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory.title)), 0) not between 1 and 300 or length(upsert_advisory.summary) > 10000 then
    raise exception 'title must be 1 to 300 characters and summary at most 10000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory.severity is not null and upsert_advisory.severity not in ('none', 'low', 'medium', 'high', 'critical') then
    raise exception 'severity must be one of none, low, medium, high, critical' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if cardinality(v_ids) > 500 then
    raise exception 'an advisory covers at most 500 vulnerabilities' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory.product_id and y."tenant_id" = upsert_advisory.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if (select count(*) from "better_supabase"."vulnerabilities" y where y."tenant_id" = upsert_advisory.tenant and y."id" = any (v_ids))
    <> (select count(distinct i) from unnest(v_ids) i) then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_advisory.advisory_id is not null then
    select * into v_old from "better_supabase"."advisories" y
    where y."id" = upsert_advisory.advisory_id and y."tenant_id" = upsert_advisory.tenant
    for update;
    if not found then
      raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
    if v_old."initial_release_at" is not null and v_old."tracking_id" <> upsert_advisory.tracking_id then
      raise exception 'a published advisory keeps its tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisories" ("tenant_id", "tracking_id", "title", "summary", "product_id", "severity", "created_by")
    values (upsert_advisory.tenant, upsert_advisory.tracking_id, trim(upsert_advisory.title), nullif(trim(upsert_advisory.summary), ''), upsert_advisory.product_id, upsert_advisory.severity, (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisories" y set
      "tracking_id" = upsert_advisory.tracking_id,
      "title" = trim(upsert_advisory.title),
      "summary" = nullif(trim(upsert_advisory.summary), ''),
      "product_id" = upsert_advisory.product_id,
      "severity" = upsert_advisory.severity,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  delete from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id";
  insert into "better_supabase"."advisory_vulnerabilities" ("tenant_id", "advisory_id", "vulnerability_id")
  select v_row."tenant_id", v_row."id", i from (select distinct unnest(v_ids) as i) d;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('vulnerabilityIds', to_jsonb(array(select distinct unnest(v_ids))));
exception when unique_violation then
  raise exception 'another advisory of this organization has this tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

-- Publishes an advisory as interim or final, or publishes a new revision of one
-- already published. The CSAF document version and revision history advance on
-- every call, and the document as published is kept as an immutable revision
-- that get_published_advisory serves. A final advisory can't go back to
-- interim. Needs advisories.publish.
create or replace function "better_supabase"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_revision integer;
  v_now timestamptz := now();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (publish_advisory.tenant is not null and coalesce(better_supabase.can('tenant', publish_advisory.tenant, 'advisories.publish'), false))) then
    raise exception 'not allowed to publish advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(publish_advisory.status, '') not in ('interim', 'final') then
    raise exception 'status must be interim or final' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(publish_advisory.note) > 1000 then
    raise exception 'note is at most 1000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."advisories" y
  where y."id" = publish_advisory.advisory_id and y."tenant_id" = publish_advisory.tenant
  for update;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if v_old."status" = 'final' and publish_advisory.status = 'interim' then
    raise exception 'a final advisory can''t go back to interim' using errcode = '55000', hint = 'ADVISORY_FINAL';
  end if;
  if not exists (select 1 from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_old."tenant_id" and k."advisory_id" = v_old."id") then
    raise exception 'an advisory needs at least one vulnerability before it is published' using errcode = '55000', hint = 'ADVISORY_EMPTY';
  end if;
  v_revision := v_old."revision" + 1;
  update "better_supabase"."advisories" y set
    "status" = publish_advisory.status,
    "revision" = v_revision,
    "initial_release_at" = coalesce(y."initial_release_at", v_now),
    "current_release_at" = v_now,
    "revision_history" = y."revision_history" || jsonb_build_array(jsonb_build_object(
      'number', v_revision::text,
      'date', to_jsonb(v_now),
      'summary', coalesce(nullif(trim(publish_advisory.note), ''), case when y."initial_release_at" is null then 'Initial release' else 'Revised' end))),
    "updated_at" = v_now
  where y."id" = v_old."id"
  returning * into v_row;
  insert into "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision", "document", "published_by", "published_at")
  values (v_row."tenant_id", v_row."id", v_revision, jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id")), (select auth.uid()), v_now);
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

-- The organization's advisories, the newest first, optionally of one status.
create or replace function "better_supabase"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisories.tenant is not null and coalesce(better_supabase.can('tenant', list_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisories" y
    where y."tenant_id" = list_advisories.tenant
      and (list_advisories.status is null or y."status" = list_advisories.status)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisories"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_advisories"(uuid, text) to authenticated, service_role;

-- One advisory with the ids of the vulnerabilities it covers.
create or replace function "better_supabase"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (get_advisory.tenant is not null and coalesce(better_supabase.can('tenant', get_advisory.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."advisories" y
  where y."id" = get_advisory.advisory_id and y."tenant_id" = get_advisory.tenant;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'revisionHistory', v_row."revision_history",
    'vulnerabilityIds', coalesce((select jsonb_agg(k."vulnerability_id") from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."get_advisory"(uuid, uuid) to authenticated, service_role;

-- A published advisory as it was published: the snapshot of its latest
-- revision, or of revision when given, with everything a CSAF document needs.
-- Edits after publication change the draft, never this. An advisory published
-- before revisions were kept is read live until its next publication. Service
-- role only, for the public /.well-known/csaf handler.

create or replace function "better_supabase"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_document jsonb;
begin
  select * into v_row from "better_supabase"."advisories" y
  where y."tenant_id" = get_published_advisory.tenant and y."tracking_id" = get_published_advisory.tracking_id
    and y."initial_release_at" is not null;
  if not found then
    raise exception 'no such published advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select z."document" into v_document from "better_supabase"."advisory_revisions" z
  where z."tenant_id" = v_row."tenant_id" and z."advisory_id" = v_row."id"
    and (get_published_advisory.revision is null or z."revision" = get_published_advisory.revision)
  order by z."revision" desc
  limit 1;
  if v_document is not null then
    return v_document;
  end if;
  if get_published_advisory.revision is not null and get_published_advisory.revision <> v_row."revision" then
    raise exception 'no such revision of this advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) to service_role;

-- The published advisories for the CSAF index, the newest release first, as
-- their latest revision has them.
create or replace function "better_supabase"."list_published_advisories"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'trackingId', y."tracking_id", 'title', coalesce(z."document" ->> 'title', y."title"),
      'status', coalesce(z."document" ->> 'status', y."status"), 'version', coalesce(z."revision", y."revision"),
      'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', coalesce(z."published_at", y."current_release_at")
    ) order by coalesce(z."published_at", y."current_release_at") desc)
    from "better_supabase"."advisories" y
    left join lateral (
      select w.* from "better_supabase"."advisory_revisions" w
      where w."tenant_id" = y."tenant_id" and w."advisory_id" = y."id"
      order by w."revision" desc
      limit 1
    ) z on true
    where y."tenant_id" = list_published_advisories.tenant and y."initial_release_at" is not null
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."list_published_advisories"(uuid) to service_role;

-- The organization's advisories as a keyset page, newest first (ADR 1077). filters is { status, severity, productId (each a value or a list), search (title, tracking id, summary), sort (createdAt, trackingId, title), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_advisories.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_advisories.tenant is not null and coalesce(better_supabase.can('tenant', page_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (y."status"::text)::text when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'trackingId', 'title') then
    raise exception 'sort is one of createdAt, trackingId, title' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."tracking_id" >= (v_after ->> 0)::text
          and (
            (y."tracking_id" > (v_after ->> 0)::text)
            or (y."tracking_id" = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."tracking_id" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."tracking_id", y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."tracking_id" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          lower(y."title") >= (v_after ->> 0)::text
          and (
            (lower(y."title") > (v_after ->> 0)::text)
            or (lower(y."title") = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(y."title") asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (lower(y."title"), y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(y."title") desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_advisories"(uuid, jsonb) to authenticated, service_role;

-- The tracked vulnerabilities as a keyset page, by id (ADR 1077). filters is { severity (a value or a list), kev (true keeps exploited ones), search (id, summary), sort (vulnId, cvssScore, epssScore), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_vulnerabilities.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', page_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('severity') then
      raise exception 'facet is one of severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('vulnId', 'cvssScore', 'epssScore') then
    raise exception 'sort is one of vulnId, cvssScore, epssScore' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."cvss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."cvss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."cvss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."cvss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."cvss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."cvss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."epss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."epss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."epss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."epss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."epss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."epss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."advisory_products" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_products" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_products" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_products" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_product_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_product_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_product_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_product_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sbom_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sbom_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sbom_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sbom_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vex_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vex_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vex_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vex_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisories" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisories" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisories" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisories" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_revisions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_revisions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_revisions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_revisions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."advisory_products"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vulnerabilities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vex_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."advisories"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block-data advisories
-- @bsb-hash sha256:094b7d1f5a897653ebe15e328532177af1785e66afc5a320404d736edb77b705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('advisories', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block advisories@1 managed
-- @bsb-hash sha256:17b47840b7e67414206dbe31749d5178f2bc442e1a2288e9c2386ba12ffbcc41
-- Security advisories for a software vendor: products and versions with CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV catalog on a schedule, OpenVEX statements per version, and CSAF 2.0 advisories with a /.well-known/csaf handler, linked to incidents and risks through relations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Security advisories for a software vendor: products and versions with their
-- CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV
-- catalog, OpenVEX statements per version and CSAF 2.0 advisories.

create table "better_supabase"."advisory_products" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- Names the product in OpenVEX and CSAF documents.
  "key" text not null constraint bsb_advisory_products_key_check check ("key" ~ '^[a-z0-9][a-z0-9._-]{0,62}$'),
  "name" text not null constraint bsb_advisory_products_name_check check (length("name") >= 1 and length("name") <= 200),
  "vendor" text constraint bsb_advisory_products_vendor_check check ("vendor" is null or length("vendor") <= 200),
  "description" text constraint bsb_advisory_products_description_check check ("description" is null or length("description") <= 5000),
  -- The OpenVEX document version: one more each time a statement changes.
  "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check check ("vex_version" >= 0),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisory_products_key_idx" on "better_supabase"."advisory_products" ("tenant_id", "key");
alter table "better_supabase"."advisory_products" enable row level security;
revoke all on "better_supabase"."advisory_products" from public, anon, authenticated;
grant select on "better_supabase"."advisory_products" to authenticated;
grant all on "better_supabase"."advisory_products" to service_role;
create policy bsb_advisory_products_read on "better_supabase"."advisory_products"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_product_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  "version" text not null constraint bsb_advisory_product_versions_version_check check (length("version") >= 1 and length("version") <= 100),
  "released_at" timestamptz,
  "end_of_support_at" timestamptz,
  -- The BOM the components came from: its serial (a CycloneDX urn:uuid or
  -- an SPDX id) and its format version.
  "sbom_serial" text,
  "sbom_spec" text,
  "sbom_component_count" integer not null default 0,
  "sbom_imported_at" timestamptz,
  "created_at" timestamptz not null default now()
);
create unique index "advisory_product_versions_product_idx" on "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version");
alter table "better_supabase"."advisory_product_versions" enable row level security;
revoke all on "better_supabase"."advisory_product_versions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_product_versions" to authenticated;
grant all on "better_supabase"."advisory_product_versions" to service_role;
create policy bsb_advisory_product_versions_read on "better_supabase"."advisory_product_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."sbom_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "version_id" uuid not null,
  "bom_ref" text,
  "component_type" text not null default 'library',
  "name" text not null constraint bsb_sbom_components_name_check check (length("name") >= 1 and length("name") <= 500),
  "component_version" text,
  "purl" text,
  -- The purl without version, qualifiers and subpath, which vulnerabilities match on.
  "package_purl" text,
  "cpe" text,
  "supplier" text,
  "licenses" text[] not null default '{}',
  "hashes" jsonb not null default '[]'
);
create index "sbom_components_version_idx" on "better_supabase"."sbom_components" ("tenant_id", "version_id");
create index "sbom_components_package_idx" on "better_supabase"."sbom_components" ("tenant_id", "package_purl") where "package_purl" is not null;
alter table "better_supabase"."sbom_components" enable row level security;
revoke all on "better_supabase"."sbom_components" from public, anon, authenticated;
grant select on "better_supabase"."sbom_components" to authenticated;
grant all on "better_supabase"."sbom_components" to service_role;
create policy bsb_sbom_components_read on "better_supabase"."sbom_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vulnerabilities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "vuln_id" text not null constraint bsb_vulnerabilities_vuln_id_check check ("vuln_id" ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$'),
  "aliases" text[] not null default '{}',
  "summary" text constraint bsb_vulnerabilities_summary_check check ("summary" is null or length("summary") <= 1000),
  "details" text constraint bsb_vulnerabilities_details_check check ("details" is null or length("details") <= 20000),
  "cvss_vector" text constraint bsb_vulnerabilities_cvss_vector_check check ("cvss_vector" is null or length("cvss_vector") <= 300),
  "cvss_version" text constraint bsb_vulnerabilities_cvss_version_check check ("cvss_version" is null or "cvss_version" in ('3.0', '3.1', '4.0')),
  "cvss_score" numeric(3, 1) constraint bsb_vulnerabilities_cvss_score_check check ("cvss_score" is null or "cvss_score" >= 0 and "cvss_score" <= 10),
  "severity" text constraint bsb_vulnerabilities_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "epss_score" numeric(6, 5) constraint bsb_vulnerabilities_epss_score_check check ("epss_score" is null or "epss_score" >= 0 and "epss_score" <= 1),
  "epss_percentile" numeric(6, 5) constraint bsb_vulnerabilities_epss_percentile_check check ("epss_percentile" is null or "epss_percentile" >= 0 and "epss_percentile" <= 1),
  "epss_date" date,
  "kev" boolean not null default false,
  "kev_added_on" date,
  "kev_due_on" date,
  "kev_ransomware" boolean not null default false,
  -- Package URLs without a version, from OSV; exposure matches components on them.
  "affected_purls" text[] not null default '{}',
  "reference_links" jsonb not null default '[]',
  "published_at" timestamptz,
  "modified_at" timestamptz,
  "enriched_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vulnerabilities_vuln_idx" on "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id");
create index "vulnerabilities_purls_idx" on "better_supabase"."vulnerabilities" using gin ("affected_purls");
create index "vulnerabilities_due_idx" on "better_supabase"."vulnerabilities" ("enriched_at" nulls first);
alter table "better_supabase"."vulnerabilities" enable row level security;
revoke all on "better_supabase"."vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."vulnerabilities" to authenticated;
grant all on "better_supabase"."vulnerabilities" to service_role;
create policy bsb_vulnerabilities_read on "better_supabase"."vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vex_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  -- Null: the statement covers every version of the product.
  "version_id" uuid,
  "vulnerability_id" uuid not null,
  "status" text not null constraint bsb_vex_statements_status_check check ("status" in ('not_affected', 'affected', 'fixed', 'under_investigation')),
  "justification" text constraint bsb_vex_statements_justification_check check ("justification" is null or "justification" in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')),
  "impact_statement" text constraint bsb_vex_statements_impact_statement_check check ("impact_statement" is null or length("impact_statement") <= 5000),
  "action_statement" text constraint bsb_vex_statements_action_statement_check check ("action_statement" is null or length("action_statement") <= 5000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vex_statements_scope_idx" on "better_supabase"."vex_statements" ("tenant_id", "product_id", "vulnerability_id", coalesce("version_id", '00000000-0000-0000-0000-000000000000'::uuid));
alter table "better_supabase"."vex_statements" enable row level security;
revoke all on "better_supabase"."vex_statements" from public, anon, authenticated;
grant select on "better_supabase"."vex_statements" to authenticated;
grant all on "better_supabase"."vex_statements" to service_role;
create policy bsb_vex_statements_read on "better_supabase"."vex_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisories" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The CSAF tracking id, such as ACME-SA-2026-001.
  "tracking_id" text not null constraint bsb_advisories_tracking_id_check check ("tracking_id" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$'),
  "title" text not null constraint bsb_advisories_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_advisories_summary_check check ("summary" is null or length("summary") <= 10000),
  "product_id" uuid not null,
  "severity" text constraint bsb_advisories_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "status" text not null default 'draft' constraint bsb_advisories_status_check check ("status" in ('draft', 'interim', 'final')),
  -- The CSAF document version: 0 for a draft, then one more per publication.
  "revision" integer not null default 0 constraint bsb_advisories_revision_check check ("revision" >= 0),
  "initial_release_at" timestamptz,
  "current_release_at" timestamptz,
  -- [{ number, date, summary }], one entry per publication.
  "revision_history" jsonb not null default '[]' constraint bsb_advisories_revision_history_check check (jsonb_typeof("revision_history") = 'array'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisories_tracking_idx" on "better_supabase"."advisories" ("tenant_id", "tracking_id");
create index "advisories_status_idx" on "better_supabase"."advisories" ("tenant_id", "status", "created_at" desc);
alter table "better_supabase"."advisories" enable row level security;
revoke all on "better_supabase"."advisories" from public, anon, authenticated;
grant select on "better_supabase"."advisories" to authenticated;
grant all on "better_supabase"."advisories" to service_role;
create policy bsb_advisories_read on "better_supabase"."advisories"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_vulnerabilities" (
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "vulnerability_id" uuid not null,
  "created_at" timestamptz not null default now(),
  primary key ("advisory_id", "vulnerability_id")
);
create index "advisory_vulnerabilities_vuln_idx" on "better_supabase"."advisory_vulnerabilities" ("tenant_id", "vulnerability_id");
alter table "better_supabase"."advisory_vulnerabilities" enable row level security;
revoke all on "better_supabase"."advisory_vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."advisory_vulnerabilities" to authenticated;
grant all on "better_supabase"."advisory_vulnerabilities" to service_role;
create policy bsb_advisory_vulnerabilities_read on "better_supabase"."advisory_vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- One immutable snapshot of the CSAF document per publication: the public
-- handler serves these, so a later edit of the draft never changes what was
-- published. A new publication adds a revision.
create table "better_supabase"."advisory_revisions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "revision" integer not null constraint bsb_advisory_revisions_revision_check check ("revision" >= 1),
  "document" jsonb not null constraint bsb_advisory_revisions_document_check check (jsonb_typeof("document") = 'object'),
  "published_by" uuid,
  "published_at" timestamptz not null default now(),
  unique ("advisory_id", "revision")
);
create index "advisory_revisions_tenant_idx" on "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision" desc);
alter table "better_supabase"."advisory_revisions" enable row level security;
revoke all on "better_supabase"."advisory_revisions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_revisions" to authenticated;
grant all on "better_supabase"."advisory_revisions" to service_role;
create policy bsb_advisory_revisions_read on "better_supabase"."advisory_revisions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));
create or replace function "better_supabase"."keep_advisory_revision"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a published revision can''t change; publish a new one' using errcode = '55000', hint = 'ADVISORY_REVISION_IMMUTABLE';
end;
$$;
revoke execute on function "better_supabase"."keep_advisory_revision"() from public, anon, authenticated;
create trigger "bsb_advisory_revision_immutable" before update on "better_supabase"."advisory_revisions"
  for each row execute function "better_supabase"."keep_advisory_revision"();


-- The organization's products, the newest first.
create or replace function "better_supabase"."list_advisory_products"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisory_products.tenant is not null and coalesce(better_supabase.can('tenant', list_advisory_products.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'key', y."key", 'name', y."name", 'vendor', y."vendor", 'description', y."description", 'vexVersion', y."vex_version", 'archivedAt', y."archived_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisory_products" y where y."tenant_id" = list_advisory_products.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisory_products"(uuid) from public, anon;
grant execute on function "better_supabase"."list_advisory_products"(uuid) to authenticated, service_role;

-- Creates a product or, with product_id, changes one. The key is lowercase
-- letters, digits, dots, dashes and underscores; it names the product in OpenVEX
-- and CSAF documents. archived true takes the product off the lists.
create or replace function "better_supabase"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_products";
  v_old "better_supabase"."advisory_products";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory_product.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory_product.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory_product.key, '') !~ '^[a-z0-9][a-z0-9._-]{0,62}$' then
    raise exception 'key must be lowercase letters, digits, dots, dashes and underscores, 1 to 63 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory_product.name)), 0) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_advisory_product.vendor) > 200 or length(upsert_advisory_product.description) > 5000 then
    raise exception 'vendor is at most 200 characters and description at most 5000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory_product.product_id is not null then
    select * into v_old from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory_product.product_id and y."tenant_id" = upsert_advisory_product.tenant
    for update;
    if not found then
      raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisory_products" ("tenant_id", "key", "name", "vendor", "description", "created_by")
    values (upsert_advisory_product.tenant, upsert_advisory_product.key, trim(upsert_advisory_product.name), nullif(trim(upsert_advisory_product.vendor), ''), nullif(trim(upsert_advisory_product.description), ''), (select auth.uid()))
    returning * into v_row;
    perform "better_supabase".emit_event(
    'advisory_product.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name"),
    'advisory-products/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'advisory_product.created',
    category => 'data',
    target_type => 'advisory_product',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'advisory product created',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name")
  );
  else
    update "better_supabase"."advisory_products" y set
      "key" = upsert_advisory_product.key,
      "name" = trim(upsert_advisory_product.name),
      "vendor" = nullif(trim(upsert_advisory_product.vendor), ''),
      "description" = nullif(trim(upsert_advisory_product.description), ''),
      "archived_at" = case
        when upsert_advisory_product.archived is null then y."archived_at"
        when upsert_advisory_product.archived then coalesce(y."archived_at", now())
        else null end,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'advisory_product.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name"),
    'advisory-products/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'advisory_product.updated',
    category => 'data',
    target_type => 'advisory_product',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'advisory product updated',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'vendor', v_row."vendor", 'description', v_row."description", 'vexVersion', v_row."vex_version", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'another product of this organization has this key' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Adds a version to a product. Versions are free text, such as 2.4.1.
create or replace function "better_supabase"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_product_version.tenant is not null and coalesce(better_supabase.can('tenant', create_product_version.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(length(trim(create_product_version.version)), 0) not between 1 and 100 then
    raise exception 'version must be 1 to 100 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = create_product_version.product_id and y."tenant_id" = create_product_version.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  insert into "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version", "released_at", "end_of_support_at")
  values (create_product_version.tenant, create_product_version.product_id, trim(create_product_version.version), create_product_version.released_at, create_product_version.end_of_support_at)
  returning * into v_row;
  perform "better_supabase".emit_event(
    'advisory_product_version.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'productId', v_row."product_id", 'version', v_row."version"),
    'advisory-product-versions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'advisory_product_version.created',
    category => 'data',
    target_type => 'advisory_product_version',
    record_id => v_row."id"::text,
    target_label => v_row."version",
    summary => 'product version created',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'productId', v_row."product_id", 'version', v_row."version")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
exception when unique_violation then
  raise exception 'this product already has this version' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

-- The versions of a product, the newest first.
create or replace function "better_supabase"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_product_versions.tenant is not null and coalesce(better_supabase.can('tenant', list_product_versions.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'productId', y."product_id", 'version', y."version", 'releasedAt', y."released_at", 'endOfSupportAt', y."end_of_support_at", 'sbomSerial', y."sbom_serial", 'sbomSpec', y."sbom_spec", 'sbomComponents', y."sbom_component_count", 'sbomImportedAt', y."sbom_imported_at", 'createdAt', y."created_at") order by y."created_at" desc, y."version")
    from "better_supabase"."advisory_product_versions" y
    where y."tenant_id" = list_product_versions.tenant and y."product_id" = list_product_versions.product_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_product_versions"(uuid, uuid) to authenticated, service_role;

-- Replaces the components of a version with a parsed SBOM. components
-- is [{ bomRef, type, name, version, purl, cpe, supplier, licenses, hashes }];
-- the TypeScript client parses the document, this function validates and stores
-- the result. package_purl is the purl without version, qualifiers and subpath,
-- the key vulnerabilities match on.
create or replace function "better_supabase"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (import_sbom.tenant is not null and coalesce(better_supabase.can('tenant', import_sbom.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(import_sbom.components) is distinct from 'array' or jsonb_array_length(import_sbom.components) > 20000 then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(import_sbom.components) e
    where jsonb_typeof(e) <> 'object' or coalesce(length(trim(e ->> 'name')), 0) not between 1 and 500
      or length(e ->> 'purl') > 2000 or length(e ->> 'version') > 200
      or (e ? 'licenses' and jsonb_typeof(e -> 'licenses') <> 'array')
      or (e ? 'hashes' and jsonb_typeof(e -> 'hashes') <> 'array')
  ) then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_row from "better_supabase"."advisory_product_versions" y
  where y."id" = import_sbom.version_id and y."tenant_id" = import_sbom.tenant
  for update;
  if not found then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  delete from "better_supabase"."sbom_components" z where z."tenant_id" = import_sbom.tenant and z."version_id" = import_sbom.version_id;
  insert into "better_supabase"."sbom_components" ("tenant_id", "version_id", "bom_ref", "component_type", "name", "component_version", "purl", "package_purl", "cpe", "supplier", "licenses", "hashes")
  select import_sbom.tenant, import_sbom.version_id,
    nullif(e ->> 'bomRef', ''), coalesce(nullif(e ->> 'type', ''), 'library'), trim(e ->> 'name'),
    nullif(e ->> 'version', ''), nullif(e ->> 'purl', ''),
    case when nullif(e ->> 'purl', '') is null then null
      else regexp_replace(regexp_replace(e ->> 'purl', '[?#].*$', ''), '@[^@/]*$', '') end,
    nullif(e ->> 'cpe', ''), nullif(e ->> 'supplier', ''),
    case when jsonb_typeof(e -> 'licenses') = 'array' then array(select jsonb_array_elements_text(e -> 'licenses')) else '{}'::text[] end,
    case when jsonb_typeof(e -> 'hashes') = 'array' then e -> 'hashes' else '[]'::jsonb end
  from jsonb_array_elements(import_sbom.components) e;
  get diagnostics v_count = row_count;
  update "better_supabase"."advisory_product_versions" y set
    "sbom_serial" = nullif(import_sbom.serial_number, ''),
    "sbom_spec" = nullif(import_sbom.spec_version, ''),
    "sbom_component_count" = v_count,
    "sbom_imported_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'sbom_component.imported',
    jsonb_build_object('organizationId', v_row."tenant_id", 'versionId', v_row."id", 'productId', v_row."product_id", 'componentCount', v_count, 'serialNumber', v_row."sbom_serial"),
    'advisory-product-versions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'sbom_component.imported',
    category => 'data',
    target_type => 'advisory_product_version',
    record_id => v_row."id"::text,
    target_label => v_row."version",
    summary => 'SBOM imported',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'versionId', v_row."id", 'productId', v_row."product_id", 'componentCount', v_count, 'serialNumber', v_row."sbom_serial")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

-- The components of a version by name.
create or replace function "better_supabase"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_sbom_components.tenant is not null and coalesce(better_supabase.can('tenant', list_sbom_components.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'bomRef', t."bom_ref", 'type', t."component_type", 'name', t."name", 'version', t."component_version", 'purl', t."purl", 'cpe', t."cpe", 'supplier', t."supplier", 'licenses', to_jsonb(t."licenses"), 'hashes', t."hashes") order by t."name", t."component_version")
    from (
      select z.* from "better_supabase"."sbom_components" z
      where z."tenant_id" = list_sbom_components.tenant and z."version_id" = list_sbom_components.version_id
      order by z."name", z."component_version"
      limit least(greatest(coalesce(list_sbom_components.max_count, 1000), 1), 5000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

-- Registers a vulnerability the organization tracks, or changes what a person
-- entered. A null argument keeps the stored value. cvss_version is 3.0, 3.1 or
-- 4.0; the TypeScript client parses the vector and passes the version and score.
create or replace function "better_supabase"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  v_id text := case when upper(trim(upsert_vulnerability.vuln_id)) like 'CVE-%' then upper(trim(upsert_vulnerability.vuln_id)) else trim(upsert_vulnerability.vuln_id) end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vulnerability.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vulnerability.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(v_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$' then
    raise exception 'vuln_id must be a CVE, GHSA or other vulnerability id of 3 to 128 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vulnerability.summary) > 1000 or length(upsert_vulnerability.details) > 20000 or length(upsert_vulnerability.cvss_vector) > 300 then
    raise exception 'summary is at most 1000 characters, details 20000 and the CVSS vector 300' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_version is not null and upsert_vulnerability.cvss_version not in ('3.0', '3.1', '4.0') then
    raise exception 'cvss_version must be 3.0, 3.1 or 4.0' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_score is not null and upsert_vulnerability.cvss_score not between 0 and 10 then
    raise exception 'cvss_score must be between 0 and 10' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = upsert_vulnerability.tenant and y."vuln_id" = v_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id", "summary", "details", "aliases", "cvss_vector", "cvss_version", "cvss_score", "severity", "affected_purls")
    values (upsert_vulnerability.tenant, v_id, nullif(trim(upsert_vulnerability.summary), ''), nullif(trim(upsert_vulnerability.details), ''),
      coalesce(upsert_vulnerability.aliases, '{}'::text[]), upsert_vulnerability.cvss_vector, upsert_vulnerability.cvss_version, upsert_vulnerability.cvss_score,
      (case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), coalesce(upsert_vulnerability.affected_purls, '{}'::text[]))
    returning * into v_row;
    perform "better_supabase".emit_event(
    'vulnerability.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'vulnId', v_row."vuln_id", 'severity', v_row."severity", 'cvssScore', v_row."cvss_score", 'epssScore', v_row."epss_score", 'kev', v_row."kev"),
    'vulnerabilities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'vulnerability.created',
    category => 'data',
    target_type => 'vulnerability',
    record_id => v_row."id"::text,
    target_label => v_row."vuln_id",
    summary => 'vulnerability registered',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'vulnId', v_row."vuln_id", 'severity', v_row."severity", 'cvssScore', v_row."cvss_score", 'epssScore', v_row."epss_score", 'kev', v_row."kev")
  );
  else
    update "better_supabase"."vulnerabilities" y set
      "summary" = coalesce(nullif(trim(upsert_vulnerability.summary), ''), y."summary"),
      "details" = coalesce(nullif(trim(upsert_vulnerability.details), ''), y."details"),
      "aliases" = coalesce(upsert_vulnerability.aliases, y."aliases"),
      "cvss_vector" = coalesce(upsert_vulnerability.cvss_vector, y."cvss_vector"),
      "cvss_version" = coalesce(upsert_vulnerability.cvss_version, y."cvss_version"),
      "cvss_score" = coalesce(upsert_vulnerability.cvss_score, y."cvss_score"),
      "severity" = coalesce((case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), y."severity"),
      "affected_purls" = coalesce(upsert_vulnerability.affected_purls, y."affected_purls"),
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

-- Stores what the vulnerability feed found for a tracked vulnerability: OSV
-- fields, the EPSS score and the CISA KEV entry. enrichment is { summary,
-- details, aliases, affectedPurls, cvssVector, cvssVersion, cvssScore, severity,
-- publishedAt, modifiedAt, epss: { score, percentile, date }, kev: { addedOn,
-- dueOn, ransomware }, references }. A summary or details a person wrote stay;
-- every other key replaces the stored value when it is present.
create or replace function "better_supabase"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  e jsonb := coalesce(record_vulnerability_enrichment.enrichment, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (record_vulnerability_enrichment.tenant is not null and coalesce(better_supabase.can('tenant', record_vulnerability_enrichment.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(e) <> 'object' then
    raise exception 'enrichment must be an object' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = record_vulnerability_enrichment.tenant and y."vuln_id" = record_vulnerability_enrichment.vuln_id
  for update;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  update "better_supabase"."vulnerabilities" y set
    "summary" = coalesce(y."summary", left(nullif(trim(e ->> 'summary'), ''), 1000)),
    "details" = coalesce(y."details", left(nullif(trim(e ->> 'details'), ''), 20000)),
    "aliases" = case when jsonb_typeof(e -> 'aliases') = 'array'
      then (select coalesce(array_agg(distinct a order by a), '{}'::text[]) from unnest(y."aliases" || array(select jsonb_array_elements_text(e -> 'aliases'))) a)
      else y."aliases" end,
    "affected_purls" = case when jsonb_typeof(e -> 'affectedPurls') = 'array'
      then array(select jsonb_array_elements_text(e -> 'affectedPurls'))
      else y."affected_purls" end,
    "cvss_vector" = coalesce(e ->> 'cvssVector', y."cvss_vector"),
    "cvss_version" = coalesce(e ->> 'cvssVersion', y."cvss_version"),
    "cvss_score" = coalesce((e ->> 'cvssScore')::numeric, y."cvss_score"),
    "severity" = coalesce(e ->> 'severity', (case when (e ->> 'cvssScore')::numeric is null then null when (e ->> 'cvssScore')::numeric = 0 then 'none' when (e ->> 'cvssScore')::numeric < 4 then 'low' when (e ->> 'cvssScore')::numeric < 7 then 'medium' when (e ->> 'cvssScore')::numeric < 9 then 'high' else 'critical' end), y."severity"),
    "published_at" = coalesce((e ->> 'publishedAt')::timestamptz, y."published_at"),
    "modified_at" = coalesce((e ->> 'modifiedAt')::timestamptz, y."modified_at"),
    "epss_score" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'score')::numeric else y."epss_score" end,
    "epss_percentile" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'percentile')::numeric else y."epss_percentile" end,
    "epss_date" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'date')::date else y."epss_date" end,
    "kev" = y."kev" or jsonb_typeof(e -> 'kev') = 'object',
    "kev_added_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'addedOn')::date else y."kev_added_on" end,
    "kev_due_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'dueOn')::date else y."kev_due_on" end,
    "kev_ransomware" = case when jsonb_typeof(e -> 'kev') = 'object' then coalesce((e -> 'kev' ->> 'ransomware')::boolean, false) else y."kev_ransomware" end,
    "reference_links" = case when jsonb_typeof(e -> 'references') = 'array' then e -> 'references' else y."reference_links" end,
    "enriched_at" = now(),
    "updated_at" = now()
  where y."id" = v_old."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'vulnerability.enriched',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'vulnId', v_row."vuln_id", 'severity', v_row."severity", 'cvssScore', v_row."cvss_score", 'epssScore', v_row."epss_score", 'kev', v_row."kev"),
    'vulnerabilities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  if v_row."kev" and not v_old."kev" then
    perform "better_supabase".emit_event(
    'vulnerability.exploited',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'vulnId', v_row."vuln_id", 'severity', v_row."severity", 'cvssScore', v_row."cvss_score", 'epssScore', v_row."epss_score", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on"),
    'vulnerabilities/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'vulnerability.exploited',
    category => 'data',
    target_type => 'vulnerability',
    record_id => v_row."id"::text,
    target_label => v_row."vuln_id",
    summary => 'vulnerability added to the CISA KEV catalog',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'vulnId', v_row."vuln_id", 'severity', v_row."severity", 'cvssScore', v_row."cvss_score", 'epssScore', v_row."epss_score", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
  raise exception 'enrichment holds a number or date that doesn''t parse' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

-- The vulnerabilities to enrich next, never enriched first: { organizationId,
-- vulnId } rows for a cron. The service role may pass a null tenant to cover
-- every organization. stale_after defaults to one day.
create or replace function "better_supabase"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (vulnerabilities_due.tenant is not null and coalesce(better_supabase.can('tenant', vulnerabilities_due.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', t."tenant_id", 'vulnId', t."vuln_id") order by t."enriched_at" nulls first, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where (vulnerabilities_due.tenant is null or y."tenant_id" = vulnerabilities_due.tenant)
        and (y."enriched_at" is null or y."enriched_at" < now() - coalesce(vulnerabilities_due.stale_after, interval '1 day'))
      order by y."enriched_at" nulls first, y."vuln_id"
      limit least(greatest(coalesce(vulnerabilities_due.max_count, 25), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

-- The tracked vulnerabilities: exploited ones first, then the likeliest to be
-- exploited (EPSS), then the highest CVSS score.
create or replace function "better_supabase"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', list_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'organizationId', t."tenant_id", 'vulnId', t."vuln_id", 'aliases', to_jsonb(t."aliases"), 'summary', t."summary", 'details', t."details", 'cvssVector', t."cvss_vector", 'cvssVersion', t."cvss_version", 'cvssScore', t."cvss_score", 'severity', t."severity", 'epssScore', t."epss_score", 'epssPercentile', t."epss_percentile", 'epssDate', t."epss_date", 'kev', t."kev", 'kevAddedOn', t."kev_added_on", 'kevDueOn', t."kev_due_on", 'kevRansomware', t."kev_ransomware", 'affectedPurls', to_jsonb(t."affected_purls"), 'references', t."reference_links", 'publishedAt', t."published_at", 'modifiedAt', t."modified_at", 'enrichedAt', t."enriched_at", 'createdAt', t."created_at", 'updatedAt', t."updated_at") order by t."kev" desc, t."epss_score" desc nulls last, t."cvss_score" desc nulls last, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = list_vulnerabilities.tenant
        and (not coalesce(list_vulnerabilities.kev_only, false) or y."kev")
      order by y."kev" desc, y."epss_score" desc nulls last, y."cvss_score" desc nulls last, y."vuln_id"
      limit least(greatest(coalesce(list_vulnerabilities.max_count, 200), 1), 1000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

-- The tracked vulnerabilities that match components of a version by package,
-- with the product's VEX status for each. A version without its own statement
-- falls back to the statement for every version. Matching is by package, not by
-- affected version range, so each row is a candidate to triage.
create or replace function "better_supabase"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (version_exposure.tenant is not null and coalesce(better_supabase.can('tenant', version_exposure.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = version_exposure.version_id and y."tenant_id" = version_exposure.tenant
  ) then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'vulnerabilityId', t.vulnerability_id, 'vulnId', t.vuln_id, 'severity', t.severity, 'cvssScore', t.cvss_score,
      'epssScore', t.epss_score, 'kev', t.kev, 'componentId', t.component_id, 'componentName', t.component_name,
      'componentVersion', t.component_version, 'purl', t.purl, 'vexStatus', t.vex_status
    ) order by t.kev desc, t.cvss_score desc nulls last, t.vuln_id, t.component_name)
    from (
      select y."id" as vulnerability_id, y."vuln_id" as vuln_id, y."severity" as severity,
        y."cvss_score" as cvss_score, y."epss_score" as epss_score, y."kev" as kev,
        z."id" as component_id, z."name" as component_name, z."component_version" as component_version,
        z."purl" as purl,
        (select w."status" from "better_supabase"."vex_statements" w
          where w."tenant_id" = y."tenant_id" and w."vulnerability_id" = y."id"
            and w."product_id" = ver."product_id"
            and (w."version_id" = ver."id" or w."version_id" is null)
          order by (w."version_id" is null) limit 1) as vex_status
      from "better_supabase"."advisory_product_versions" ver
      join "better_supabase"."sbom_components" z on z."tenant_id" = ver."tenant_id" and z."version_id" = ver."id"
      join "better_supabase"."vulnerabilities" y on y."tenant_id" = ver."tenant_id" and z."package_purl" = any (y."affected_purls")
      where ver."id" = version_exposure.version_id and ver."tenant_id" = version_exposure.tenant
      limit 5000
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."version_exposure"(uuid, uuid) to authenticated, service_role;

-- Sets the product's statement for a vulnerability, for one version or, with a
-- null version_id, for every version. not_affected needs a justification; the
-- other statuses take none. affected needs an action_statement, as OpenVEX
-- requires. A change raises the product's OpenVEX document version.
create or replace function "better_supabase"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vex_statements";
  v_old "better_supabase"."vex_statements";
  v_vuln text;
  v_label text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vex_statement.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vex_statement.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_vex_statement.status, '') not in ('not_affected', 'affected', 'fixed', 'under_investigation') then
    raise exception 'status must be one of not_affected, affected, fixed, under_investigation' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'not_affected' and (upsert_vex_statement.justification is null and nullif(trim(upsert_vex_statement.impact_statement), '') is null) then
    raise exception 'not_affected needs a justification or an impact statement' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'affected' and nullif(trim(upsert_vex_statement.action_statement), '') is null then
    raise exception 'affected needs an action_statement: what users should do about it' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.justification is not null and (upsert_vex_statement.status <> 'not_affected' or upsert_vex_statement.justification not in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')) then
    raise exception 'a justification applies to not_affected and is one of the OpenVEX justifications' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vex_statement.impact_statement) > 5000 or length(upsert_vex_statement.action_statement) > 5000 then
    raise exception 'impact_statement and action_statement are at most 5000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_vex_statement.product_id and y."tenant_id" = upsert_vex_statement.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select y."vuln_id" into v_vuln from "better_supabase"."vulnerabilities" y
  where y."id" = upsert_vex_statement.vulnerability_id and y."tenant_id" = upsert_vex_statement.tenant;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_vex_statement.version_id is not null and not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = upsert_vex_statement.version_id and y."tenant_id" = upsert_vex_statement.tenant
      and y."product_id" = upsert_vex_statement.product_id
  ) then
    raise exception 'no such version of this product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."vex_statements" w
  where w."tenant_id" = upsert_vex_statement.tenant and w."product_id" = upsert_vex_statement.product_id
    and w."vulnerability_id" = upsert_vex_statement.vulnerability_id
    and w."version_id" is not distinct from upsert_vex_statement.version_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vex_statements" ("tenant_id", "product_id", "version_id", "vulnerability_id", "status", "justification", "impact_statement", "action_statement", "created_by")
    values (upsert_vex_statement.tenant, upsert_vex_statement.product_id, upsert_vex_statement.version_id, upsert_vex_statement.vulnerability_id, upsert_vex_statement.status,
      upsert_vex_statement.justification, nullif(trim(upsert_vex_statement.impact_statement), ''), nullif(trim(upsert_vex_statement.action_statement), ''), (select auth.uid()))
    returning * into v_row;
  else
    update "better_supabase"."vex_statements" w set
      "status" = upsert_vex_statement.status,
      "justification" = upsert_vex_statement.justification,
      "impact_statement" = nullif(trim(upsert_vex_statement.impact_statement), ''),
      "action_statement" = nullif(trim(upsert_vex_statement.action_statement), ''),
      "updated_at" = now()
    where w."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null
    or (v_old."status", v_old."justification", v_old."impact_statement", v_old."action_statement")
      is distinct from (v_row."status", v_row."justification", v_row."impact_statement", v_row."action_statement") then
    update "better_supabase"."advisory_products" y set "vex_version" = y."vex_version" + 1
    where y."id" = v_row."product_id" and y."tenant_id" = v_row."tenant_id";
  end if;
  perform "better_supabase".emit_event(
    'vex_statement.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status"),
    'vex-statements/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'vex_statement.updated',
    category => 'data',
    target_type => 'vex_statement',
    record_id => v_row."id"::text,
    target_label => v_vuln,
    summary => 'VEX statement saved',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status")
  );
  select y."version" into v_label from "better_supabase"."advisory_product_versions" y where y."id" = v_row."version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'version', v_label, 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status", 'justification', v_row."justification", 'impactStatement', v_row."impact_statement", 'actionStatement', v_row."action_statement", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

-- The product's statements, with the vulnerability id and version they name.
-- With version_id: the ones for that version and for every version.
create or replace function "better_supabase"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vex_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_vex_statements.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', w."id", 'organizationId', w."tenant_id", 'productId', w."product_id", 'versionId', w."version_id", 'version', ver."version", 'vulnerabilityId', w."vulnerability_id", 'vulnId', y."vuln_id", 'status', w."status", 'justification', w."justification", 'impactStatement', w."impact_statement", 'actionStatement', w."action_statement", 'createdBy', w."created_by", 'createdAt', w."created_at", 'updatedAt', w."updated_at") order by y."vuln_id", ver."version" nulls first)
    from "better_supabase"."vex_statements" w
    join "better_supabase"."vulnerabilities" y on y."id" = w."vulnerability_id" and y."tenant_id" = w."tenant_id"
    left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
    where w."tenant_id" = list_vex_statements.tenant and w."product_id" = list_vex_statements.product_id
      and (list_vex_statements.version_id is null or w."version_id" is null or w."version_id" = list_vex_statements.version_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

-- Creates a draft advisory about a product and the vulnerabilities it covers,
-- or, with advisory_id, changes one. The tracking id (the CSAF tracking.id,
-- such as ACME-SA-2026-001) can't change after the first publication.
create or replace function "better_supabase"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_ids uuid[] := coalesce(upsert_advisory.vulnerability_ids, '{}'::uuid[]);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory.tracking_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$' then
    raise exception 'tracking_id must be 3 to 100 letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory.title)), 0) not between 1 and 300 or length(upsert_advisory.summary) > 10000 then
    raise exception 'title must be 1 to 300 characters and summary at most 10000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory.severity is not null and upsert_advisory.severity not in ('none', 'low', 'medium', 'high', 'critical') then
    raise exception 'severity must be one of none, low, medium, high, critical' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if cardinality(v_ids) > 500 then
    raise exception 'an advisory covers at most 500 vulnerabilities' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory.product_id and y."tenant_id" = upsert_advisory.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if (select count(*) from "better_supabase"."vulnerabilities" y where y."tenant_id" = upsert_advisory.tenant and y."id" = any (v_ids))
    <> (select count(distinct i) from unnest(v_ids) i) then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_advisory.advisory_id is not null then
    select * into v_old from "better_supabase"."advisories" y
    where y."id" = upsert_advisory.advisory_id and y."tenant_id" = upsert_advisory.tenant
    for update;
    if not found then
      raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
    if v_old."initial_release_at" is not null and v_old."tracking_id" <> upsert_advisory.tracking_id then
      raise exception 'a published advisory keeps its tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisories" ("tenant_id", "tracking_id", "title", "summary", "product_id", "severity", "created_by")
    values (upsert_advisory.tenant, upsert_advisory.tracking_id, trim(upsert_advisory.title), nullif(trim(upsert_advisory.summary), ''), upsert_advisory.product_id, upsert_advisory.severity, (select auth.uid()))
    returning * into v_row;
    perform "better_supabase".emit_event(
    'advisory.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'status', v_row."status", 'revision', v_row."revision"),
    'advisories/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'advisory.created',
    category => 'data',
    target_type => 'advisory',
    record_id => v_row."id"::text,
    target_label => v_row."tracking_id",
    summary => 'advisory drafted',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'status', v_row."status", 'revision', v_row."revision")
  );
  else
    update "better_supabase"."advisories" y set
      "tracking_id" = upsert_advisory.tracking_id,
      "title" = trim(upsert_advisory.title),
      "summary" = nullif(trim(upsert_advisory.summary), ''),
      "product_id" = upsert_advisory.product_id,
      "severity" = upsert_advisory.severity,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'advisory.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'status', v_row."status", 'revision', v_row."revision"),
    'advisories/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'advisory.updated',
    category => 'data',
    target_type => 'advisory',
    record_id => v_row."id"::text,
    target_label => v_row."tracking_id",
    summary => 'advisory changed',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'status', v_row."status", 'revision', v_row."revision")
  );
  end if;
  delete from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id";
  insert into "better_supabase"."advisory_vulnerabilities" ("tenant_id", "advisory_id", "vulnerability_id")
  select v_row."tenant_id", v_row."id", i from (select distinct unnest(v_ids) as i) d;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('vulnerabilityIds', to_jsonb(array(select distinct unnest(v_ids))));
exception when unique_violation then
  raise exception 'another advisory of this organization has this tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

-- Publishes an advisory as interim or final, or publishes a new revision of one
-- already published. The CSAF document version and revision history advance on
-- every call, and the document as published is kept as an immutable revision
-- that get_published_advisory serves. A final advisory can't go back to
-- interim. Needs advisories.publish.
create or replace function "better_supabase"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_revision integer;
  v_now timestamptz := now();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (publish_advisory.tenant is not null and coalesce(better_supabase.can('tenant', publish_advisory.tenant, 'advisories.publish'), false))) then
    raise exception 'not allowed to publish advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(publish_advisory.status, '') not in ('interim', 'final') then
    raise exception 'status must be interim or final' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(publish_advisory.note) > 1000 then
    raise exception 'note is at most 1000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."advisories" y
  where y."id" = publish_advisory.advisory_id and y."tenant_id" = publish_advisory.tenant
  for update;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if v_old."status" = 'final' and publish_advisory.status = 'interim' then
    raise exception 'a final advisory can''t go back to interim' using errcode = '55000', hint = 'ADVISORY_FINAL';
  end if;
  if not exists (select 1 from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_old."tenant_id" and k."advisory_id" = v_old."id") then
    raise exception 'an advisory needs at least one vulnerability before it is published' using errcode = '55000', hint = 'ADVISORY_EMPTY';
  end if;
  v_revision := v_old."revision" + 1;
  update "better_supabase"."advisories" y set
    "status" = publish_advisory.status,
    "revision" = v_revision,
    "initial_release_at" = coalesce(y."initial_release_at", v_now),
    "current_release_at" = v_now,
    "revision_history" = y."revision_history" || jsonb_build_array(jsonb_build_object(
      'number', v_revision::text,
      'date', to_jsonb(v_now),
      'summary', coalesce(nullif(trim(publish_advisory.note), ''), case when y."initial_release_at" is null then 'Initial release' else 'Revised' end))),
    "updated_at" = v_now
  where y."id" = v_old."id"
  returning * into v_row;
  insert into "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision", "document", "published_by", "published_at")
  values (v_row."tenant_id", v_row."id", v_revision, jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id")), (select auth.uid()), v_now);
  perform "better_supabase".emit_event(
    'advisory.published',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'status', v_row."status", 'revision', v_row."revision"),
    'advisories/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/advisories'
  );
  perform better_supabase.audit_event(
    event_type => 'advisory.published',
    category => 'data',
    target_type => 'advisory',
    record_id => v_row."id"::text,
    target_label => v_row."tracking_id",
    summary => 'advisory published',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'status', v_row."status", 'revision', v_row."revision")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

-- The organization's advisories, the newest first, optionally of one status.
create or replace function "better_supabase"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisories.tenant is not null and coalesce(better_supabase.can('tenant', list_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisories" y
    where y."tenant_id" = list_advisories.tenant
      and (list_advisories.status is null or y."status" = list_advisories.status)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisories"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_advisories"(uuid, text) to authenticated, service_role;

-- One advisory with the ids of the vulnerabilities it covers.
create or replace function "better_supabase"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (get_advisory.tenant is not null and coalesce(better_supabase.can('tenant', get_advisory.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."advisories" y
  where y."id" = get_advisory.advisory_id and y."tenant_id" = get_advisory.tenant;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'revisionHistory', v_row."revision_history",
    'vulnerabilityIds', coalesce((select jsonb_agg(k."vulnerability_id") from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."get_advisory"(uuid, uuid) to authenticated, service_role;

-- A published advisory as it was published: the snapshot of its latest
-- revision, or of revision when given, with everything a CSAF document needs.
-- Edits after publication change the draft, never this. An advisory published
-- before revisions were kept is read live until its next publication. Service
-- role only, for the public /.well-known/csaf handler.

create or replace function "better_supabase"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_document jsonb;
begin
  select * into v_row from "better_supabase"."advisories" y
  where y."tenant_id" = get_published_advisory.tenant and y."tracking_id" = get_published_advisory.tracking_id
    and y."initial_release_at" is not null;
  if not found then
    raise exception 'no such published advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select z."document" into v_document from "better_supabase"."advisory_revisions" z
  where z."tenant_id" = v_row."tenant_id" and z."advisory_id" = v_row."id"
    and (get_published_advisory.revision is null or z."revision" = get_published_advisory.revision)
  order by z."revision" desc
  limit 1;
  if v_document is not null then
    return v_document;
  end if;
  if get_published_advisory.revision is not null and get_published_advisory.revision <> v_row."revision" then
    raise exception 'no such revision of this advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) to service_role;

-- The published advisories for the CSAF index, the newest release first, as
-- their latest revision has them.
create or replace function "better_supabase"."list_published_advisories"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'trackingId', y."tracking_id", 'title', coalesce(z."document" ->> 'title', y."title"),
      'status', coalesce(z."document" ->> 'status', y."status"), 'version', coalesce(z."revision", y."revision"),
      'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', coalesce(z."published_at", y."current_release_at")
    ) order by coalesce(z."published_at", y."current_release_at") desc)
    from "better_supabase"."advisories" y
    left join lateral (
      select w.* from "better_supabase"."advisory_revisions" w
      where w."tenant_id" = y."tenant_id" and w."advisory_id" = y."id"
      order by w."revision" desc
      limit 1
    ) z on true
    where y."tenant_id" = list_published_advisories.tenant and y."initial_release_at" is not null
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."list_published_advisories"(uuid) to service_role;

-- The organization's advisories as a keyset page, newest first (ADR 1077). filters is { status, severity, productId (each a value or a list), search (title, tracking id, summary), sort (createdAt, trackingId, title), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_advisories.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_advisories.tenant is not null and coalesce(better_supabase.can('tenant', page_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (y."status"::text)::text when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'trackingId', 'title') then
    raise exception 'sort is one of createdAt, trackingId, title' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."tracking_id" >= (v_after ->> 0)::text
          and (
            (y."tracking_id" > (v_after ->> 0)::text)
            or (y."tracking_id" = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."tracking_id" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."tracking_id", y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."tracking_id" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          lower(y."title") >= (v_after ->> 0)::text
          and (
            (lower(y."title") > (v_after ->> 0)::text)
            or (lower(y."title") = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(y."title") asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (lower(y."title"), y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(y."title") desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_advisories"(uuid, jsonb) to authenticated, service_role;

-- The tracked vulnerabilities as a keyset page, by id (ADR 1077). filters is { severity (a value or a list), kev (true keeps exploited ones), search (id, summary), sort (vulnId, cvssScore, epssScore), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_vulnerabilities.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', page_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('severity') then
      raise exception 'facet is one of severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('vulnId', 'cvssScore', 'epssScore') then
    raise exception 'sort is one of vulnId, cvssScore, epssScore' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."cvss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."cvss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."cvss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."cvss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."cvss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."cvss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."epss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."epss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."epss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."epss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."epss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."epss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."advisory_products" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_products" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_products" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_products" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_product_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_product_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_product_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_product_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sbom_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sbom_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sbom_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sbom_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vex_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vex_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vex_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vex_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisories" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisories" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisories" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisories" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_revisions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_revisions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_revisions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_revisions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."advisory_products"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vulnerabilities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vex_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."advisories"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.advisories deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"advisory","event_prefix":"advisory"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.advisory_products deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"advisory_product","event_prefix":"advisory_product","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.advisory_product_versions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"advisory_product_version","event_prefix":"advisory_product_version"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.sbom_components deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"sbom_component","event_prefix":"sbom_component"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.vulnerabilities deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"vulnerability","event_prefix":"vulnerability"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.vex_statements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"vex_statement","event_prefix":"vex_statement"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.advisory_vulnerabilities deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"advisory_vulnerability","event_prefix":"advisory_vulnerability"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.advisory_revisions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"advisory_revision","event_prefix":"advisory_revision"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block-data advisories
-- @bsb-hash sha256:094b7d1f5a897653ebe15e328532177af1785e66afc5a320404d736edb77b705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('advisories', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block advisories@1 managed
-- @bsb-hash sha256:4d8880d89d3eb73bedf0e7516a054ff0cab892c1cfb18d77d8160382541c54c2
-- Security advisories for a software vendor: products and versions with CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV catalog on a schedule, OpenVEX statements per version, and CSAF 2.0 advisories with a /.well-known/csaf handler, linked to incidents and risks through relations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Security advisories for a software vendor: products and versions with their
-- CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV
-- catalog, OpenVEX statements per version and CSAF 2.0 advisories.

create table "app_private"."advisory_products" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- Names the product in OpenVEX and CSAF documents.
  "key" text not null constraint bsb_advisory_products_key_check check ("key" ~ '^[a-z0-9][a-z0-9._-]{0,62}$'),
  "name" text not null constraint bsb_advisory_products_name_check check (length("name") >= 1 and length("name") <= 200),
  "vendor" text constraint bsb_advisory_products_vendor_check check ("vendor" is null or length("vendor") <= 200),
  "description" text constraint bsb_advisory_products_description_check check ("description" is null or length("description") <= 5000),
  -- The OpenVEX document version: one more each time a statement changes.
  "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check check ("vex_version" >= 0),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisory_products_key_idx" on "app_private"."advisory_products" ("tenant_id", "key");
alter table "app_private"."advisory_products" enable row level security;
revoke all on "app_private"."advisory_products" from public, anon, authenticated;
grant select on "app_private"."advisory_products" to authenticated;
grant all on "app_private"."advisory_products" to service_role;
create policy bsb_advisory_products_read on "app_private"."advisory_products"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "app_private"."advisory_product_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  "version" text not null constraint bsb_advisory_product_versions_version_check check (length("version") >= 1 and length("version") <= 100),
  "released_at" timestamptz,
  "end_of_support_at" timestamptz,
  -- The BOM the components came from: its serial (a CycloneDX urn:uuid or
  -- an SPDX id) and its format version.
  "sbom_serial" text,
  "sbom_spec" text,
  "sbom_component_count" integer not null default 0,
  "sbom_imported_at" timestamptz,
  "created_at" timestamptz not null default now()
);
create unique index "advisory_product_versions_product_idx" on "app_private"."advisory_product_versions" ("tenant_id", "product_id", "version");
alter table "app_private"."advisory_product_versions" enable row level security;
revoke all on "app_private"."advisory_product_versions" from public, anon, authenticated;
grant select on "app_private"."advisory_product_versions" to authenticated;
grant all on "app_private"."advisory_product_versions" to service_role;
create policy bsb_advisory_product_versions_read on "app_private"."advisory_product_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "app_private"."sbom_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "version_id" uuid not null,
  "bom_ref" text,
  "component_type" text not null default 'library',
  "name" text not null constraint bsb_sbom_components_name_check check (length("name") >= 1 and length("name") <= 500),
  "component_version" text,
  "purl" text,
  -- The purl without version, qualifiers and subpath, which vulnerabilities match on.
  "package_purl" text,
  "cpe" text,
  "supplier" text,
  "licenses" text[] not null default '{}',
  "hashes" jsonb not null default '[]'
);
create index "sbom_components_version_idx" on "app_private"."sbom_components" ("tenant_id", "version_id");
create index "sbom_components_package_idx" on "app_private"."sbom_components" ("tenant_id", "package_purl") where "package_purl" is not null;
alter table "app_private"."sbom_components" enable row level security;
revoke all on "app_private"."sbom_components" from public, anon, authenticated;
grant select on "app_private"."sbom_components" to authenticated;
grant all on "app_private"."sbom_components" to service_role;
create policy bsb_sbom_components_read on "app_private"."sbom_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "app_private"."vulnerabilities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "vuln_id" text not null constraint bsb_vulnerabilities_vuln_id_check check ("vuln_id" ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$'),
  "aliases" text[] not null default '{}',
  "summary" text constraint bsb_vulnerabilities_summary_check check ("summary" is null or length("summary") <= 1000),
  "details" text constraint bsb_vulnerabilities_details_check check ("details" is null or length("details") <= 20000),
  "cvss_vector" text constraint bsb_vulnerabilities_cvss_vector_check check ("cvss_vector" is null or length("cvss_vector") <= 300),
  "cvss_version" text constraint bsb_vulnerabilities_cvss_version_check check ("cvss_version" is null or "cvss_version" in ('3.0', '3.1', '4.0')),
  "cvss_score" numeric(3, 1) constraint bsb_vulnerabilities_cvss_score_check check ("cvss_score" is null or "cvss_score" >= 0 and "cvss_score" <= 10),
  "severity" text constraint bsb_vulnerabilities_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "epss_score" numeric(6, 5) constraint bsb_vulnerabilities_epss_score_check check ("epss_score" is null or "epss_score" >= 0 and "epss_score" <= 1),
  "epss_percentile" numeric(6, 5) constraint bsb_vulnerabilities_epss_percentile_check check ("epss_percentile" is null or "epss_percentile" >= 0 and "epss_percentile" <= 1),
  "epss_date" date,
  "kev" boolean not null default false,
  "kev_added_on" date,
  "kev_due_on" date,
  "kev_ransomware" boolean not null default false,
  -- Package URLs without a version, from OSV; exposure matches components on them.
  "affected_purls" text[] not null default '{}',
  "reference_links" jsonb not null default '[]',
  "published_at" timestamptz,
  "modified_at" timestamptz,
  "enriched_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vulnerabilities_vuln_idx" on "app_private"."vulnerabilities" ("tenant_id", "vuln_id");
create index "vulnerabilities_purls_idx" on "app_private"."vulnerabilities" using gin ("affected_purls");
create index "vulnerabilities_due_idx" on "app_private"."vulnerabilities" ("enriched_at" nulls first);
alter table "app_private"."vulnerabilities" enable row level security;
revoke all on "app_private"."vulnerabilities" from public, anon, authenticated;
grant select on "app_private"."vulnerabilities" to authenticated;
grant all on "app_private"."vulnerabilities" to service_role;
create policy bsb_vulnerabilities_read on "app_private"."vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "app_private"."vex_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  -- Null: the statement covers every version of the product.
  "version_id" uuid,
  "vulnerability_id" uuid not null,
  "status" text not null constraint bsb_vex_statements_status_check check ("status" in ('not_affected', 'affected', 'fixed', 'under_investigation')),
  "justification" text constraint bsb_vex_statements_justification_check check ("justification" is null or "justification" in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')),
  "impact_statement" text constraint bsb_vex_statements_impact_statement_check check ("impact_statement" is null or length("impact_statement") <= 5000),
  "action_statement" text constraint bsb_vex_statements_action_statement_check check ("action_statement" is null or length("action_statement") <= 5000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vex_statements_scope_idx" on "app_private"."vex_statements" ("tenant_id", "product_id", "vulnerability_id", coalesce("version_id", '00000000-0000-0000-0000-000000000000'::uuid));
alter table "app_private"."vex_statements" enable row level security;
revoke all on "app_private"."vex_statements" from public, anon, authenticated;
grant select on "app_private"."vex_statements" to authenticated;
grant all on "app_private"."vex_statements" to service_role;
create policy bsb_vex_statements_read on "app_private"."vex_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "app_private"."advisories" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The CSAF tracking id, such as ACME-SA-2026-001.
  "tracking_id" text not null constraint bsb_advisories_tracking_id_check check ("tracking_id" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$'),
  "title" text not null constraint bsb_advisories_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_advisories_summary_check check ("summary" is null or length("summary") <= 10000),
  "product_id" uuid not null,
  "severity" text constraint bsb_advisories_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "status" text not null default 'draft' constraint bsb_advisories_status_check check ("status" in ('draft', 'interim', 'final')),
  -- The CSAF document version: 0 for a draft, then one more per publication.
  "revision" integer not null default 0 constraint bsb_advisories_revision_check check ("revision" >= 0),
  "initial_release_at" timestamptz,
  "current_release_at" timestamptz,
  -- [{ number, date, summary }], one entry per publication.
  "revision_history" jsonb not null default '[]' constraint bsb_advisories_revision_history_check check (jsonb_typeof("revision_history") = 'array'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisories_tracking_idx" on "app_private"."advisories" ("tenant_id", "tracking_id");
create index "advisories_status_idx" on "app_private"."advisories" ("tenant_id", "status", "created_at" desc);
alter table "app_private"."advisories" enable row level security;
revoke all on "app_private"."advisories" from public, anon, authenticated;
grant select on "app_private"."advisories" to authenticated;
grant all on "app_private"."advisories" to service_role;
create policy bsb_advisories_read on "app_private"."advisories"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "app_private"."advisory_vulnerabilities" (
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "vulnerability_id" uuid not null,
  "created_at" timestamptz not null default now(),
  primary key ("advisory_id", "vulnerability_id")
);
create index "advisory_vulnerabilities_vuln_idx" on "app_private"."advisory_vulnerabilities" ("tenant_id", "vulnerability_id");
alter table "app_private"."advisory_vulnerabilities" enable row level security;
revoke all on "app_private"."advisory_vulnerabilities" from public, anon, authenticated;
grant select on "app_private"."advisory_vulnerabilities" to authenticated;
grant all on "app_private"."advisory_vulnerabilities" to service_role;
create policy bsb_advisory_vulnerabilities_read on "app_private"."advisory_vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- One immutable snapshot of the CSAF document per publication: the public
-- handler serves these, so a later edit of the draft never changes what was
-- published. A new publication adds a revision.
create table "app_private"."advisory_revisions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "revision" integer not null constraint bsb_advisory_revisions_revision_check check ("revision" >= 1),
  "document" jsonb not null constraint bsb_advisory_revisions_document_check check (jsonb_typeof("document") = 'object'),
  "published_by" uuid,
  "published_at" timestamptz not null default now(),
  unique ("advisory_id", "revision")
);
create index "advisory_revisions_tenant_idx" on "app_private"."advisory_revisions" ("tenant_id", "advisory_id", "revision" desc);
alter table "app_private"."advisory_revisions" enable row level security;
revoke all on "app_private"."advisory_revisions" from public, anon, authenticated;
grant select on "app_private"."advisory_revisions" to authenticated;
grant all on "app_private"."advisory_revisions" to service_role;
create policy bsb_advisory_revisions_read on "app_private"."advisory_revisions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));
create or replace function "app_private"."keep_advisory_revision"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a published revision can''t change; publish a new one' using errcode = '55000', hint = 'ADVISORY_REVISION_IMMUTABLE';
end;
$$;
revoke execute on function "app_private"."keep_advisory_revision"() from public, anon, authenticated;
create trigger "bsb_advisory_revision_immutable" before update on "app_private"."advisory_revisions"
  for each row execute function "app_private"."keep_advisory_revision"();


-- The organization's products, the newest first.
create or replace function "app_private"."list_advisory_products"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisory_products.tenant is not null and coalesce(better_supabase.can('tenant', list_advisory_products.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'key', y."key", 'name', y."name", 'vendor', y."vendor", 'description', y."description", 'vexVersion', y."vex_version", 'archivedAt', y."archived_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "app_private"."advisory_products" y where y."tenant_id" = list_advisory_products.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_advisory_products"(uuid) from public, anon;
grant execute on function "app_private"."list_advisory_products"(uuid) to authenticated, service_role;

-- Creates a product or, with product_id, changes one. The key is lowercase
-- letters, digits, dots, dashes and underscores; it names the product in OpenVEX
-- and CSAF documents. archived true takes the product off the lists.
create or replace function "app_private"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisory_products";
  v_old "app_private"."advisory_products";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory_product.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory_product.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory_product.key, '') !~ '^[a-z0-9][a-z0-9._-]{0,62}$' then
    raise exception 'key must be lowercase letters, digits, dots, dashes and underscores, 1 to 63 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory_product.name)), 0) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_advisory_product.vendor) > 200 or length(upsert_advisory_product.description) > 5000 then
    raise exception 'vendor is at most 200 characters and description at most 5000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory_product.product_id is not null then
    select * into v_old from "app_private"."advisory_products" y
    where y."id" = upsert_advisory_product.product_id and y."tenant_id" = upsert_advisory_product.tenant
    for update;
    if not found then
      raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
  end if;
  if v_old."id" is null then
    insert into "app_private"."advisory_products" ("tenant_id", "key", "name", "vendor", "description", "created_by")
    values (upsert_advisory_product.tenant, upsert_advisory_product.key, trim(upsert_advisory_product.name), nullif(trim(upsert_advisory_product.vendor), ''), nullif(trim(upsert_advisory_product.description), ''), (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "app_private"."advisory_products" y set
      "key" = upsert_advisory_product.key,
      "name" = trim(upsert_advisory_product.name),
      "vendor" = nullif(trim(upsert_advisory_product.vendor), ''),
      "description" = nullif(trim(upsert_advisory_product.description), ''),
      "archived_at" = case
        when upsert_advisory_product.archived is null then y."archived_at"
        when upsert_advisory_product.archived then coalesce(y."archived_at", now())
        else null end,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'vendor', v_row."vendor", 'description', v_row."description", 'vexVersion', v_row."vex_version", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'another product of this organization has this key' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "app_private"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "app_private"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Adds a version to a product. Versions are free text, such as 2.4.1.
create or replace function "app_private"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisory_product_versions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_product_version.tenant is not null and coalesce(better_supabase.can('tenant', create_product_version.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(length(trim(create_product_version.version)), 0) not between 1 and 100 then
    raise exception 'version must be 1 to 100 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "app_private"."advisory_products" y
    where y."id" = create_product_version.product_id and y."tenant_id" = create_product_version.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  insert into "app_private"."advisory_product_versions" ("tenant_id", "product_id", "version", "released_at", "end_of_support_at")
  values (create_product_version.tenant, create_product_version.product_id, trim(create_product_version.version), create_product_version.released_at, create_product_version.end_of_support_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
exception when unique_violation then
  raise exception 'this product already has this version' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "app_private"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "app_private"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

-- The versions of a product, the newest first.
create or replace function "app_private"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_product_versions.tenant is not null and coalesce(better_supabase.can('tenant', list_product_versions.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'productId', y."product_id", 'version', y."version", 'releasedAt', y."released_at", 'endOfSupportAt', y."end_of_support_at", 'sbomSerial', y."sbom_serial", 'sbomSpec', y."sbom_spec", 'sbomComponents', y."sbom_component_count", 'sbomImportedAt', y."sbom_imported_at", 'createdAt', y."created_at") order by y."created_at" desc, y."version")
    from "app_private"."advisory_product_versions" y
    where y."tenant_id" = list_product_versions.tenant and y."product_id" = list_product_versions.product_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "app_private"."list_product_versions"(uuid, uuid) to authenticated, service_role;

-- Replaces the components of a version with a parsed SBOM. components
-- is [{ bomRef, type, name, version, purl, cpe, supplier, licenses, hashes }];
-- the TypeScript client parses the document, this function validates and stores
-- the result. package_purl is the purl without version, qualifiers and subpath,
-- the key vulnerabilities match on.
create or replace function "app_private"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisory_product_versions";
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (import_sbom.tenant is not null and coalesce(better_supabase.can('tenant', import_sbom.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(import_sbom.components) is distinct from 'array' or jsonb_array_length(import_sbom.components) > 20000 then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(import_sbom.components) e
    where jsonb_typeof(e) <> 'object' or coalesce(length(trim(e ->> 'name')), 0) not between 1 and 500
      or length(e ->> 'purl') > 2000 or length(e ->> 'version') > 200
      or (e ? 'licenses' and jsonb_typeof(e -> 'licenses') <> 'array')
      or (e ? 'hashes' and jsonb_typeof(e -> 'hashes') <> 'array')
  ) then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_row from "app_private"."advisory_product_versions" y
  where y."id" = import_sbom.version_id and y."tenant_id" = import_sbom.tenant
  for update;
  if not found then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  delete from "app_private"."sbom_components" z where z."tenant_id" = import_sbom.tenant and z."version_id" = import_sbom.version_id;
  insert into "app_private"."sbom_components" ("tenant_id", "version_id", "bom_ref", "component_type", "name", "component_version", "purl", "package_purl", "cpe", "supplier", "licenses", "hashes")
  select import_sbom.tenant, import_sbom.version_id,
    nullif(e ->> 'bomRef', ''), coalesce(nullif(e ->> 'type', ''), 'library'), trim(e ->> 'name'),
    nullif(e ->> 'version', ''), nullif(e ->> 'purl', ''),
    case when nullif(e ->> 'purl', '') is null then null
      else regexp_replace(regexp_replace(e ->> 'purl', '[?#].*$', ''), '@[^@/]*$', '') end,
    nullif(e ->> 'cpe', ''), nullif(e ->> 'supplier', ''),
    case when jsonb_typeof(e -> 'licenses') = 'array' then array(select jsonb_array_elements_text(e -> 'licenses')) else '{}'::text[] end,
    case when jsonb_typeof(e -> 'hashes') = 'array' then e -> 'hashes' else '[]'::jsonb end
  from jsonb_array_elements(import_sbom.components) e;
  get diagnostics v_count = row_count;
  update "app_private"."advisory_product_versions" y set
    "sbom_serial" = nullif(import_sbom.serial_number, ''),
    "sbom_spec" = nullif(import_sbom.spec_version, ''),
    "sbom_component_count" = v_count,
    "sbom_imported_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "app_private"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

-- The components of a version by name.
create or replace function "app_private"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_sbom_components.tenant is not null and coalesce(better_supabase.can('tenant', list_sbom_components.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'bomRef', t."bom_ref", 'type', t."component_type", 'name', t."name", 'version', t."component_version", 'purl', t."purl", 'cpe', t."cpe", 'supplier', t."supplier", 'licenses', to_jsonb(t."licenses"), 'hashes', t."hashes") order by t."name", t."component_version")
    from (
      select z.* from "app_private"."sbom_components" z
      where z."tenant_id" = list_sbom_components.tenant and z."version_id" = list_sbom_components.version_id
      order by z."name", z."component_version"
      limit least(greatest(coalesce(list_sbom_components.max_count, 1000), 1), 5000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "app_private"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

-- Registers a vulnerability the organization tracks, or changes what a person
-- entered. A null argument keeps the stored value. cvss_version is 3.0, 3.1 or
-- 4.0; the TypeScript client parses the vector and passes the version and score.
create or replace function "app_private"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."vulnerabilities";
  v_old "app_private"."vulnerabilities";
  v_id text := case when upper(trim(upsert_vulnerability.vuln_id)) like 'CVE-%' then upper(trim(upsert_vulnerability.vuln_id)) else trim(upsert_vulnerability.vuln_id) end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vulnerability.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vulnerability.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(v_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$' then
    raise exception 'vuln_id must be a CVE, GHSA or other vulnerability id of 3 to 128 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vulnerability.summary) > 1000 or length(upsert_vulnerability.details) > 20000 or length(upsert_vulnerability.cvss_vector) > 300 then
    raise exception 'summary is at most 1000 characters, details 20000 and the CVSS vector 300' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_version is not null and upsert_vulnerability.cvss_version not in ('3.0', '3.1', '4.0') then
    raise exception 'cvss_version must be 3.0, 3.1 or 4.0' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_score is not null and upsert_vulnerability.cvss_score not between 0 and 10 then
    raise exception 'cvss_score must be between 0 and 10' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "app_private"."vulnerabilities" y
  where y."tenant_id" = upsert_vulnerability.tenant and y."vuln_id" = v_id
  for update;
  if v_old."id" is null then
    insert into "app_private"."vulnerabilities" ("tenant_id", "vuln_id", "summary", "details", "aliases", "cvss_vector", "cvss_version", "cvss_score", "severity", "affected_purls")
    values (upsert_vulnerability.tenant, v_id, nullif(trim(upsert_vulnerability.summary), ''), nullif(trim(upsert_vulnerability.details), ''),
      coalesce(upsert_vulnerability.aliases, '{}'::text[]), upsert_vulnerability.cvss_vector, upsert_vulnerability.cvss_version, upsert_vulnerability.cvss_score,
      (case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), coalesce(upsert_vulnerability.affected_purls, '{}'::text[]))
    returning * into v_row;
    null;
  else
    update "app_private"."vulnerabilities" y set
      "summary" = coalesce(nullif(trim(upsert_vulnerability.summary), ''), y."summary"),
      "details" = coalesce(nullif(trim(upsert_vulnerability.details), ''), y."details"),
      "aliases" = coalesce(upsert_vulnerability.aliases, y."aliases"),
      "cvss_vector" = coalesce(upsert_vulnerability.cvss_vector, y."cvss_vector"),
      "cvss_version" = coalesce(upsert_vulnerability.cvss_version, y."cvss_version"),
      "cvss_score" = coalesce(upsert_vulnerability.cvss_score, y."cvss_score"),
      "severity" = coalesce((case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), y."severity"),
      "affected_purls" = coalesce(upsert_vulnerability.affected_purls, y."affected_purls"),
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "app_private"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

-- Stores what the vulnerability feed found for a tracked vulnerability: OSV
-- fields, the EPSS score and the CISA KEV entry. enrichment is { summary,
-- details, aliases, affectedPurls, cvssVector, cvssVersion, cvssScore, severity,
-- publishedAt, modifiedAt, epss: { score, percentile, date }, kev: { addedOn,
-- dueOn, ransomware }, references }. A summary or details a person wrote stay;
-- every other key replaces the stored value when it is present.
create or replace function "app_private"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."vulnerabilities";
  v_old "app_private"."vulnerabilities";
  e jsonb := coalesce(record_vulnerability_enrichment.enrichment, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (record_vulnerability_enrichment.tenant is not null and coalesce(better_supabase.can('tenant', record_vulnerability_enrichment.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(e) <> 'object' then
    raise exception 'enrichment must be an object' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "app_private"."vulnerabilities" y
  where y."tenant_id" = record_vulnerability_enrichment.tenant and y."vuln_id" = record_vulnerability_enrichment.vuln_id
  for update;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  update "app_private"."vulnerabilities" y set
    "summary" = coalesce(y."summary", left(nullif(trim(e ->> 'summary'), ''), 1000)),
    "details" = coalesce(y."details", left(nullif(trim(e ->> 'details'), ''), 20000)),
    "aliases" = case when jsonb_typeof(e -> 'aliases') = 'array'
      then (select coalesce(array_agg(distinct a order by a), '{}'::text[]) from unnest(y."aliases" || array(select jsonb_array_elements_text(e -> 'aliases'))) a)
      else y."aliases" end,
    "affected_purls" = case when jsonb_typeof(e -> 'affectedPurls') = 'array'
      then array(select jsonb_array_elements_text(e -> 'affectedPurls'))
      else y."affected_purls" end,
    "cvss_vector" = coalesce(e ->> 'cvssVector', y."cvss_vector"),
    "cvss_version" = coalesce(e ->> 'cvssVersion', y."cvss_version"),
    "cvss_score" = coalesce((e ->> 'cvssScore')::numeric, y."cvss_score"),
    "severity" = coalesce(e ->> 'severity', (case when (e ->> 'cvssScore')::numeric is null then null when (e ->> 'cvssScore')::numeric = 0 then 'none' when (e ->> 'cvssScore')::numeric < 4 then 'low' when (e ->> 'cvssScore')::numeric < 7 then 'medium' when (e ->> 'cvssScore')::numeric < 9 then 'high' else 'critical' end), y."severity"),
    "published_at" = coalesce((e ->> 'publishedAt')::timestamptz, y."published_at"),
    "modified_at" = coalesce((e ->> 'modifiedAt')::timestamptz, y."modified_at"),
    "epss_score" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'score')::numeric else y."epss_score" end,
    "epss_percentile" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'percentile')::numeric else y."epss_percentile" end,
    "epss_date" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'date')::date else y."epss_date" end,
    "kev" = y."kev" or jsonb_typeof(e -> 'kev') = 'object',
    "kev_added_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'addedOn')::date else y."kev_added_on" end,
    "kev_due_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'dueOn')::date else y."kev_due_on" end,
    "kev_ransomware" = case when jsonb_typeof(e -> 'kev') = 'object' then coalesce((e -> 'kev' ->> 'ransomware')::boolean, false) else y."kev_ransomware" end,
    "reference_links" = case when jsonb_typeof(e -> 'references') = 'array' then e -> 'references' else y."reference_links" end,
    "enriched_at" = now(),
    "updated_at" = now()
  where y."id" = v_old."id"
  returning * into v_row;
  null;
  if v_row."kev" and not v_old."kev" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
  raise exception 'enrichment holds a number or date that doesn''t parse' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "app_private"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

-- The vulnerabilities to enrich next, never enriched first: { organizationId,
-- vulnId } rows for a cron. The service role may pass a null tenant to cover
-- every organization. stale_after defaults to one day.
create or replace function "app_private"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (vulnerabilities_due.tenant is not null and coalesce(better_supabase.can('tenant', vulnerabilities_due.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', t."tenant_id", 'vulnId', t."vuln_id") order by t."enriched_at" nulls first, t."vuln_id")
    from (
      select y.* from "app_private"."vulnerabilities" y
      where (vulnerabilities_due.tenant is null or y."tenant_id" = vulnerabilities_due.tenant)
        and (y."enriched_at" is null or y."enriched_at" < now() - coalesce(vulnerabilities_due.stale_after, interval '1 day'))
      order by y."enriched_at" nulls first, y."vuln_id"
      limit least(greatest(coalesce(vulnerabilities_due.max_count, 25), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "app_private"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

-- The tracked vulnerabilities: exploited ones first, then the likeliest to be
-- exploited (EPSS), then the highest CVSS score.
create or replace function "app_private"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', list_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'organizationId', t."tenant_id", 'vulnId', t."vuln_id", 'aliases', to_jsonb(t."aliases"), 'summary', t."summary", 'details', t."details", 'cvssVector', t."cvss_vector", 'cvssVersion', t."cvss_version", 'cvssScore', t."cvss_score", 'severity', t."severity", 'epssScore', t."epss_score", 'epssPercentile', t."epss_percentile", 'epssDate', t."epss_date", 'kev', t."kev", 'kevAddedOn', t."kev_added_on", 'kevDueOn', t."kev_due_on", 'kevRansomware', t."kev_ransomware", 'affectedPurls', to_jsonb(t."affected_purls"), 'references', t."reference_links", 'publishedAt', t."published_at", 'modifiedAt', t."modified_at", 'enrichedAt', t."enriched_at", 'createdAt', t."created_at", 'updatedAt', t."updated_at") order by t."kev" desc, t."epss_score" desc nulls last, t."cvss_score" desc nulls last, t."vuln_id")
    from (
      select y.* from "app_private"."vulnerabilities" y
      where y."tenant_id" = list_vulnerabilities.tenant
        and (not coalesce(list_vulnerabilities.kev_only, false) or y."kev")
      order by y."kev" desc, y."epss_score" desc nulls last, y."cvss_score" desc nulls last, y."vuln_id"
      limit least(greatest(coalesce(list_vulnerabilities.max_count, 200), 1), 1000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "app_private"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

-- The tracked vulnerabilities that match components of a version by package,
-- with the product's VEX status for each. A version without its own statement
-- falls back to the statement for every version. Matching is by package, not by
-- affected version range, so each row is a candidate to triage.
create or replace function "app_private"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (version_exposure.tenant is not null and coalesce(better_supabase.can('tenant', version_exposure.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "app_private"."advisory_product_versions" y
    where y."id" = version_exposure.version_id and y."tenant_id" = version_exposure.tenant
  ) then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'vulnerabilityId', t.vulnerability_id, 'vulnId', t.vuln_id, 'severity', t.severity, 'cvssScore', t.cvss_score,
      'epssScore', t.epss_score, 'kev', t.kev, 'componentId', t.component_id, 'componentName', t.component_name,
      'componentVersion', t.component_version, 'purl', t.purl, 'vexStatus', t.vex_status
    ) order by t.kev desc, t.cvss_score desc nulls last, t.vuln_id, t.component_name)
    from (
      select y."id" as vulnerability_id, y."vuln_id" as vuln_id, y."severity" as severity,
        y."cvss_score" as cvss_score, y."epss_score" as epss_score, y."kev" as kev,
        z."id" as component_id, z."name" as component_name, z."component_version" as component_version,
        z."purl" as purl,
        (select w."status" from "app_private"."vex_statements" w
          where w."tenant_id" = y."tenant_id" and w."vulnerability_id" = y."id"
            and w."product_id" = ver."product_id"
            and (w."version_id" = ver."id" or w."version_id" is null)
          order by (w."version_id" is null) limit 1) as vex_status
      from "app_private"."advisory_product_versions" ver
      join "app_private"."sbom_components" z on z."tenant_id" = ver."tenant_id" and z."version_id" = ver."id"
      join "app_private"."vulnerabilities" y on y."tenant_id" = ver."tenant_id" and z."package_purl" = any (y."affected_purls")
      where ver."id" = version_exposure.version_id and ver."tenant_id" = version_exposure.tenant
      limit 5000
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "app_private"."version_exposure"(uuid, uuid) to authenticated, service_role;

-- Sets the product's statement for a vulnerability, for one version or, with a
-- null version_id, for every version. not_affected needs a justification; the
-- other statuses take none. affected needs an action_statement, as OpenVEX
-- requires. A change raises the product's OpenVEX document version.
create or replace function "app_private"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."vex_statements";
  v_old "app_private"."vex_statements";
  v_vuln text;
  v_label text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vex_statement.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vex_statement.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_vex_statement.status, '') not in ('not_affected', 'affected', 'fixed', 'under_investigation') then
    raise exception 'status must be one of not_affected, affected, fixed, under_investigation' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'not_affected' and (upsert_vex_statement.justification is null and nullif(trim(upsert_vex_statement.impact_statement), '') is null) then
    raise exception 'not_affected needs a justification or an impact statement' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'affected' and nullif(trim(upsert_vex_statement.action_statement), '') is null then
    raise exception 'affected needs an action_statement: what users should do about it' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.justification is not null and (upsert_vex_statement.status <> 'not_affected' or upsert_vex_statement.justification not in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')) then
    raise exception 'a justification applies to not_affected and is one of the OpenVEX justifications' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vex_statement.impact_statement) > 5000 or length(upsert_vex_statement.action_statement) > 5000 then
    raise exception 'impact_statement and action_statement are at most 5000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "app_private"."advisory_products" y
    where y."id" = upsert_vex_statement.product_id and y."tenant_id" = upsert_vex_statement.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select y."vuln_id" into v_vuln from "app_private"."vulnerabilities" y
  where y."id" = upsert_vex_statement.vulnerability_id and y."tenant_id" = upsert_vex_statement.tenant;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_vex_statement.version_id is not null and not exists (
    select 1 from "app_private"."advisory_product_versions" y
    where y."id" = upsert_vex_statement.version_id and y."tenant_id" = upsert_vex_statement.tenant
      and y."product_id" = upsert_vex_statement.product_id
  ) then
    raise exception 'no such version of this product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select * into v_old from "app_private"."vex_statements" w
  where w."tenant_id" = upsert_vex_statement.tenant and w."product_id" = upsert_vex_statement.product_id
    and w."vulnerability_id" = upsert_vex_statement.vulnerability_id
    and w."version_id" is not distinct from upsert_vex_statement.version_id
  for update;
  if v_old."id" is null then
    insert into "app_private"."vex_statements" ("tenant_id", "product_id", "version_id", "vulnerability_id", "status", "justification", "impact_statement", "action_statement", "created_by")
    values (upsert_vex_statement.tenant, upsert_vex_statement.product_id, upsert_vex_statement.version_id, upsert_vex_statement.vulnerability_id, upsert_vex_statement.status,
      upsert_vex_statement.justification, nullif(trim(upsert_vex_statement.impact_statement), ''), nullif(trim(upsert_vex_statement.action_statement), ''), (select auth.uid()))
    returning * into v_row;
  else
    update "app_private"."vex_statements" w set
      "status" = upsert_vex_statement.status,
      "justification" = upsert_vex_statement.justification,
      "impact_statement" = nullif(trim(upsert_vex_statement.impact_statement), ''),
      "action_statement" = nullif(trim(upsert_vex_statement.action_statement), ''),
      "updated_at" = now()
    where w."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null
    or (v_old."status", v_old."justification", v_old."impact_statement", v_old."action_statement")
      is distinct from (v_row."status", v_row."justification", v_row."impact_statement", v_row."action_statement") then
    update "app_private"."advisory_products" y set "vex_version" = y."vex_version" + 1
    where y."id" = v_row."product_id" and y."tenant_id" = v_row."tenant_id";
  end if;
  null;
  select y."version" into v_label from "app_private"."advisory_product_versions" y where y."id" = v_row."version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'version', v_label, 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status", 'justification', v_row."justification", 'impactStatement', v_row."impact_statement", 'actionStatement', v_row."action_statement", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "app_private"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

-- The product's statements, with the vulnerability id and version they name.
-- With version_id: the ones for that version and for every version.
create or replace function "app_private"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vex_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_vex_statements.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', w."id", 'organizationId', w."tenant_id", 'productId', w."product_id", 'versionId', w."version_id", 'version', ver."version", 'vulnerabilityId', w."vulnerability_id", 'vulnId', y."vuln_id", 'status', w."status", 'justification', w."justification", 'impactStatement', w."impact_statement", 'actionStatement', w."action_statement", 'createdBy', w."created_by", 'createdAt', w."created_at", 'updatedAt', w."updated_at") order by y."vuln_id", ver."version" nulls first)
    from "app_private"."vex_statements" w
    join "app_private"."vulnerabilities" y on y."id" = w."vulnerability_id" and y."tenant_id" = w."tenant_id"
    left join "app_private"."advisory_product_versions" ver on ver."id" = w."version_id"
    where w."tenant_id" = list_vex_statements.tenant and w."product_id" = list_vex_statements.product_id
      and (list_vex_statements.version_id is null or w."version_id" is null or w."version_id" = list_vex_statements.version_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "app_private"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

-- Creates a draft advisory about a product and the vulnerabilities it covers,
-- or, with advisory_id, changes one. The tracking id (the CSAF tracking.id,
-- such as ACME-SA-2026-001) can't change after the first publication.
create or replace function "app_private"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisories";
  v_old "app_private"."advisories";
  v_ids uuid[] := coalesce(upsert_advisory.vulnerability_ids, '{}'::uuid[]);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory.tracking_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$' then
    raise exception 'tracking_id must be 3 to 100 letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory.title)), 0) not between 1 and 300 or length(upsert_advisory.summary) > 10000 then
    raise exception 'title must be 1 to 300 characters and summary at most 10000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory.severity is not null and upsert_advisory.severity not in ('none', 'low', 'medium', 'high', 'critical') then
    raise exception 'severity must be one of none, low, medium, high, critical' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if cardinality(v_ids) > 500 then
    raise exception 'an advisory covers at most 500 vulnerabilities' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "app_private"."advisory_products" y
    where y."id" = upsert_advisory.product_id and y."tenant_id" = upsert_advisory.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if (select count(*) from "app_private"."vulnerabilities" y where y."tenant_id" = upsert_advisory.tenant and y."id" = any (v_ids))
    <> (select count(distinct i) from unnest(v_ids) i) then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_advisory.advisory_id is not null then
    select * into v_old from "app_private"."advisories" y
    where y."id" = upsert_advisory.advisory_id and y."tenant_id" = upsert_advisory.tenant
    for update;
    if not found then
      raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
    if v_old."initial_release_at" is not null and v_old."tracking_id" <> upsert_advisory.tracking_id then
      raise exception 'a published advisory keeps its tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "app_private"."advisories" ("tenant_id", "tracking_id", "title", "summary", "product_id", "severity", "created_by")
    values (upsert_advisory.tenant, upsert_advisory.tracking_id, trim(upsert_advisory.title), nullif(trim(upsert_advisory.summary), ''), upsert_advisory.product_id, upsert_advisory.severity, (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "app_private"."advisories" y set
      "tracking_id" = upsert_advisory.tracking_id,
      "title" = trim(upsert_advisory.title),
      "summary" = nullif(trim(upsert_advisory.summary), ''),
      "product_id" = upsert_advisory.product_id,
      "severity" = upsert_advisory.severity,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  delete from "app_private"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id";
  insert into "app_private"."advisory_vulnerabilities" ("tenant_id", "advisory_id", "vulnerability_id")
  select v_row."tenant_id", v_row."id", i from (select distinct unnest(v_ids) as i) d;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('vulnerabilityIds', to_jsonb(array(select distinct unnest(v_ids))));
exception when unique_violation then
  raise exception 'another advisory of this organization has this tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "app_private"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "app_private"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

-- Publishes an advisory as interim or final, or publishes a new revision of one
-- already published. The CSAF document version and revision history advance on
-- every call, and the document as published is kept as an immutable revision
-- that get_published_advisory serves. A final advisory can't go back to
-- interim. Needs advisories.publish.
create or replace function "app_private"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisories";
  v_old "app_private"."advisories";
  v_revision integer;
  v_now timestamptz := now();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (publish_advisory.tenant is not null and coalesce(better_supabase.can('tenant', publish_advisory.tenant, 'advisories.publish'), false))) then
    raise exception 'not allowed to publish advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(publish_advisory.status, '') not in ('interim', 'final') then
    raise exception 'status must be interim or final' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(publish_advisory.note) > 1000 then
    raise exception 'note is at most 1000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "app_private"."advisories" y
  where y."id" = publish_advisory.advisory_id and y."tenant_id" = publish_advisory.tenant
  for update;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if v_old."status" = 'final' and publish_advisory.status = 'interim' then
    raise exception 'a final advisory can''t go back to interim' using errcode = '55000', hint = 'ADVISORY_FINAL';
  end if;
  if not exists (select 1 from "app_private"."advisory_vulnerabilities" k where k."tenant_id" = v_old."tenant_id" and k."advisory_id" = v_old."id") then
    raise exception 'an advisory needs at least one vulnerability before it is published' using errcode = '55000', hint = 'ADVISORY_EMPTY';
  end if;
  v_revision := v_old."revision" + 1;
  update "app_private"."advisories" y set
    "status" = publish_advisory.status,
    "revision" = v_revision,
    "initial_release_at" = coalesce(y."initial_release_at", v_now),
    "current_release_at" = v_now,
    "revision_history" = y."revision_history" || jsonb_build_array(jsonb_build_object(
      'number', v_revision::text,
      'date', to_jsonb(v_now),
      'summary', coalesce(nullif(trim(publish_advisory.note), ''), case when y."initial_release_at" is null then 'Initial release' else 'Revised' end))),
    "updated_at" = v_now
  where y."id" = v_old."id"
  returning * into v_row;
  insert into "app_private"."advisory_revisions" ("tenant_id", "advisory_id", "revision", "document", "published_by", "published_at")
  values (v_row."tenant_id", v_row."id", v_revision, jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "app_private"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "app_private"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "app_private"."vex_statements" w left join "app_private"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "app_private"."advisory_vulnerabilities" k join "app_private"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id")), (select auth.uid()), v_now);
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "app_private"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

-- The organization's advisories, the newest first, optionally of one status.
create or replace function "app_private"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisories.tenant is not null and coalesce(better_supabase.can('tenant', list_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "app_private"."advisories" y
    where y."tenant_id" = list_advisories.tenant
      and (list_advisories.status is null or y."status" = list_advisories.status)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_advisories"(uuid, text) from public, anon;
grant execute on function "app_private"."list_advisories"(uuid, text) to authenticated, service_role;

-- One advisory with the ids of the vulnerabilities it covers.
create or replace function "app_private"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisories";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (get_advisory.tenant is not null and coalesce(better_supabase.can('tenant', get_advisory.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."advisories" y
  where y."id" = get_advisory.advisory_id and y."tenant_id" = get_advisory.tenant;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'revisionHistory', v_row."revision_history",
    'vulnerabilityIds', coalesce((select jsonb_agg(k."vulnerability_id") from "app_private"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "app_private"."get_advisory"(uuid, uuid) to authenticated, service_role;

-- A published advisory as it was published: the snapshot of its latest
-- revision, or of revision when given, with everything a CSAF document needs.
-- Edits after publication change the draft, never this. An advisory published
-- before revisions were kept is read live until its next publication. Service
-- role only, for the public /.well-known/csaf handler.

create or replace function "app_private"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."advisories";
  v_document jsonb;
begin
  select * into v_row from "app_private"."advisories" y
  where y."tenant_id" = get_published_advisory.tenant and y."tracking_id" = get_published_advisory.tracking_id
    and y."initial_release_at" is not null;
  if not found then
    raise exception 'no such published advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select z."document" into v_document from "app_private"."advisory_revisions" z
  where z."tenant_id" = v_row."tenant_id" and z."advisory_id" = v_row."id"
    and (get_published_advisory.revision is null or z."revision" = get_published_advisory.revision)
  order by z."revision" desc
  limit 1;
  if v_document is not null then
    return v_document;
  end if;
  if get_published_advisory.revision is not null and get_published_advisory.revision <> v_row."revision" then
    raise exception 'no such revision of this advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "app_private"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "app_private"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "app_private"."vex_statements" w left join "app_private"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "app_private"."advisory_vulnerabilities" k join "app_private"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id"));
end;
$$;
revoke execute on function "app_private"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "app_private"."get_published_advisory"(uuid, text, integer) to service_role;

-- The published advisories for the CSAF index, the newest release first, as
-- their latest revision has them.
create or replace function "app_private"."list_published_advisories"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'trackingId', y."tracking_id", 'title', coalesce(z."document" ->> 'title', y."title"),
      'status', coalesce(z."document" ->> 'status', y."status"), 'version', coalesce(z."revision", y."revision"),
      'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', coalesce(z."published_at", y."current_release_at")
    ) order by coalesce(z."published_at", y."current_release_at") desc)
    from "app_private"."advisories" y
    left join lateral (
      select w.* from "app_private"."advisory_revisions" w
      where w."tenant_id" = y."tenant_id" and w."advisory_id" = y."id"
      order by w."revision" desc
      limit 1
    ) z on true
    where y."tenant_id" = list_published_advisories.tenant and y."initial_release_at" is not null
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."list_published_advisories"(uuid) to service_role;

-- The organization's advisories as a keyset page, newest first (ADR 1077). filters is { status, severity, productId (each a value or a list), search (title, tracking id, summary), sort (createdAt, trackingId, title), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_advisories.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_advisories.tenant is not null and coalesce(better_supabase.can('tenant', page_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (y."status"::text)::text when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'trackingId', 'title') then
    raise exception 'sort is one of createdAt, trackingId, title' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."tracking_id" >= (v_after ->> 0)::text
          and (
            (y."tracking_id" > (v_after ->> 0)::text)
            or (y."tracking_id" = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."tracking_id" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."tracking_id", y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."tracking_id" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          lower(y."title") >= (v_after ->> 0)::text
          and (
            (lower(y."title") > (v_after ->> 0)::text)
            or (lower(y."title") = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(y."title") asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (lower(y."title"), y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(y."title") desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_advisories"(uuid, jsonb) to authenticated, service_role;

-- The tracked vulnerabilities as a keyset page, by id (ADR 1077). filters is { severity (a value or a list), kev (true keeps exploited ones), search (id, summary), sort (vulnId, cvssScore, epssScore), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_vulnerabilities.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', page_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('severity') then
      raise exception 'facet is one of severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('vulnId', 'cvssScore', 'epssScore') then
    raise exception 'sort is one of vulnId, cvssScore, epssScore' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."cvss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."cvss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."cvss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."cvss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."cvss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."cvss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."epss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."epss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."epss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."epss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."epss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."epss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."advisory_products" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."advisory_products" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."advisory_products" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."advisory_products" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."advisory_product_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."advisory_product_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."advisory_product_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."advisory_product_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."sbom_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."sbom_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."sbom_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."sbom_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."vex_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."vex_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."vex_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."vex_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."advisories" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."advisories" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."advisories" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."advisories" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."advisory_vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."advisory_vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."advisory_vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."advisory_vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."advisory_revisions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."advisory_revisions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."advisory_revisions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."advisory_revisions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."advisory_products"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."vulnerabilities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."vex_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."advisories"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block-data advisories
-- @bsb-hash sha256:094b7d1f5a897653ebe15e328532177af1785e66afc5a320404d736edb77b705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('advisories', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block advisories@1 managed
-- @bsb-hash sha256:2a8b6e0e156e0c596f2c245e27c60987210c30d988b9bdc5deb8b33d5f30b3ea
-- Security advisories for a software vendor: products and versions with CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV catalog on a schedule, OpenVEX statements per version, and CSAF 2.0 advisories with a /.well-known/csaf handler, linked to incidents and risks through relations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Security advisories for a software vendor: products and versions with their
-- CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV
-- catalog, OpenVEX statements per version and CSAF 2.0 advisories.

create table "better_supabase"."advisory_products" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- Names the product in OpenVEX and CSAF documents.
  "key" text not null constraint bsb_advisory_products_key_check check ("key" ~ '^[a-z0-9][a-z0-9._-]{0,62}$'),
  "name" text not null constraint bsb_advisory_products_name_check check (length("name") >= 1 and length("name") <= 200),
  "vendor" text constraint bsb_advisory_products_vendor_check check ("vendor" is null or length("vendor") <= 200),
  "description" text constraint bsb_advisory_products_description_check check ("description" is null or length("description") <= 5000),
  -- The OpenVEX document version: one more each time a statement changes.
  "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check check ("vex_version" >= 0),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisory_products_key_idx" on "better_supabase"."advisory_products" ("tenant_id", "key");
alter table "better_supabase"."advisory_products" enable row level security;
revoke all on "better_supabase"."advisory_products" from public, anon, authenticated;
grant select on "better_supabase"."advisory_products" to authenticated;
grant all on "better_supabase"."advisory_products" to service_role;
create policy bsb_advisory_products_read on "better_supabase"."advisory_products"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_product_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  "version" text not null constraint bsb_advisory_product_versions_version_check check (length("version") >= 1 and length("version") <= 100),
  "released_at" timestamptz,
  "end_of_support_at" timestamptz,
  -- The BOM the components came from: its serial (a CycloneDX urn:uuid or
  -- an SPDX id) and its format version.
  "sbom_serial" text,
  "sbom_spec" text,
  "sbom_component_count" integer not null default 0,
  "sbom_imported_at" timestamptz,
  "created_at" timestamptz not null default now()
);
create unique index "advisory_product_versions_product_idx" on "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version");
alter table "better_supabase"."advisory_product_versions" enable row level security;
revoke all on "better_supabase"."advisory_product_versions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_product_versions" to authenticated;
grant all on "better_supabase"."advisory_product_versions" to service_role;
create policy bsb_advisory_product_versions_read on "better_supabase"."advisory_product_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."sbom_components" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "version_id" uuid not null,
  "bom_ref" text,
  "component_type" text not null default 'library',
  "name" text not null constraint bsb_sbom_components_name_check check (length("name") >= 1 and length("name") <= 500),
  "component_version" text,
  "purl" text,
  -- The purl without version, qualifiers and subpath, which vulnerabilities match on.
  "package_purl" text,
  "cpe" text,
  "supplier" text,
  "licenses" text[] not null default '{}',
  "hashes" jsonb not null default '[]'
);
create index "sbom_components_version_idx" on "better_supabase"."sbom_components" ("tenant_id", "version_id");
create index "sbom_components_package_idx" on "better_supabase"."sbom_components" ("tenant_id", "package_purl") where "package_purl" is not null;
alter table "better_supabase"."sbom_components" enable row level security;
revoke all on "better_supabase"."sbom_components" from public, anon, authenticated;
grant select on "better_supabase"."sbom_components" to authenticated;
grant all on "better_supabase"."sbom_components" to service_role;
create policy bsb_sbom_components_read on "better_supabase"."sbom_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vulnerabilities" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "vuln_id" text not null constraint bsb_vulnerabilities_vuln_id_check check ("vuln_id" ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$'),
  "aliases" text[] not null default '{}',
  "summary" text constraint bsb_vulnerabilities_summary_check check ("summary" is null or length("summary") <= 1000),
  "details" text constraint bsb_vulnerabilities_details_check check ("details" is null or length("details") <= 20000),
  "cvss_vector" text constraint bsb_vulnerabilities_cvss_vector_check check ("cvss_vector" is null or length("cvss_vector") <= 300),
  "cvss_version" text constraint bsb_vulnerabilities_cvss_version_check check ("cvss_version" is null or "cvss_version" in ('3.0', '3.1', '4.0')),
  "cvss_score" numeric(3, 1) constraint bsb_vulnerabilities_cvss_score_check check ("cvss_score" is null or "cvss_score" >= 0 and "cvss_score" <= 10),
  "severity" text constraint bsb_vulnerabilities_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "epss_score" numeric(6, 5) constraint bsb_vulnerabilities_epss_score_check check ("epss_score" is null or "epss_score" >= 0 and "epss_score" <= 1),
  "epss_percentile" numeric(6, 5) constraint bsb_vulnerabilities_epss_percentile_check check ("epss_percentile" is null or "epss_percentile" >= 0 and "epss_percentile" <= 1),
  "epss_date" date,
  "kev" boolean not null default false,
  "kev_added_on" date,
  "kev_due_on" date,
  "kev_ransomware" boolean not null default false,
  -- Package URLs without a version, from OSV; exposure matches components on them.
  "affected_purls" text[] not null default '{}',
  "reference_links" jsonb not null default '[]',
  "published_at" timestamptz,
  "modified_at" timestamptz,
  "enriched_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vulnerabilities_vuln_idx" on "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id");
create index "vulnerabilities_purls_idx" on "better_supabase"."vulnerabilities" using gin ("affected_purls");
create index "vulnerabilities_due_idx" on "better_supabase"."vulnerabilities" ("enriched_at" nulls first);
alter table "better_supabase"."vulnerabilities" enable row level security;
revoke all on "better_supabase"."vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."vulnerabilities" to authenticated;
grant all on "better_supabase"."vulnerabilities" to service_role;
create policy bsb_vulnerabilities_read on "better_supabase"."vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vex_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "product_id" uuid not null,
  -- Null: the statement covers every version of the product.
  "version_id" uuid,
  "vulnerability_id" uuid not null,
  "status" text not null constraint bsb_vex_statements_status_check check ("status" in ('not_affected', 'affected', 'fixed', 'under_investigation')),
  "justification" text constraint bsb_vex_statements_justification_check check ("justification" is null or "justification" in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')),
  "impact_statement" text constraint bsb_vex_statements_impact_statement_check check ("impact_statement" is null or length("impact_statement") <= 5000),
  "action_statement" text constraint bsb_vex_statements_action_statement_check check ("action_statement" is null or length("action_statement") <= 5000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vex_statements_scope_idx" on "better_supabase"."vex_statements" ("tenant_id", "product_id", "vulnerability_id", coalesce("version_id", '00000000-0000-0000-0000-000000000000'::uuid));
alter table "better_supabase"."vex_statements" enable row level security;
revoke all on "better_supabase"."vex_statements" from public, anon, authenticated;
grant select on "better_supabase"."vex_statements" to authenticated;
grant all on "better_supabase"."vex_statements" to service_role;
create policy bsb_vex_statements_read on "better_supabase"."vex_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisories" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- The CSAF tracking id, such as ACME-SA-2026-001.
  "tracking_id" text not null constraint bsb_advisories_tracking_id_check check ("tracking_id" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$'),
  "title" text not null constraint bsb_advisories_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_advisories_summary_check check ("summary" is null or length("summary") <= 10000),
  "product_id" uuid not null,
  "severity" text constraint bsb_advisories_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "status" text not null default 'draft' constraint bsb_advisories_status_check check ("status" in ('draft', 'interim', 'final')),
  -- The CSAF document version: 0 for a draft, then one more per publication.
  "revision" integer not null default 0 constraint bsb_advisories_revision_check check ("revision" >= 0),
  "initial_release_at" timestamptz,
  "current_release_at" timestamptz,
  -- [{ number, date, summary }], one entry per publication.
  "revision_history" jsonb not null default '[]' constraint bsb_advisories_revision_history_check check (jsonb_typeof("revision_history") = 'array'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisories_tracking_idx" on "better_supabase"."advisories" ("tenant_id", "tracking_id");
create index "advisories_status_idx" on "better_supabase"."advisories" ("tenant_id", "status", "created_at" desc);
alter table "better_supabase"."advisories" enable row level security;
revoke all on "better_supabase"."advisories" from public, anon, authenticated;
grant select on "better_supabase"."advisories" to authenticated;
grant all on "better_supabase"."advisories" to service_role;
create policy bsb_advisories_read on "better_supabase"."advisories"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_vulnerabilities" (
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "vulnerability_id" uuid not null,
  "created_at" timestamptz not null default now(),
  primary key ("advisory_id", "vulnerability_id")
);
create index "advisory_vulnerabilities_vuln_idx" on "better_supabase"."advisory_vulnerabilities" ("tenant_id", "vulnerability_id");
alter table "better_supabase"."advisory_vulnerabilities" enable row level security;
revoke all on "better_supabase"."advisory_vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."advisory_vulnerabilities" to authenticated;
grant all on "better_supabase"."advisory_vulnerabilities" to service_role;
create policy bsb_advisory_vulnerabilities_read on "better_supabase"."advisory_vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- One immutable snapshot of the CSAF document per publication: the public
-- handler serves these, so a later edit of the draft never changes what was
-- published. A new publication adds a revision.
create table "better_supabase"."advisory_revisions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "advisory_id" uuid not null,
  "revision" integer not null constraint bsb_advisory_revisions_revision_check check ("revision" >= 1),
  "document" jsonb not null constraint bsb_advisory_revisions_document_check check (jsonb_typeof("document") = 'object'),
  "published_by" uuid,
  "published_at" timestamptz not null default now(),
  unique ("advisory_id", "revision")
);
create index "advisory_revisions_tenant_idx" on "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision" desc);
alter table "better_supabase"."advisory_revisions" enable row level security;
revoke all on "better_supabase"."advisory_revisions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_revisions" to authenticated;
grant all on "better_supabase"."advisory_revisions" to service_role;
create policy bsb_advisory_revisions_read on "better_supabase"."advisory_revisions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));
create or replace function "better_supabase"."keep_advisory_revision"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a published revision can''t change; publish a new one' using errcode = '55000', hint = 'ADVISORY_REVISION_IMMUTABLE';
end;
$$;
revoke execute on function "better_supabase"."keep_advisory_revision"() from public, anon, authenticated;
create trigger "bsb_advisory_revision_immutable" before update on "better_supabase"."advisory_revisions"
  for each row execute function "better_supabase"."keep_advisory_revision"();


-- The organization's products, the newest first.
create or replace function "better_supabase"."list_advisory_products"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisory_products.tenant is not null and coalesce(better_supabase.can('tenant', list_advisory_products.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'key', y."key", 'name', y."name", 'vendor', y."vendor", 'description', y."description", 'vexVersion', y."vex_version", 'archivedAt', y."archived_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisory_products" y where y."tenant_id" = list_advisory_products.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisory_products"(uuid) from public, anon;
grant execute on function "better_supabase"."list_advisory_products"(uuid) to authenticated, service_role;

-- Creates a product or, with product_id, changes one. The key is lowercase
-- letters, digits, dots, dashes and underscores; it names the product in OpenVEX
-- and CSAF documents. archived true takes the product off the lists.
create or replace function "better_supabase"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_products";
  v_old "better_supabase"."advisory_products";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory_product.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory_product.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory_product.key, '') !~ '^[a-z0-9][a-z0-9._-]{0,62}$' then
    raise exception 'key must be lowercase letters, digits, dots, dashes and underscores, 1 to 63 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory_product.name)), 0) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_advisory_product.vendor) > 200 or length(upsert_advisory_product.description) > 5000 then
    raise exception 'vendor is at most 200 characters and description at most 5000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory_product.product_id is not null then
    select * into v_old from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory_product.product_id and y."tenant_id" = upsert_advisory_product.tenant
    for update;
    if not found then
      raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisory_products" ("tenant_id", "key", "name", "vendor", "description", "created_by")
    values (upsert_advisory_product.tenant, upsert_advisory_product.key, trim(upsert_advisory_product.name), nullif(trim(upsert_advisory_product.vendor), ''), nullif(trim(upsert_advisory_product.description), ''), (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisory_products" y set
      "key" = upsert_advisory_product.key,
      "name" = trim(upsert_advisory_product.name),
      "vendor" = nullif(trim(upsert_advisory_product.vendor), ''),
      "description" = nullif(trim(upsert_advisory_product.description), ''),
      "archived_at" = case
        when upsert_advisory_product.archived is null then y."archived_at"
        when upsert_advisory_product.archived then coalesce(y."archived_at", now())
        else null end,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'vendor', v_row."vendor", 'description', v_row."description", 'vexVersion', v_row."vex_version", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'another product of this organization has this key' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Adds a version to a product. Versions are free text, such as 2.4.1.
create or replace function "better_supabase"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_product_version.tenant is not null and coalesce(better_supabase.can('tenant', create_product_version.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(length(trim(create_product_version.version)), 0) not between 1 and 100 then
    raise exception 'version must be 1 to 100 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = create_product_version.product_id and y."tenant_id" = create_product_version.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  insert into "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version", "released_at", "end_of_support_at")
  values (create_product_version.tenant, create_product_version.product_id, trim(create_product_version.version), create_product_version.released_at, create_product_version.end_of_support_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
exception when unique_violation then
  raise exception 'this product already has this version' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

-- The versions of a product, the newest first.
create or replace function "better_supabase"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_product_versions.tenant is not null and coalesce(better_supabase.can('tenant', list_product_versions.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'productId', y."product_id", 'version', y."version", 'releasedAt', y."released_at", 'endOfSupportAt', y."end_of_support_at", 'sbomSerial', y."sbom_serial", 'sbomSpec', y."sbom_spec", 'sbomComponents', y."sbom_component_count", 'sbomImportedAt', y."sbom_imported_at", 'createdAt', y."created_at") order by y."created_at" desc, y."version")
    from "better_supabase"."advisory_product_versions" y
    where y."tenant_id" = list_product_versions.tenant and y."product_id" = list_product_versions.product_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_product_versions"(uuid, uuid) to authenticated, service_role;

-- Replaces the components of a version with a parsed SBOM. components
-- is [{ bomRef, type, name, version, purl, cpe, supplier, licenses, hashes }];
-- the TypeScript client parses the document, this function validates and stores
-- the result. package_purl is the purl without version, qualifiers and subpath,
-- the key vulnerabilities match on.
create or replace function "better_supabase"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (import_sbom.tenant is not null and coalesce(better_supabase.can('tenant', import_sbom.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(import_sbom.components) is distinct from 'array' or jsonb_array_length(import_sbom.components) > 20000 then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(import_sbom.components) e
    where jsonb_typeof(e) <> 'object' or coalesce(length(trim(e ->> 'name')), 0) not between 1 and 500
      or length(e ->> 'purl') > 2000 or length(e ->> 'version') > 200
      or (e ? 'licenses' and jsonb_typeof(e -> 'licenses') <> 'array')
      or (e ? 'hashes' and jsonb_typeof(e -> 'hashes') <> 'array')
  ) then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_row from "better_supabase"."advisory_product_versions" y
  where y."id" = import_sbom.version_id and y."tenant_id" = import_sbom.tenant
  for update;
  if not found then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  delete from "better_supabase"."sbom_components" z where z."tenant_id" = import_sbom.tenant and z."version_id" = import_sbom.version_id;
  insert into "better_supabase"."sbom_components" ("tenant_id", "version_id", "bom_ref", "component_type", "name", "component_version", "purl", "package_purl", "cpe", "supplier", "licenses", "hashes")
  select import_sbom.tenant, import_sbom.version_id,
    nullif(e ->> 'bomRef', ''), coalesce(nullif(e ->> 'type', ''), 'library'), trim(e ->> 'name'),
    nullif(e ->> 'version', ''), nullif(e ->> 'purl', ''),
    case when nullif(e ->> 'purl', '') is null then null
      else regexp_replace(regexp_replace(e ->> 'purl', '[?#].*$', ''), '@[^@/]*$', '') end,
    nullif(e ->> 'cpe', ''), nullif(e ->> 'supplier', ''),
    case when jsonb_typeof(e -> 'licenses') = 'array' then array(select jsonb_array_elements_text(e -> 'licenses')) else '{}'::text[] end,
    case when jsonb_typeof(e -> 'hashes') = 'array' then e -> 'hashes' else '[]'::jsonb end
  from jsonb_array_elements(import_sbom.components) e;
  get diagnostics v_count = row_count;
  update "better_supabase"."advisory_product_versions" y set
    "sbom_serial" = nullif(import_sbom.serial_number, ''),
    "sbom_spec" = nullif(import_sbom.spec_version, ''),
    "sbom_component_count" = v_count,
    "sbom_imported_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

-- The components of a version by name.
create or replace function "better_supabase"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_sbom_components.tenant is not null and coalesce(better_supabase.can('tenant', list_sbom_components.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'bomRef', t."bom_ref", 'type', t."component_type", 'name', t."name", 'version', t."component_version", 'purl', t."purl", 'cpe', t."cpe", 'supplier', t."supplier", 'licenses', to_jsonb(t."licenses"), 'hashes', t."hashes") order by t."name", t."component_version")
    from (
      select z.* from "better_supabase"."sbom_components" z
      where z."tenant_id" = list_sbom_components.tenant and z."version_id" = list_sbom_components.version_id
      order by z."name", z."component_version"
      limit least(greatest(coalesce(list_sbom_components.max_count, 1000), 1), 5000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

-- Registers a vulnerability the organization tracks, or changes what a person
-- entered. A null argument keeps the stored value. cvss_version is 3.0, 3.1 or
-- 4.0; the TypeScript client parses the vector and passes the version and score.
create or replace function "better_supabase"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  v_id text := case when upper(trim(upsert_vulnerability.vuln_id)) like 'CVE-%' then upper(trim(upsert_vulnerability.vuln_id)) else trim(upsert_vulnerability.vuln_id) end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vulnerability.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vulnerability.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(v_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$' then
    raise exception 'vuln_id must be a CVE, GHSA or other vulnerability id of 3 to 128 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vulnerability.summary) > 1000 or length(upsert_vulnerability.details) > 20000 or length(upsert_vulnerability.cvss_vector) > 300 then
    raise exception 'summary is at most 1000 characters, details 20000 and the CVSS vector 300' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_version is not null and upsert_vulnerability.cvss_version not in ('3.0', '3.1', '4.0') then
    raise exception 'cvss_version must be 3.0, 3.1 or 4.0' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_score is not null and upsert_vulnerability.cvss_score not between 0 and 10 then
    raise exception 'cvss_score must be between 0 and 10' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = upsert_vulnerability.tenant and y."vuln_id" = v_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id", "summary", "details", "aliases", "cvss_vector", "cvss_version", "cvss_score", "severity", "affected_purls")
    values (upsert_vulnerability.tenant, v_id, nullif(trim(upsert_vulnerability.summary), ''), nullif(trim(upsert_vulnerability.details), ''),
      coalesce(upsert_vulnerability.aliases, '{}'::text[]), upsert_vulnerability.cvss_vector, upsert_vulnerability.cvss_version, upsert_vulnerability.cvss_score,
      (case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), coalesce(upsert_vulnerability.affected_purls, '{}'::text[]))
    returning * into v_row;
    null;
  else
    update "better_supabase"."vulnerabilities" y set
      "summary" = coalesce(nullif(trim(upsert_vulnerability.summary), ''), y."summary"),
      "details" = coalesce(nullif(trim(upsert_vulnerability.details), ''), y."details"),
      "aliases" = coalesce(upsert_vulnerability.aliases, y."aliases"),
      "cvss_vector" = coalesce(upsert_vulnerability.cvss_vector, y."cvss_vector"),
      "cvss_version" = coalesce(upsert_vulnerability.cvss_version, y."cvss_version"),
      "cvss_score" = coalesce(upsert_vulnerability.cvss_score, y."cvss_score"),
      "severity" = coalesce((case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), y."severity"),
      "affected_purls" = coalesce(upsert_vulnerability.affected_purls, y."affected_purls"),
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

-- Stores what the vulnerability feed found for a tracked vulnerability: OSV
-- fields, the EPSS score and the CISA KEV entry. enrichment is { summary,
-- details, aliases, affectedPurls, cvssVector, cvssVersion, cvssScore, severity,
-- publishedAt, modifiedAt, epss: { score, percentile, date }, kev: { addedOn,
-- dueOn, ransomware }, references }. A summary or details a person wrote stay;
-- every other key replaces the stored value when it is present.
create or replace function "better_supabase"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  e jsonb := coalesce(record_vulnerability_enrichment.enrichment, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (record_vulnerability_enrichment.tenant is not null and coalesce(better_supabase.can('tenant', record_vulnerability_enrichment.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(e) <> 'object' then
    raise exception 'enrichment must be an object' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = record_vulnerability_enrichment.tenant and y."vuln_id" = record_vulnerability_enrichment.vuln_id
  for update;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  update "better_supabase"."vulnerabilities" y set
    "summary" = coalesce(y."summary", left(nullif(trim(e ->> 'summary'), ''), 1000)),
    "details" = coalesce(y."details", left(nullif(trim(e ->> 'details'), ''), 20000)),
    "aliases" = case when jsonb_typeof(e -> 'aliases') = 'array'
      then (select coalesce(array_agg(distinct a order by a), '{}'::text[]) from unnest(y."aliases" || array(select jsonb_array_elements_text(e -> 'aliases'))) a)
      else y."aliases" end,
    "affected_purls" = case when jsonb_typeof(e -> 'affectedPurls') = 'array'
      then array(select jsonb_array_elements_text(e -> 'affectedPurls'))
      else y."affected_purls" end,
    "cvss_vector" = coalesce(e ->> 'cvssVector', y."cvss_vector"),
    "cvss_version" = coalesce(e ->> 'cvssVersion', y."cvss_version"),
    "cvss_score" = coalesce((e ->> 'cvssScore')::numeric, y."cvss_score"),
    "severity" = coalesce(e ->> 'severity', (case when (e ->> 'cvssScore')::numeric is null then null when (e ->> 'cvssScore')::numeric = 0 then 'none' when (e ->> 'cvssScore')::numeric < 4 then 'low' when (e ->> 'cvssScore')::numeric < 7 then 'medium' when (e ->> 'cvssScore')::numeric < 9 then 'high' else 'critical' end), y."severity"),
    "published_at" = coalesce((e ->> 'publishedAt')::timestamptz, y."published_at"),
    "modified_at" = coalesce((e ->> 'modifiedAt')::timestamptz, y."modified_at"),
    "epss_score" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'score')::numeric else y."epss_score" end,
    "epss_percentile" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'percentile')::numeric else y."epss_percentile" end,
    "epss_date" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'date')::date else y."epss_date" end,
    "kev" = y."kev" or jsonb_typeof(e -> 'kev') = 'object',
    "kev_added_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'addedOn')::date else y."kev_added_on" end,
    "kev_due_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'dueOn')::date else y."kev_due_on" end,
    "kev_ransomware" = case when jsonb_typeof(e -> 'kev') = 'object' then coalesce((e -> 'kev' ->> 'ransomware')::boolean, false) else y."kev_ransomware" end,
    "reference_links" = case when jsonb_typeof(e -> 'references') = 'array' then e -> 'references' else y."reference_links" end,
    "enriched_at" = now(),
    "updated_at" = now()
  where y."id" = v_old."id"
  returning * into v_row;
  null;
  if v_row."kev" and not v_old."kev" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
  raise exception 'enrichment holds a number or date that doesn''t parse' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

-- The vulnerabilities to enrich next, never enriched first: { organizationId,
-- vulnId } rows for a cron. The service role may pass a null tenant to cover
-- every organization. stale_after defaults to one day.
create or replace function "better_supabase"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (vulnerabilities_due.tenant is not null and coalesce(better_supabase.can('tenant', vulnerabilities_due.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', t."tenant_id", 'vulnId', t."vuln_id") order by t."enriched_at" nulls first, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where (vulnerabilities_due.tenant is null or y."tenant_id" = vulnerabilities_due.tenant)
        and (y."enriched_at" is null or y."enriched_at" < now() - coalesce(vulnerabilities_due.stale_after, interval '1 day'))
      order by y."enriched_at" nulls first, y."vuln_id"
      limit least(greatest(coalesce(vulnerabilities_due.max_count, 25), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

-- The tracked vulnerabilities: exploited ones first, then the likeliest to be
-- exploited (EPSS), then the highest CVSS score.
create or replace function "better_supabase"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', list_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'organizationId', t."tenant_id", 'vulnId', t."vuln_id", 'aliases', to_jsonb(t."aliases"), 'summary', t."summary", 'details', t."details", 'cvssVector', t."cvss_vector", 'cvssVersion', t."cvss_version", 'cvssScore', t."cvss_score", 'severity', t."severity", 'epssScore', t."epss_score", 'epssPercentile', t."epss_percentile", 'epssDate', t."epss_date", 'kev', t."kev", 'kevAddedOn', t."kev_added_on", 'kevDueOn', t."kev_due_on", 'kevRansomware', t."kev_ransomware", 'affectedPurls', to_jsonb(t."affected_purls"), 'references', t."reference_links", 'publishedAt', t."published_at", 'modifiedAt', t."modified_at", 'enrichedAt', t."enriched_at", 'createdAt', t."created_at", 'updatedAt', t."updated_at") order by t."kev" desc, t."epss_score" desc nulls last, t."cvss_score" desc nulls last, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = list_vulnerabilities.tenant
        and (not coalesce(list_vulnerabilities.kev_only, false) or y."kev")
      order by y."kev" desc, y."epss_score" desc nulls last, y."cvss_score" desc nulls last, y."vuln_id"
      limit least(greatest(coalesce(list_vulnerabilities.max_count, 200), 1), 1000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

-- The tracked vulnerabilities that match components of a version by package,
-- with the product's VEX status for each. A version without its own statement
-- falls back to the statement for every version. Matching is by package, not by
-- affected version range, so each row is a candidate to triage.
create or replace function "better_supabase"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (version_exposure.tenant is not null and coalesce(better_supabase.can('tenant', version_exposure.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = version_exposure.version_id and y."tenant_id" = version_exposure.tenant
  ) then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'vulnerabilityId', t.vulnerability_id, 'vulnId', t.vuln_id, 'severity', t.severity, 'cvssScore', t.cvss_score,
      'epssScore', t.epss_score, 'kev', t.kev, 'componentId', t.component_id, 'componentName', t.component_name,
      'componentVersion', t.component_version, 'purl', t.purl, 'vexStatus', t.vex_status
    ) order by t.kev desc, t.cvss_score desc nulls last, t.vuln_id, t.component_name)
    from (
      select y."id" as vulnerability_id, y."vuln_id" as vuln_id, y."severity" as severity,
        y."cvss_score" as cvss_score, y."epss_score" as epss_score, y."kev" as kev,
        z."id" as component_id, z."name" as component_name, z."component_version" as component_version,
        z."purl" as purl,
        (select w."status" from "better_supabase"."vex_statements" w
          where w."tenant_id" = y."tenant_id" and w."vulnerability_id" = y."id"
            and w."product_id" = ver."product_id"
            and (w."version_id" = ver."id" or w."version_id" is null)
          order by (w."version_id" is null) limit 1) as vex_status
      from "better_supabase"."advisory_product_versions" ver
      join "better_supabase"."sbom_components" z on z."tenant_id" = ver."tenant_id" and z."version_id" = ver."id"
      join "better_supabase"."vulnerabilities" y on y."tenant_id" = ver."tenant_id" and z."package_purl" = any (y."affected_purls")
      where ver."id" = version_exposure.version_id and ver."tenant_id" = version_exposure.tenant
      limit 5000
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."version_exposure"(uuid, uuid) to authenticated, service_role;

-- Sets the product's statement for a vulnerability, for one version or, with a
-- null version_id, for every version. not_affected needs a justification; the
-- other statuses take none. affected needs an action_statement, as OpenVEX
-- requires. A change raises the product's OpenVEX document version.
create or replace function "better_supabase"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vex_statements";
  v_old "better_supabase"."vex_statements";
  v_vuln text;
  v_label text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vex_statement.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vex_statement.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_vex_statement.status, '') not in ('not_affected', 'affected', 'fixed', 'under_investigation') then
    raise exception 'status must be one of not_affected, affected, fixed, under_investigation' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'not_affected' and (upsert_vex_statement.justification is null and nullif(trim(upsert_vex_statement.impact_statement), '') is null) then
    raise exception 'not_affected needs a justification or an impact statement' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'affected' and nullif(trim(upsert_vex_statement.action_statement), '') is null then
    raise exception 'affected needs an action_statement: what users should do about it' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.justification is not null and (upsert_vex_statement.status <> 'not_affected' or upsert_vex_statement.justification not in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')) then
    raise exception 'a justification applies to not_affected and is one of the OpenVEX justifications' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vex_statement.impact_statement) > 5000 or length(upsert_vex_statement.action_statement) > 5000 then
    raise exception 'impact_statement and action_statement are at most 5000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_vex_statement.product_id and y."tenant_id" = upsert_vex_statement.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select y."vuln_id" into v_vuln from "better_supabase"."vulnerabilities" y
  where y."id" = upsert_vex_statement.vulnerability_id and y."tenant_id" = upsert_vex_statement.tenant;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_vex_statement.version_id is not null and not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = upsert_vex_statement.version_id and y."tenant_id" = upsert_vex_statement.tenant
      and y."product_id" = upsert_vex_statement.product_id
  ) then
    raise exception 'no such version of this product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."vex_statements" w
  where w."tenant_id" = upsert_vex_statement.tenant and w."product_id" = upsert_vex_statement.product_id
    and w."vulnerability_id" = upsert_vex_statement.vulnerability_id
    and w."version_id" is not distinct from upsert_vex_statement.version_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vex_statements" ("tenant_id", "product_id", "version_id", "vulnerability_id", "status", "justification", "impact_statement", "action_statement", "created_by")
    values (upsert_vex_statement.tenant, upsert_vex_statement.product_id, upsert_vex_statement.version_id, upsert_vex_statement.vulnerability_id, upsert_vex_statement.status,
      upsert_vex_statement.justification, nullif(trim(upsert_vex_statement.impact_statement), ''), nullif(trim(upsert_vex_statement.action_statement), ''), (select auth.uid()))
    returning * into v_row;
  else
    update "better_supabase"."vex_statements" w set
      "status" = upsert_vex_statement.status,
      "justification" = upsert_vex_statement.justification,
      "impact_statement" = nullif(trim(upsert_vex_statement.impact_statement), ''),
      "action_statement" = nullif(trim(upsert_vex_statement.action_statement), ''),
      "updated_at" = now()
    where w."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null
    or (v_old."status", v_old."justification", v_old."impact_statement", v_old."action_statement")
      is distinct from (v_row."status", v_row."justification", v_row."impact_statement", v_row."action_statement") then
    update "better_supabase"."advisory_products" y set "vex_version" = y."vex_version" + 1
    where y."id" = v_row."product_id" and y."tenant_id" = v_row."tenant_id";
  end if;
  null;
  select y."version" into v_label from "better_supabase"."advisory_product_versions" y where y."id" = v_row."version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'version', v_label, 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status", 'justification', v_row."justification", 'impactStatement', v_row."impact_statement", 'actionStatement', v_row."action_statement", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

-- The product's statements, with the vulnerability id and version they name.
-- With version_id: the ones for that version and for every version.
create or replace function "better_supabase"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vex_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_vex_statements.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', w."id", 'organizationId', w."tenant_id", 'productId', w."product_id", 'versionId', w."version_id", 'version', ver."version", 'vulnerabilityId', w."vulnerability_id", 'vulnId', y."vuln_id", 'status', w."status", 'justification', w."justification", 'impactStatement', w."impact_statement", 'actionStatement', w."action_statement", 'createdBy', w."created_by", 'createdAt', w."created_at", 'updatedAt', w."updated_at") order by y."vuln_id", ver."version" nulls first)
    from "better_supabase"."vex_statements" w
    join "better_supabase"."vulnerabilities" y on y."id" = w."vulnerability_id" and y."tenant_id" = w."tenant_id"
    left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
    where w."tenant_id" = list_vex_statements.tenant and w."product_id" = list_vex_statements.product_id
      and (list_vex_statements.version_id is null or w."version_id" is null or w."version_id" = list_vex_statements.version_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

-- Creates a draft advisory about a product and the vulnerabilities it covers,
-- or, with advisory_id, changes one. The tracking id (the CSAF tracking.id,
-- such as ACME-SA-2026-001) can't change after the first publication.
create or replace function "better_supabase"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_ids uuid[] := coalesce(upsert_advisory.vulnerability_ids, '{}'::uuid[]);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory.tracking_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$' then
    raise exception 'tracking_id must be 3 to 100 letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory.title)), 0) not between 1 and 300 or length(upsert_advisory.summary) > 10000 then
    raise exception 'title must be 1 to 300 characters and summary at most 10000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory.severity is not null and upsert_advisory.severity not in ('none', 'low', 'medium', 'high', 'critical') then
    raise exception 'severity must be one of none, low, medium, high, critical' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if cardinality(v_ids) > 500 then
    raise exception 'an advisory covers at most 500 vulnerabilities' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory.product_id and y."tenant_id" = upsert_advisory.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if (select count(*) from "better_supabase"."vulnerabilities" y where y."tenant_id" = upsert_advisory.tenant and y."id" = any (v_ids))
    <> (select count(distinct i) from unnest(v_ids) i) then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_advisory.advisory_id is not null then
    select * into v_old from "better_supabase"."advisories" y
    where y."id" = upsert_advisory.advisory_id and y."tenant_id" = upsert_advisory.tenant
    for update;
    if not found then
      raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
    if v_old."initial_release_at" is not null and v_old."tracking_id" <> upsert_advisory.tracking_id then
      raise exception 'a published advisory keeps its tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisories" ("tenant_id", "tracking_id", "title", "summary", "product_id", "severity", "created_by")
    values (upsert_advisory.tenant, upsert_advisory.tracking_id, trim(upsert_advisory.title), nullif(trim(upsert_advisory.summary), ''), upsert_advisory.product_id, upsert_advisory.severity, (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisories" y set
      "tracking_id" = upsert_advisory.tracking_id,
      "title" = trim(upsert_advisory.title),
      "summary" = nullif(trim(upsert_advisory.summary), ''),
      "product_id" = upsert_advisory.product_id,
      "severity" = upsert_advisory.severity,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  delete from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id";
  insert into "better_supabase"."advisory_vulnerabilities" ("tenant_id", "advisory_id", "vulnerability_id")
  select v_row."tenant_id", v_row."id", i from (select distinct unnest(v_ids) as i) d;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('vulnerabilityIds', to_jsonb(array(select distinct unnest(v_ids))));
exception when unique_violation then
  raise exception 'another advisory of this organization has this tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

-- Publishes an advisory as interim or final, or publishes a new revision of one
-- already published. The CSAF document version and revision history advance on
-- every call, and the document as published is kept as an immutable revision
-- that get_published_advisory serves. A final advisory can't go back to
-- interim. Needs advisories.publish.
create or replace function "better_supabase"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_revision integer;
  v_now timestamptz := now();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (publish_advisory.tenant is not null and coalesce(better_supabase.can('tenant', publish_advisory.tenant, 'advisories.publish'), false))) then
    raise exception 'not allowed to publish advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(publish_advisory.status, '') not in ('interim', 'final') then
    raise exception 'status must be interim or final' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(publish_advisory.note) > 1000 then
    raise exception 'note is at most 1000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."advisories" y
  where y."id" = publish_advisory.advisory_id and y."tenant_id" = publish_advisory.tenant
  for update;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if v_old."status" = 'final' and publish_advisory.status = 'interim' then
    raise exception 'a final advisory can''t go back to interim' using errcode = '55000', hint = 'ADVISORY_FINAL';
  end if;
  if not exists (select 1 from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_old."tenant_id" and k."advisory_id" = v_old."id") then
    raise exception 'an advisory needs at least one vulnerability before it is published' using errcode = '55000', hint = 'ADVISORY_EMPTY';
  end if;
  v_revision := v_old."revision" + 1;
  update "better_supabase"."advisories" y set
    "status" = publish_advisory.status,
    "revision" = v_revision,
    "initial_release_at" = coalesce(y."initial_release_at", v_now),
    "current_release_at" = v_now,
    "revision_history" = y."revision_history" || jsonb_build_array(jsonb_build_object(
      'number', v_revision::text,
      'date', to_jsonb(v_now),
      'summary', coalesce(nullif(trim(publish_advisory.note), ''), case when y."initial_release_at" is null then 'Initial release' else 'Revised' end))),
    "updated_at" = v_now
  where y."id" = v_old."id"
  returning * into v_row;
  insert into "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision", "document", "published_by", "published_at")
  values (v_row."tenant_id", v_row."id", v_revision, jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id")), (select auth.uid()), v_now);
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

-- The organization's advisories, the newest first, optionally of one status.
create or replace function "better_supabase"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisories.tenant is not null and coalesce(better_supabase.can('tenant', list_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisories" y
    where y."tenant_id" = list_advisories.tenant
      and (list_advisories.status is null or y."status" = list_advisories.status)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisories"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_advisories"(uuid, text) to authenticated, service_role;

-- One advisory with the ids of the vulnerabilities it covers.
create or replace function "better_supabase"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (get_advisory.tenant is not null and coalesce(better_supabase.can('tenant', get_advisory.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."advisories" y
  where y."id" = get_advisory.advisory_id and y."tenant_id" = get_advisory.tenant;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'revisionHistory', v_row."revision_history",
    'vulnerabilityIds', coalesce((select jsonb_agg(k."vulnerability_id") from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."get_advisory"(uuid, uuid) to authenticated, service_role;

-- A published advisory as it was published: the snapshot of its latest
-- revision, or of revision when given, with everything a CSAF document needs.
-- Edits after publication change the draft, never this. An advisory published
-- before revisions were kept is read live until its next publication. Service
-- role only, for the public /.well-known/csaf handler.

create or replace function "better_supabase"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_document jsonb;
begin
  select * into v_row from "better_supabase"."advisories" y
  where y."tenant_id" = get_published_advisory.tenant and y."tracking_id" = get_published_advisory.tracking_id
    and y."initial_release_at" is not null;
  if not found then
    raise exception 'no such published advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select z."document" into v_document from "better_supabase"."advisory_revisions" z
  where z."tenant_id" = v_row."tenant_id" and z."advisory_id" = v_row."id"
    and (get_published_advisory.revision is null or z."revision" = get_published_advisory.revision)
  order by z."revision" desc
  limit 1;
  if v_document is not null then
    return v_document;
  end if;
  if get_published_advisory.revision is not null and get_published_advisory.revision <> v_row."revision" then
    raise exception 'no such revision of this advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) to service_role;

-- The published advisories for the CSAF index, the newest release first, as
-- their latest revision has them.
create or replace function "better_supabase"."list_published_advisories"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'trackingId', y."tracking_id", 'title', coalesce(z."document" ->> 'title', y."title"),
      'status', coalesce(z."document" ->> 'status', y."status"), 'version', coalesce(z."revision", y."revision"),
      'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', coalesce(z."published_at", y."current_release_at")
    ) order by coalesce(z."published_at", y."current_release_at") desc)
    from "better_supabase"."advisories" y
    left join lateral (
      select w.* from "better_supabase"."advisory_revisions" w
      where w."tenant_id" = y."tenant_id" and w."advisory_id" = y."id"
      order by w."revision" desc
      limit 1
    ) z on true
    where y."tenant_id" = list_published_advisories.tenant and y."initial_release_at" is not null
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."list_published_advisories"(uuid) to service_role;

-- The organization's advisories as a keyset page, newest first (ADR 1077). filters is { status, severity, productId (each a value or a list), search (title, tracking id, summary), sort (createdAt, trackingId, title), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_advisories.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_advisories.tenant is not null and coalesce(better_supabase.can('tenant', page_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (y."status"::text)::text when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'trackingId', 'title') then
    raise exception 'sort is one of createdAt, trackingId, title' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."tracking_id" >= (v_after ->> 0)::text
          and (
            (y."tracking_id" > (v_after ->> 0)::text)
            or (y."tracking_id" = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."tracking_id" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."tracking_id", y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."tracking_id" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          lower(y."title") >= (v_after ->> 0)::text
          and (
            (lower(y."title") > (v_after ->> 0)::text)
            or (lower(y."title") = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(y."title") asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (lower(y."title"), y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(y."title") desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_advisories"(uuid, jsonb) to authenticated, service_role;

-- The tracked vulnerabilities as a keyset page, by id (ADR 1077). filters is { severity (a value or a list), kev (true keeps exploited ones), search (id, summary), sort (vulnId, cvssScore, epssScore), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_vulnerabilities.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', page_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('severity') then
      raise exception 'facet is one of severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('vulnId', 'cvssScore', 'epssScore') then
    raise exception 'sort is one of vulnId, cvssScore, epssScore' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."cvss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."cvss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."cvss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."cvss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."cvss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."cvss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."epss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."epss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."epss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."epss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."epss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."epss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."advisory_products" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_products" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_products" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_products" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_product_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_product_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_product_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_product_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sbom_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sbom_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sbom_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sbom_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vex_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vex_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vex_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vex_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisories" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisories" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisories" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisories" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_revisions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_revisions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_revisions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_revisions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."advisory_products"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vulnerabilities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vex_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."advisories"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.advisories.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."list_advisory_products"(tenant uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_advisory_products"($1) $$;
revoke execute on function "api"."list_advisory_products"(uuid) from public, anon;
grant execute on function "api"."list_advisory_products"(uuid) to authenticated, service_role;

create or replace function "api"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_advisory_product"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "api"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

create or replace function "api"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_product_version"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "api"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

create or replace function "api"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_product_versions"($1, $2) $$;
revoke execute on function "api"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "api"."list_product_versions"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_sbom"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "api"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

create or replace function "api"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_sbom_components"($1, $2, $3) $$;
revoke execute on function "api"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "api"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

create or replace function "api"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_vulnerability"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "api"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

create or replace function "api"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_vulnerability_enrichment"($1, $2, $3) $$;
revoke execute on function "api"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."vulnerabilities_due"($1, $2, $3) $$;
revoke execute on function "api"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "api"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

create or replace function "api"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_vulnerabilities"($1, $2, $3) $$;
revoke execute on function "api"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "api"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

create or replace function "api"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."version_exposure"($1, $2) $$;
revoke execute on function "api"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "api"."version_exposure"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_vex_statement"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "api"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

create or replace function "api"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_vex_statements"($1, $2, $3) $$;
revoke execute on function "api"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "api"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

create or replace function "api"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_advisory"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "api"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

create or replace function "api"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."publish_advisory"($1, $2, $3, $4) $$;
revoke execute on function "api"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "api"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_advisories"($1, $2) $$;
revoke execute on function "api"."list_advisories"(uuid, text) from public, anon;
grant execute on function "api"."list_advisories"(uuid, text) to authenticated, service_role;

create or replace function "api"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."get_advisory"($1, $2) $$;
revoke execute on function "api"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "api"."get_advisory"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."get_published_advisory"($1, $2, $3) $$;
revoke execute on function "api"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "api"."get_published_advisory"(uuid, text, integer) to service_role;

create or replace function "api"."list_published_advisories"(tenant uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."list_published_advisories"($1) $$;
revoke execute on function "api"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "api"."list_published_advisories"(uuid) to service_role;

create or replace function "api"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_advisories"($1, $2) $$;
revoke execute on function "api"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_advisories"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_vulnerabilities"($1, $2) $$;
revoke execute on function "api"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block-data advisories
-- @bsb-hash sha256:094b7d1f5a897653ebe15e328532177af1785e66afc5a320404d736edb77b705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('advisories', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block advisories@1 managed
-- @bsb-hash sha256:59f8dfe21e182f895eff4e615a6a2cadb4fad47b694239d1ef74461d9f6411f6
-- Security advisories for a software vendor: products and versions with CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV catalog on a schedule, OpenVEX statements per version, and CSAF 2.0 advisories with a /.well-known/csaf handler, linked to incidents and risks through relations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Security advisories for a software vendor: products and versions with their
-- CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV
-- catalog, OpenVEX statements per version and CSAF 2.0 advisories.

-- better_supabase.advisory_products is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."advisory_products" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."advisory_products" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."advisory_products" add column if not exists "key" text constraint bsb_advisory_products_key_check check ("key" ~ '^[a-z0-9][a-z0-9._-]{0,62}$');
alter table "better_supabase"."advisory_products" add column if not exists "name" text constraint bsb_advisory_products_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."advisory_products" add column if not exists "vendor" text constraint bsb_advisory_products_vendor_check check ("vendor" is null or length("vendor") <= 200);
alter table "better_supabase"."advisory_products" add column if not exists "description" text constraint bsb_advisory_products_description_check check ("description" is null or length("description") <= 5000);
alter table "better_supabase"."advisory_products" add column if not exists "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check check ("vex_version" >= 0);
alter table "better_supabase"."advisory_products" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."advisory_products" add column if not exists "created_by" uuid;
alter table "better_supabase"."advisory_products" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."advisory_products" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "advisory_products_id_idx" on "better_supabase"."advisory_products" ("id");
alter table "better_supabase"."advisory_products" add column if not exists "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check1 check ("vex_version" >= 0);
create unique index if not exists "advisory_products_key_idx" on "better_supabase"."advisory_products" ("tenant_id", "key");
alter table "better_supabase"."advisory_products" enable row level security;
grant select on "better_supabase"."advisory_products" to authenticated;
grant all on "better_supabase"."advisory_products" to service_role;
create policy bsb_advisory_products_read on "better_supabase"."advisory_products"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- better_supabase.advisory_product_versions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."advisory_product_versions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."advisory_product_versions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."advisory_product_versions" add column if not exists "product_id" uuid;
alter table "better_supabase"."advisory_product_versions" add column if not exists "version" text constraint bsb_advisory_product_versions_version_check check (length("version") >= 1 and length("version") <= 100);
alter table "better_supabase"."advisory_product_versions" add column if not exists "released_at" timestamptz;
alter table "better_supabase"."advisory_product_versions" add column if not exists "end_of_support_at" timestamptz;
alter table "better_supabase"."advisory_product_versions" add column if not exists "sbom_serial" text;
alter table "better_supabase"."advisory_product_versions" add column if not exists "sbom_spec" text;
alter table "better_supabase"."advisory_product_versions" add column if not exists "sbom_component_count" integer not null default 0;
alter table "better_supabase"."advisory_product_versions" add column if not exists "sbom_imported_at" timestamptz;
alter table "better_supabase"."advisory_product_versions" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "advisory_product_versions_id_idx" on "better_supabase"."advisory_product_versions" ("id");
create unique index if not exists "advisory_product_versions_product_idx" on "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version");
alter table "better_supabase"."advisory_product_versions" enable row level security;
grant select on "better_supabase"."advisory_product_versions" to authenticated;
grant all on "better_supabase"."advisory_product_versions" to service_role;
create policy bsb_advisory_product_versions_read on "better_supabase"."advisory_product_versions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- better_supabase.sbom_components is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."sbom_components" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."sbom_components" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."sbom_components" add column if not exists "version_id" uuid;
alter table "better_supabase"."sbom_components" add column if not exists "bom_ref" text;
alter table "better_supabase"."sbom_components" add column if not exists "component_type" text not null default 'library';
alter table "better_supabase"."sbom_components" add column if not exists "name" text constraint bsb_sbom_components_name_check check (length("name") >= 1 and length("name") <= 500);
alter table "better_supabase"."sbom_components" add column if not exists "component_version" text;
alter table "better_supabase"."sbom_components" add column if not exists "purl" text;
alter table "better_supabase"."sbom_components" add column if not exists "package_purl" text;
alter table "better_supabase"."sbom_components" add column if not exists "cpe" text;
alter table "better_supabase"."sbom_components" add column if not exists "supplier" text;
alter table "better_supabase"."sbom_components" add column if not exists "licenses" text[] not null default '{}';
alter table "better_supabase"."sbom_components" add column if not exists "hashes" jsonb not null default '[]';
create index if not exists "sbom_components_id_idx" on "better_supabase"."sbom_components" ("id");
create index if not exists "sbom_components_version_idx" on "better_supabase"."sbom_components" ("tenant_id", "version_id");
create index if not exists "sbom_components_package_idx" on "better_supabase"."sbom_components" ("tenant_id", "package_purl") where "package_purl" is not null;
alter table "better_supabase"."sbom_components" enable row level security;
grant select on "better_supabase"."sbom_components" to authenticated;
grant all on "better_supabase"."sbom_components" to service_role;
create policy bsb_sbom_components_read on "better_supabase"."sbom_components"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- better_supabase.vulnerabilities is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."vulnerabilities" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."vulnerabilities" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."vulnerabilities" add column if not exists "vuln_id" text constraint bsb_vulnerabilities_vuln_id_check check ("vuln_id" ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$');
alter table "better_supabase"."vulnerabilities" add column if not exists "aliases" text[] not null default '{}';
alter table "better_supabase"."vulnerabilities" add column if not exists "summary" text constraint bsb_vulnerabilities_summary_check check ("summary" is null or length("summary") <= 1000);
alter table "better_supabase"."vulnerabilities" add column if not exists "details" text constraint bsb_vulnerabilities_details_check check ("details" is null or length("details") <= 20000);
alter table "better_supabase"."vulnerabilities" add column if not exists "cvss_vector" text constraint bsb_vulnerabilities_cvss_vector_check check ("cvss_vector" is null or length("cvss_vector") <= 300);
alter table "better_supabase"."vulnerabilities" add column if not exists "cvss_version" text constraint bsb_vulnerabilities_cvss_version_check check ("cvss_version" is null or "cvss_version" in ('3.0', '3.1', '4.0'));
alter table "better_supabase"."vulnerabilities" add column if not exists "cvss_score" numeric(3, 1) constraint bsb_vulnerabilities_cvss_score_check check ("cvss_score" is null or "cvss_score" >= 0 and "cvss_score" <= 10);
alter table "better_supabase"."vulnerabilities" add column if not exists "severity" text constraint bsb_vulnerabilities_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical'));
alter table "better_supabase"."vulnerabilities" add column if not exists "epss_score" numeric(6, 5) constraint bsb_vulnerabilities_epss_score_check check ("epss_score" is null or "epss_score" >= 0 and "epss_score" <= 1);
alter table "better_supabase"."vulnerabilities" add column if not exists "epss_percentile" numeric(6, 5) constraint bsb_vulnerabilities_epss_percentile_check check ("epss_percentile" is null or "epss_percentile" >= 0 and "epss_percentile" <= 1);
alter table "better_supabase"."vulnerabilities" add column if not exists "epss_date" date;
alter table "better_supabase"."vulnerabilities" add column if not exists "kev" boolean not null default false;
alter table "better_supabase"."vulnerabilities" add column if not exists "kev_added_on" date;
alter table "better_supabase"."vulnerabilities" add column if not exists "kev_due_on" date;
alter table "better_supabase"."vulnerabilities" add column if not exists "kev_ransomware" boolean not null default false;
alter table "better_supabase"."vulnerabilities" add column if not exists "affected_purls" text[] not null default '{}';
alter table "better_supabase"."vulnerabilities" add column if not exists "reference_links" jsonb not null default '[]';
alter table "better_supabase"."vulnerabilities" add column if not exists "published_at" timestamptz;
alter table "better_supabase"."vulnerabilities" add column if not exists "modified_at" timestamptz;
alter table "better_supabase"."vulnerabilities" add column if not exists "enriched_at" timestamptz;
alter table "better_supabase"."vulnerabilities" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."vulnerabilities" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "vulnerabilities_id_idx" on "better_supabase"."vulnerabilities" ("id");
create unique index if not exists "vulnerabilities_vuln_idx" on "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id");
create index if not exists "vulnerabilities_purls_idx" on "better_supabase"."vulnerabilities" using gin ("affected_purls");
create index if not exists "vulnerabilities_due_idx" on "better_supabase"."vulnerabilities" ("enriched_at" nulls first);
alter table "better_supabase"."vulnerabilities" enable row level security;
grant select on "better_supabase"."vulnerabilities" to authenticated;
grant all on "better_supabase"."vulnerabilities" to service_role;
create policy bsb_vulnerabilities_read on "better_supabase"."vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- better_supabase.vex_statements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."vex_statements" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."vex_statements" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."vex_statements" add column if not exists "product_id" uuid;
alter table "better_supabase"."vex_statements" add column if not exists "version_id" uuid;
alter table "better_supabase"."vex_statements" add column if not exists "vulnerability_id" uuid;
alter table "better_supabase"."vex_statements" add column if not exists "status" text constraint bsb_vex_statements_status_check check ("status" in ('not_affected', 'affected', 'fixed', 'under_investigation'));
alter table "better_supabase"."vex_statements" add column if not exists "justification" text constraint bsb_vex_statements_justification_check check ("justification" is null or "justification" in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist'));
alter table "better_supabase"."vex_statements" add column if not exists "impact_statement" text constraint bsb_vex_statements_impact_statement_check check ("impact_statement" is null or length("impact_statement") <= 5000);
alter table "better_supabase"."vex_statements" add column if not exists "action_statement" text constraint bsb_vex_statements_action_statement_check check ("action_statement" is null or length("action_statement") <= 5000);
alter table "better_supabase"."vex_statements" add column if not exists "created_by" uuid;
alter table "better_supabase"."vex_statements" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."vex_statements" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "vex_statements_id_idx" on "better_supabase"."vex_statements" ("id");
create unique index if not exists "vex_statements_scope_idx" on "better_supabase"."vex_statements" ("tenant_id", "product_id", "vulnerability_id", coalesce("version_id", '00000000-0000-0000-0000-000000000000'::uuid));
alter table "better_supabase"."vex_statements" enable row level security;
grant select on "better_supabase"."vex_statements" to authenticated;
grant all on "better_supabase"."vex_statements" to service_role;
create policy bsb_vex_statements_read on "better_supabase"."vex_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- better_supabase.advisories is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."advisories" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."advisories" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."advisories" add column if not exists "tracking_id" text constraint bsb_advisories_tracking_id_check check ("tracking_id" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$');
alter table "better_supabase"."advisories" add column if not exists "title" text constraint bsb_advisories_title_check check (length("title") >= 1 and length("title") <= 300);
alter table "better_supabase"."advisories" add column if not exists "summary" text constraint bsb_advisories_summary_check check ("summary" is null or length("summary") <= 10000);
alter table "better_supabase"."advisories" add column if not exists "product_id" uuid;
alter table "better_supabase"."advisories" add column if not exists "severity" text constraint bsb_advisories_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical'));
alter table "better_supabase"."advisories" add column if not exists "status" text not null default 'draft' constraint bsb_advisories_status_check check ("status" in ('draft', 'interim', 'final'));
alter table "better_supabase"."advisories" add column if not exists "revision" integer not null default 0 constraint bsb_advisories_revision_check check ("revision" >= 0);
alter table "better_supabase"."advisories" add column if not exists "initial_release_at" timestamptz;
alter table "better_supabase"."advisories" add column if not exists "current_release_at" timestamptz;
alter table "better_supabase"."advisories" add column if not exists "revision_history" jsonb not null default '[]' constraint bsb_advisories_revision_history_check check (jsonb_typeof("revision_history") = 'array');
alter table "better_supabase"."advisories" add column if not exists "created_by" uuid;
alter table "better_supabase"."advisories" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."advisories" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "advisories_id_idx" on "better_supabase"."advisories" ("id");
create unique index if not exists "advisories_tracking_idx" on "better_supabase"."advisories" ("tenant_id", "tracking_id");
create index if not exists "advisories_status_idx" on "better_supabase"."advisories" ("tenant_id", "status", "created_at" desc);
alter table "better_supabase"."advisories" enable row level security;
grant select on "better_supabase"."advisories" to authenticated;
grant all on "better_supabase"."advisories" to service_role;
create policy bsb_advisories_read on "better_supabase"."advisories"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- better_supabase.advisory_vulnerabilities is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."advisory_vulnerabilities" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."advisory_vulnerabilities" add column if not exists "advisory_id" uuid;
alter table "better_supabase"."advisory_vulnerabilities" add column if not exists "vulnerability_id" uuid;
alter table "better_supabase"."advisory_vulnerabilities" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "advisory_vulnerabilities_vuln_idx" on "better_supabase"."advisory_vulnerabilities" ("tenant_id", "vulnerability_id");
alter table "better_supabase"."advisory_vulnerabilities" enable row level security;
grant select on "better_supabase"."advisory_vulnerabilities" to authenticated;
grant all on "better_supabase"."advisory_vulnerabilities" to service_role;
create policy bsb_advisory_vulnerabilities_read on "better_supabase"."advisory_vulnerabilities"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- One immutable snapshot of the CSAF document per publication: the public
-- handler serves these, so a later edit of the draft never changes what was
-- published. A new publication adds a revision.
-- better_supabase.advisory_revisions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."advisory_revisions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."advisory_revisions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."advisory_revisions" add column if not exists "advisory_id" uuid;
alter table "better_supabase"."advisory_revisions" add column if not exists "revision" integer constraint bsb_advisory_revisions_revision_check check ("revision" >= 1);
alter table "better_supabase"."advisory_revisions" add column if not exists "document" jsonb constraint bsb_advisory_revisions_document_check check (jsonb_typeof("document") = 'object');
alter table "better_supabase"."advisory_revisions" add column if not exists "published_by" uuid;
alter table "better_supabase"."advisory_revisions" add column if not exists "published_at" timestamptz not null default now();
create index if not exists "advisory_revisions_id_idx" on "better_supabase"."advisory_revisions" ("id");
create index if not exists "advisory_revisions_tenant_idx" on "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision" desc);
alter table "better_supabase"."advisory_revisions" enable row level security;
grant select on "better_supabase"."advisory_revisions" to authenticated;
grant all on "better_supabase"."advisory_revisions" to service_role;
create policy bsb_advisory_revisions_read on "better_supabase"."advisory_revisions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));
create or replace function "better_supabase"."keep_advisory_revision"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a published revision can''t change; publish a new one' using errcode = '55000', hint = 'ADVISORY_REVISION_IMMUTABLE';
end;
$$;
revoke execute on function "better_supabase"."keep_advisory_revision"() from public, anon, authenticated;
create trigger "bsb_advisory_revision_immutable" before update on "better_supabase"."advisory_revisions"
  for each row execute function "better_supabase"."keep_advisory_revision"();


-- The organization's products, the newest first.
create or replace function "better_supabase"."list_advisory_products"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisory_products.tenant is not null and coalesce(better_supabase.can('tenant', list_advisory_products.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'key', y."key", 'name', y."name", 'vendor', y."vendor", 'description', y."description", 'vexVersion', y."vex_version", 'archivedAt', y."archived_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisory_products" y where y."tenant_id" = list_advisory_products.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisory_products"(uuid) from public, anon;
grant execute on function "better_supabase"."list_advisory_products"(uuid) to authenticated, service_role;

-- Creates a product or, with product_id, changes one. The key is lowercase
-- letters, digits, dots, dashes and underscores; it names the product in OpenVEX
-- and CSAF documents. archived true takes the product off the lists.
create or replace function "better_supabase"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_products";
  v_old "better_supabase"."advisory_products";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory_product.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory_product.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory_product.key, '') !~ '^[a-z0-9][a-z0-9._-]{0,62}$' then
    raise exception 'key must be lowercase letters, digits, dots, dashes and underscores, 1 to 63 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory_product.name)), 0) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_advisory_product.vendor) > 200 or length(upsert_advisory_product.description) > 5000 then
    raise exception 'vendor is at most 200 characters and description at most 5000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory_product.product_id is not null then
    select * into v_old from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory_product.product_id and y."tenant_id" = upsert_advisory_product.tenant
    for update;
    if not found then
      raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisory_products" ("tenant_id", "key", "name", "vendor", "description", "created_by")
    values (upsert_advisory_product.tenant, upsert_advisory_product.key, trim(upsert_advisory_product.name), nullif(trim(upsert_advisory_product.vendor), ''), nullif(trim(upsert_advisory_product.description), ''), (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisory_products" y set
      "key" = upsert_advisory_product.key,
      "name" = trim(upsert_advisory_product.name),
      "vendor" = nullif(trim(upsert_advisory_product.vendor), ''),
      "description" = nullif(trim(upsert_advisory_product.description), ''),
      "archived_at" = case
        when upsert_advisory_product.archived is null then y."archived_at"
        when upsert_advisory_product.archived then coalesce(y."archived_at", now())
        else null end,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'vendor', v_row."vendor", 'description', v_row."description", 'vexVersion', v_row."vex_version", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'another product of this organization has this key' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Adds a version to a product. Versions are free text, such as 2.4.1.
create or replace function "better_supabase"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_product_version.tenant is not null and coalesce(better_supabase.can('tenant', create_product_version.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(length(trim(create_product_version.version)), 0) not between 1 and 100 then
    raise exception 'version must be 1 to 100 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = create_product_version.product_id and y."tenant_id" = create_product_version.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  insert into "better_supabase"."advisory_product_versions" ("tenant_id", "product_id", "version", "released_at", "end_of_support_at")
  values (create_product_version.tenant, create_product_version.product_id, trim(create_product_version.version), create_product_version.released_at, create_product_version.end_of_support_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
exception when unique_violation then
  raise exception 'this product already has this version' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

-- The versions of a product, the newest first.
create or replace function "better_supabase"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_product_versions.tenant is not null and coalesce(better_supabase.can('tenant', list_product_versions.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'productId', y."product_id", 'version', y."version", 'releasedAt', y."released_at", 'endOfSupportAt', y."end_of_support_at", 'sbomSerial', y."sbom_serial", 'sbomSpec', y."sbom_spec", 'sbomComponents', y."sbom_component_count", 'sbomImportedAt', y."sbom_imported_at", 'createdAt', y."created_at") order by y."created_at" desc, y."version")
    from "better_supabase"."advisory_product_versions" y
    where y."tenant_id" = list_product_versions.tenant and y."product_id" = list_product_versions.product_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_product_versions"(uuid, uuid) to authenticated, service_role;

-- Replaces the components of a version with a parsed SBOM. components
-- is [{ bomRef, type, name, version, purl, cpe, supplier, licenses, hashes }];
-- the TypeScript client parses the document, this function validates and stores
-- the result. package_purl is the purl without version, qualifiers and subpath,
-- the key vulnerabilities match on.
create or replace function "better_supabase"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (import_sbom.tenant is not null and coalesce(better_supabase.can('tenant', import_sbom.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(import_sbom.components) is distinct from 'array' or jsonb_array_length(import_sbom.components) > 20000 then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(import_sbom.components) e
    where jsonb_typeof(e) <> 'object' or coalesce(length(trim(e ->> 'name')), 0) not between 1 and 500
      or length(e ->> 'purl') > 2000 or length(e ->> 'version') > 200
      or (e ? 'licenses' and jsonb_typeof(e -> 'licenses') <> 'array')
      or (e ? 'hashes' and jsonb_typeof(e -> 'hashes') <> 'array')
  ) then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_row from "better_supabase"."advisory_product_versions" y
  where y."id" = import_sbom.version_id and y."tenant_id" = import_sbom.tenant
  for update;
  if not found then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  delete from "better_supabase"."sbom_components" z where z."tenant_id" = import_sbom.tenant and z."version_id" = import_sbom.version_id;
  insert into "better_supabase"."sbom_components" ("tenant_id", "version_id", "bom_ref", "component_type", "name", "component_version", "purl", "package_purl", "cpe", "supplier", "licenses", "hashes")
  select import_sbom.tenant, import_sbom.version_id,
    nullif(e ->> 'bomRef', ''), coalesce(nullif(e ->> 'type', ''), 'library'), trim(e ->> 'name'),
    nullif(e ->> 'version', ''), nullif(e ->> 'purl', ''),
    case when nullif(e ->> 'purl', '') is null then null
      else regexp_replace(regexp_replace(e ->> 'purl', '[?#].*$', ''), '@[^@/]*$', '') end,
    nullif(e ->> 'cpe', ''), nullif(e ->> 'supplier', ''),
    case when jsonb_typeof(e -> 'licenses') = 'array' then array(select jsonb_array_elements_text(e -> 'licenses')) else '{}'::text[] end,
    case when jsonb_typeof(e -> 'hashes') = 'array' then e -> 'hashes' else '[]'::jsonb end
  from jsonb_array_elements(import_sbom.components) e;
  get diagnostics v_count = row_count;
  update "better_supabase"."advisory_product_versions" y set
    "sbom_serial" = nullif(import_sbom.serial_number, ''),
    "sbom_spec" = nullif(import_sbom.spec_version, ''),
    "sbom_component_count" = v_count,
    "sbom_imported_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

-- The components of a version by name.
create or replace function "better_supabase"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_sbom_components.tenant is not null and coalesce(better_supabase.can('tenant', list_sbom_components.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'bomRef', t."bom_ref", 'type', t."component_type", 'name', t."name", 'version', t."component_version", 'purl', t."purl", 'cpe', t."cpe", 'supplier', t."supplier", 'licenses', to_jsonb(t."licenses"), 'hashes', t."hashes") order by t."name", t."component_version")
    from (
      select z.* from "better_supabase"."sbom_components" z
      where z."tenant_id" = list_sbom_components.tenant and z."version_id" = list_sbom_components.version_id
      order by z."name", z."component_version"
      limit least(greatest(coalesce(list_sbom_components.max_count, 1000), 1), 5000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

-- Registers a vulnerability the organization tracks, or changes what a person
-- entered. A null argument keeps the stored value. cvss_version is 3.0, 3.1 or
-- 4.0; the TypeScript client parses the vector and passes the version and score.
create or replace function "better_supabase"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  v_id text := case when upper(trim(upsert_vulnerability.vuln_id)) like 'CVE-%' then upper(trim(upsert_vulnerability.vuln_id)) else trim(upsert_vulnerability.vuln_id) end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vulnerability.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vulnerability.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(v_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$' then
    raise exception 'vuln_id must be a CVE, GHSA or other vulnerability id of 3 to 128 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vulnerability.summary) > 1000 or length(upsert_vulnerability.details) > 20000 or length(upsert_vulnerability.cvss_vector) > 300 then
    raise exception 'summary is at most 1000 characters, details 20000 and the CVSS vector 300' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_version is not null and upsert_vulnerability.cvss_version not in ('3.0', '3.1', '4.0') then
    raise exception 'cvss_version must be 3.0, 3.1 or 4.0' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_score is not null and upsert_vulnerability.cvss_score not between 0 and 10 then
    raise exception 'cvss_score must be between 0 and 10' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = upsert_vulnerability.tenant and y."vuln_id" = v_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vulnerabilities" ("tenant_id", "vuln_id", "summary", "details", "aliases", "cvss_vector", "cvss_version", "cvss_score", "severity", "affected_purls")
    values (upsert_vulnerability.tenant, v_id, nullif(trim(upsert_vulnerability.summary), ''), nullif(trim(upsert_vulnerability.details), ''),
      coalesce(upsert_vulnerability.aliases, '{}'::text[]), upsert_vulnerability.cvss_vector, upsert_vulnerability.cvss_version, upsert_vulnerability.cvss_score,
      (case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), coalesce(upsert_vulnerability.affected_purls, '{}'::text[]))
    returning * into v_row;
    null;
  else
    update "better_supabase"."vulnerabilities" y set
      "summary" = coalesce(nullif(trim(upsert_vulnerability.summary), ''), y."summary"),
      "details" = coalesce(nullif(trim(upsert_vulnerability.details), ''), y."details"),
      "aliases" = coalesce(upsert_vulnerability.aliases, y."aliases"),
      "cvss_vector" = coalesce(upsert_vulnerability.cvss_vector, y."cvss_vector"),
      "cvss_version" = coalesce(upsert_vulnerability.cvss_version, y."cvss_version"),
      "cvss_score" = coalesce(upsert_vulnerability.cvss_score, y."cvss_score"),
      "severity" = coalesce((case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), y."severity"),
      "affected_purls" = coalesce(upsert_vulnerability.affected_purls, y."affected_purls"),
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

-- Stores what the vulnerability feed found for a tracked vulnerability: OSV
-- fields, the EPSS score and the CISA KEV entry. enrichment is { summary,
-- details, aliases, affectedPurls, cvssVector, cvssVersion, cvssScore, severity,
-- publishedAt, modifiedAt, epss: { score, percentile, date }, kev: { addedOn,
-- dueOn, ransomware }, references }. A summary or details a person wrote stay;
-- every other key replaces the stored value when it is present.
create or replace function "better_supabase"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  e jsonb := coalesce(record_vulnerability_enrichment.enrichment, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (record_vulnerability_enrichment.tenant is not null and coalesce(better_supabase.can('tenant', record_vulnerability_enrichment.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(e) <> 'object' then
    raise exception 'enrichment must be an object' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."tenant_id" = record_vulnerability_enrichment.tenant and y."vuln_id" = record_vulnerability_enrichment.vuln_id
  for update;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  update "better_supabase"."vulnerabilities" y set
    "summary" = coalesce(y."summary", left(nullif(trim(e ->> 'summary'), ''), 1000)),
    "details" = coalesce(y."details", left(nullif(trim(e ->> 'details'), ''), 20000)),
    "aliases" = case when jsonb_typeof(e -> 'aliases') = 'array'
      then (select coalesce(array_agg(distinct a order by a), '{}'::text[]) from unnest(y."aliases" || array(select jsonb_array_elements_text(e -> 'aliases'))) a)
      else y."aliases" end,
    "affected_purls" = case when jsonb_typeof(e -> 'affectedPurls') = 'array'
      then array(select jsonb_array_elements_text(e -> 'affectedPurls'))
      else y."affected_purls" end,
    "cvss_vector" = coalesce(e ->> 'cvssVector', y."cvss_vector"),
    "cvss_version" = coalesce(e ->> 'cvssVersion', y."cvss_version"),
    "cvss_score" = coalesce((e ->> 'cvssScore')::numeric, y."cvss_score"),
    "severity" = coalesce(e ->> 'severity', (case when (e ->> 'cvssScore')::numeric is null then null when (e ->> 'cvssScore')::numeric = 0 then 'none' when (e ->> 'cvssScore')::numeric < 4 then 'low' when (e ->> 'cvssScore')::numeric < 7 then 'medium' when (e ->> 'cvssScore')::numeric < 9 then 'high' else 'critical' end), y."severity"),
    "published_at" = coalesce((e ->> 'publishedAt')::timestamptz, y."published_at"),
    "modified_at" = coalesce((e ->> 'modifiedAt')::timestamptz, y."modified_at"),
    "epss_score" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'score')::numeric else y."epss_score" end,
    "epss_percentile" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'percentile')::numeric else y."epss_percentile" end,
    "epss_date" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'date')::date else y."epss_date" end,
    "kev" = y."kev" or jsonb_typeof(e -> 'kev') = 'object',
    "kev_added_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'addedOn')::date else y."kev_added_on" end,
    "kev_due_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'dueOn')::date else y."kev_due_on" end,
    "kev_ransomware" = case when jsonb_typeof(e -> 'kev') = 'object' then coalesce((e -> 'kev' ->> 'ransomware')::boolean, false) else y."kev_ransomware" end,
    "reference_links" = case when jsonb_typeof(e -> 'references') = 'array' then e -> 'references' else y."reference_links" end,
    "enriched_at" = now(),
    "updated_at" = now()
  where y."id" = v_old."id"
  returning * into v_row;
  null;
  if v_row."kev" and not v_old."kev" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
  raise exception 'enrichment holds a number or date that doesn''t parse' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

-- The vulnerabilities to enrich next, never enriched first: { organizationId,
-- vulnId } rows for a cron. The service role may pass a null tenant to cover
-- every organization. stale_after defaults to one day.
create or replace function "better_supabase"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (vulnerabilities_due.tenant is not null and coalesce(better_supabase.can('tenant', vulnerabilities_due.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', t."tenant_id", 'vulnId', t."vuln_id") order by t."enriched_at" nulls first, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where (vulnerabilities_due.tenant is null or y."tenant_id" = vulnerabilities_due.tenant)
        and (y."enriched_at" is null or y."enriched_at" < now() - coalesce(vulnerabilities_due.stale_after, interval '1 day'))
      order by y."enriched_at" nulls first, y."vuln_id"
      limit least(greatest(coalesce(vulnerabilities_due.max_count, 25), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

-- The tracked vulnerabilities: exploited ones first, then the likeliest to be
-- exploited (EPSS), then the highest CVSS score.
create or replace function "better_supabase"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', list_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'organizationId', t."tenant_id", 'vulnId', t."vuln_id", 'aliases', to_jsonb(t."aliases"), 'summary', t."summary", 'details', t."details", 'cvssVector', t."cvss_vector", 'cvssVersion', t."cvss_version", 'cvssScore', t."cvss_score", 'severity', t."severity", 'epssScore', t."epss_score", 'epssPercentile', t."epss_percentile", 'epssDate', t."epss_date", 'kev', t."kev", 'kevAddedOn', t."kev_added_on", 'kevDueOn', t."kev_due_on", 'kevRansomware', t."kev_ransomware", 'affectedPurls', to_jsonb(t."affected_purls"), 'references', t."reference_links", 'publishedAt', t."published_at", 'modifiedAt', t."modified_at", 'enrichedAt', t."enriched_at", 'createdAt', t."created_at", 'updatedAt', t."updated_at") order by t."kev" desc, t."epss_score" desc nulls last, t."cvss_score" desc nulls last, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = list_vulnerabilities.tenant
        and (not coalesce(list_vulnerabilities.kev_only, false) or y."kev")
      order by y."kev" desc, y."epss_score" desc nulls last, y."cvss_score" desc nulls last, y."vuln_id"
      limit least(greatest(coalesce(list_vulnerabilities.max_count, 200), 1), 1000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

-- The tracked vulnerabilities that match components of a version by package,
-- with the product's VEX status for each. A version without its own statement
-- falls back to the statement for every version. Matching is by package, not by
-- affected version range, so each row is a candidate to triage.
create or replace function "better_supabase"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (version_exposure.tenant is not null and coalesce(better_supabase.can('tenant', version_exposure.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = version_exposure.version_id and y."tenant_id" = version_exposure.tenant
  ) then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'vulnerabilityId', t.vulnerability_id, 'vulnId', t.vuln_id, 'severity', t.severity, 'cvssScore', t.cvss_score,
      'epssScore', t.epss_score, 'kev', t.kev, 'componentId', t.component_id, 'componentName', t.component_name,
      'componentVersion', t.component_version, 'purl', t.purl, 'vexStatus', t.vex_status
    ) order by t.kev desc, t.cvss_score desc nulls last, t.vuln_id, t.component_name)
    from (
      select y."id" as vulnerability_id, y."vuln_id" as vuln_id, y."severity" as severity,
        y."cvss_score" as cvss_score, y."epss_score" as epss_score, y."kev" as kev,
        z."id" as component_id, z."name" as component_name, z."component_version" as component_version,
        z."purl" as purl,
        (select w."status" from "better_supabase"."vex_statements" w
          where w."tenant_id" = y."tenant_id" and w."vulnerability_id" = y."id"
            and w."product_id" = ver."product_id"
            and (w."version_id" = ver."id" or w."version_id" is null)
          order by (w."version_id" is null) limit 1) as vex_status
      from "better_supabase"."advisory_product_versions" ver
      join "better_supabase"."sbom_components" z on z."tenant_id" = ver."tenant_id" and z."version_id" = ver."id"
      join "better_supabase"."vulnerabilities" y on y."tenant_id" = ver."tenant_id" and z."package_purl" = any (y."affected_purls")
      where ver."id" = version_exposure.version_id and ver."tenant_id" = version_exposure.tenant
      limit 5000
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."version_exposure"(uuid, uuid) to authenticated, service_role;

-- Sets the product's statement for a vulnerability, for one version or, with a
-- null version_id, for every version. not_affected needs a justification; the
-- other statuses take none. affected needs an action_statement, as OpenVEX
-- requires. A change raises the product's OpenVEX document version.
create or replace function "better_supabase"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vex_statements";
  v_old "better_supabase"."vex_statements";
  v_vuln text;
  v_label text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vex_statement.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vex_statement.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_vex_statement.status, '') not in ('not_affected', 'affected', 'fixed', 'under_investigation') then
    raise exception 'status must be one of not_affected, affected, fixed, under_investigation' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'not_affected' and (upsert_vex_statement.justification is null and nullif(trim(upsert_vex_statement.impact_statement), '') is null) then
    raise exception 'not_affected needs a justification or an impact statement' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'affected' and nullif(trim(upsert_vex_statement.action_statement), '') is null then
    raise exception 'affected needs an action_statement: what users should do about it' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.justification is not null and (upsert_vex_statement.status <> 'not_affected' or upsert_vex_statement.justification not in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')) then
    raise exception 'a justification applies to not_affected and is one of the OpenVEX justifications' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vex_statement.impact_statement) > 5000 or length(upsert_vex_statement.action_statement) > 5000 then
    raise exception 'impact_statement and action_statement are at most 5000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_vex_statement.product_id and y."tenant_id" = upsert_vex_statement.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select y."vuln_id" into v_vuln from "better_supabase"."vulnerabilities" y
  where y."id" = upsert_vex_statement.vulnerability_id and y."tenant_id" = upsert_vex_statement.tenant;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_vex_statement.version_id is not null and not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = upsert_vex_statement.version_id and y."tenant_id" = upsert_vex_statement.tenant
      and y."product_id" = upsert_vex_statement.product_id
  ) then
    raise exception 'no such version of this product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."vex_statements" w
  where w."tenant_id" = upsert_vex_statement.tenant and w."product_id" = upsert_vex_statement.product_id
    and w."vulnerability_id" = upsert_vex_statement.vulnerability_id
    and w."version_id" is not distinct from upsert_vex_statement.version_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vex_statements" ("tenant_id", "product_id", "version_id", "vulnerability_id", "status", "justification", "impact_statement", "action_statement", "created_by")
    values (upsert_vex_statement.tenant, upsert_vex_statement.product_id, upsert_vex_statement.version_id, upsert_vex_statement.vulnerability_id, upsert_vex_statement.status,
      upsert_vex_statement.justification, nullif(trim(upsert_vex_statement.impact_statement), ''), nullif(trim(upsert_vex_statement.action_statement), ''), (select auth.uid()))
    returning * into v_row;
  else
    update "better_supabase"."vex_statements" w set
      "status" = upsert_vex_statement.status,
      "justification" = upsert_vex_statement.justification,
      "impact_statement" = nullif(trim(upsert_vex_statement.impact_statement), ''),
      "action_statement" = nullif(trim(upsert_vex_statement.action_statement), ''),
      "updated_at" = now()
    where w."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null
    or (v_old."status", v_old."justification", v_old."impact_statement", v_old."action_statement")
      is distinct from (v_row."status", v_row."justification", v_row."impact_statement", v_row."action_statement") then
    update "better_supabase"."advisory_products" y set "vex_version" = y."vex_version" + 1
    where y."id" = v_row."product_id" and y."tenant_id" = v_row."tenant_id";
  end if;
  null;
  select y."version" into v_label from "better_supabase"."advisory_product_versions" y where y."id" = v_row."version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'version', v_label, 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status", 'justification', v_row."justification", 'impactStatement', v_row."impact_statement", 'actionStatement', v_row."action_statement", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

-- The product's statements, with the vulnerability id and version they name.
-- With version_id: the ones for that version and for every version.
create or replace function "better_supabase"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vex_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_vex_statements.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', w."id", 'organizationId', w."tenant_id", 'productId', w."product_id", 'versionId', w."version_id", 'version', ver."version", 'vulnerabilityId', w."vulnerability_id", 'vulnId', y."vuln_id", 'status', w."status", 'justification', w."justification", 'impactStatement', w."impact_statement", 'actionStatement', w."action_statement", 'createdBy', w."created_by", 'createdAt', w."created_at", 'updatedAt', w."updated_at") order by y."vuln_id", ver."version" nulls first)
    from "better_supabase"."vex_statements" w
    join "better_supabase"."vulnerabilities" y on y."id" = w."vulnerability_id" and y."tenant_id" = w."tenant_id"
    left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
    where w."tenant_id" = list_vex_statements.tenant and w."product_id" = list_vex_statements.product_id
      and (list_vex_statements.version_id is null or w."version_id" is null or w."version_id" = list_vex_statements.version_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

-- Creates a draft advisory about a product and the vulnerabilities it covers,
-- or, with advisory_id, changes one. The tracking id (the CSAF tracking.id,
-- such as ACME-SA-2026-001) can't change after the first publication.
create or replace function "better_supabase"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_ids uuid[] := coalesce(upsert_advisory.vulnerability_ids, '{}'::uuid[]);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory.tracking_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$' then
    raise exception 'tracking_id must be 3 to 100 letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory.title)), 0) not between 1 and 300 or length(upsert_advisory.summary) > 10000 then
    raise exception 'title must be 1 to 300 characters and summary at most 10000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory.severity is not null and upsert_advisory.severity not in ('none', 'low', 'medium', 'high', 'critical') then
    raise exception 'severity must be one of none, low, medium, high, critical' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if cardinality(v_ids) > 500 then
    raise exception 'an advisory covers at most 500 vulnerabilities' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory.product_id and y."tenant_id" = upsert_advisory.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if (select count(*) from "better_supabase"."vulnerabilities" y where y."tenant_id" = upsert_advisory.tenant and y."id" = any (v_ids))
    <> (select count(distinct i) from unnest(v_ids) i) then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_advisory.advisory_id is not null then
    select * into v_old from "better_supabase"."advisories" y
    where y."id" = upsert_advisory.advisory_id and y."tenant_id" = upsert_advisory.tenant
    for update;
    if not found then
      raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
    if v_old."initial_release_at" is not null and v_old."tracking_id" <> upsert_advisory.tracking_id then
      raise exception 'a published advisory keeps its tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisories" ("tenant_id", "tracking_id", "title", "summary", "product_id", "severity", "created_by")
    values (upsert_advisory.tenant, upsert_advisory.tracking_id, trim(upsert_advisory.title), nullif(trim(upsert_advisory.summary), ''), upsert_advisory.product_id, upsert_advisory.severity, (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisories" y set
      "tracking_id" = upsert_advisory.tracking_id,
      "title" = trim(upsert_advisory.title),
      "summary" = nullif(trim(upsert_advisory.summary), ''),
      "product_id" = upsert_advisory.product_id,
      "severity" = upsert_advisory.severity,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  delete from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id";
  insert into "better_supabase"."advisory_vulnerabilities" ("tenant_id", "advisory_id", "vulnerability_id")
  select v_row."tenant_id", v_row."id", i from (select distinct unnest(v_ids) as i) d;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('vulnerabilityIds', to_jsonb(array(select distinct unnest(v_ids))));
exception when unique_violation then
  raise exception 'another advisory of this organization has this tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

-- Publishes an advisory as interim or final, or publishes a new revision of one
-- already published. The CSAF document version and revision history advance on
-- every call, and the document as published is kept as an immutable revision
-- that get_published_advisory serves. A final advisory can't go back to
-- interim. Needs advisories.publish.
create or replace function "better_supabase"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_revision integer;
  v_now timestamptz := now();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (publish_advisory.tenant is not null and coalesce(better_supabase.can('tenant', publish_advisory.tenant, 'advisories.publish'), false))) then
    raise exception 'not allowed to publish advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(publish_advisory.status, '') not in ('interim', 'final') then
    raise exception 'status must be interim or final' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(publish_advisory.note) > 1000 then
    raise exception 'note is at most 1000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."advisories" y
  where y."id" = publish_advisory.advisory_id and y."tenant_id" = publish_advisory.tenant
  for update;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if v_old."status" = 'final' and publish_advisory.status = 'interim' then
    raise exception 'a final advisory can''t go back to interim' using errcode = '55000', hint = 'ADVISORY_FINAL';
  end if;
  if not exists (select 1 from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_old."tenant_id" and k."advisory_id" = v_old."id") then
    raise exception 'an advisory needs at least one vulnerability before it is published' using errcode = '55000', hint = 'ADVISORY_EMPTY';
  end if;
  v_revision := v_old."revision" + 1;
  update "better_supabase"."advisories" y set
    "status" = publish_advisory.status,
    "revision" = v_revision,
    "initial_release_at" = coalesce(y."initial_release_at", v_now),
    "current_release_at" = v_now,
    "revision_history" = y."revision_history" || jsonb_build_array(jsonb_build_object(
      'number', v_revision::text,
      'date', to_jsonb(v_now),
      'summary', coalesce(nullif(trim(publish_advisory.note), ''), case when y."initial_release_at" is null then 'Initial release' else 'Revised' end))),
    "updated_at" = v_now
  where y."id" = v_old."id"
  returning * into v_row;
  insert into "better_supabase"."advisory_revisions" ("tenant_id", "advisory_id", "revision", "document", "published_by", "published_at")
  values (v_row."tenant_id", v_row."id", v_revision, jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id")), (select auth.uid()), v_now);
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

-- The organization's advisories, the newest first, optionally of one status.
create or replace function "better_supabase"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisories.tenant is not null and coalesce(better_supabase.can('tenant', list_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisories" y
    where y."tenant_id" = list_advisories.tenant
      and (list_advisories.status is null or y."status" = list_advisories.status)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisories"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_advisories"(uuid, text) to authenticated, service_role;

-- One advisory with the ids of the vulnerabilities it covers.
create or replace function "better_supabase"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (get_advisory.tenant is not null and coalesce(better_supabase.can('tenant', get_advisory.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."advisories" y
  where y."id" = get_advisory.advisory_id and y."tenant_id" = get_advisory.tenant;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'revisionHistory', v_row."revision_history",
    'vulnerabilityIds', coalesce((select jsonb_agg(k."vulnerability_id") from "better_supabase"."advisory_vulnerabilities" k where k."tenant_id" = v_row."tenant_id" and k."advisory_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."get_advisory"(uuid, uuid) to authenticated, service_role;

-- A published advisory as it was published: the snapshot of its latest
-- revision, or of revision when given, with everything a CSAF document needs.
-- Edits after publication change the draft, never this. An advisory published
-- before revisions were kept is read live until its next publication. Service
-- role only, for the public /.well-known/csaf handler.

create or replace function "better_supabase"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_document jsonb;
begin
  select * into v_row from "better_supabase"."advisories" y
  where y."tenant_id" = get_published_advisory.tenant and y."tracking_id" = get_published_advisory.tracking_id
    and y."initial_release_at" is not null;
  if not found then
    raise exception 'no such published advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select z."document" into v_document from "better_supabase"."advisory_revisions" z
  where z."tenant_id" = v_row."tenant_id" and z."advisory_id" = v_row."id"
    and (get_published_advisory.revision is null or z."revision" = get_published_advisory.revision)
  order by z."revision" desc
  limit 1;
  if v_document is not null then
    return v_document;
  end if;
  if get_published_advisory.revision is not null and get_published_advisory.revision <> v_row."revision" then
    raise exception 'no such revision of this advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."tenant_id" = y."tenant_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) to service_role;

-- The published advisories for the CSAF index, the newest release first, as
-- their latest revision has them.
create or replace function "better_supabase"."list_published_advisories"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'trackingId', y."tracking_id", 'title', coalesce(z."document" ->> 'title', y."title"),
      'status', coalesce(z."document" ->> 'status', y."status"), 'version', coalesce(z."revision", y."revision"),
      'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', coalesce(z."published_at", y."current_release_at")
    ) order by coalesce(z."published_at", y."current_release_at") desc)
    from "better_supabase"."advisories" y
    left join lateral (
      select w.* from "better_supabase"."advisory_revisions" w
      where w."tenant_id" = y."tenant_id" and w."advisory_id" = y."id"
      order by w."revision" desc
      limit 1
    ) z on true
    where y."tenant_id" = list_published_advisories.tenant and y."initial_release_at" is not null
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."list_published_advisories"(uuid) to service_role;

-- The organization's advisories as a keyset page, newest first (ADR 1077). filters is { status, severity, productId (each a value or a list), search (title, tracking id, summary), sort (createdAt, trackingId, title), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_advisories.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_advisories.tenant is not null and coalesce(better_supabase.can('tenant', page_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (y."status"::text)::text when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'trackingId', 'title') then
    raise exception 'sort is one of createdAt, trackingId, title' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."tracking_id" >= (v_after ->> 0)::text
          and (
            (y."tracking_id" > (v_after ->> 0)::text)
            or (y."tracking_id" = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."tracking_id" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."tracking_id", y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."tracking_id" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          lower(y."title") >= (v_after ->> 0)::text
          and (
            (lower(y."title") > (v_after ->> 0)::text)
            or (lower(y."title") = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(y."title") asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (lower(y."title"), y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(y."title") desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."tenant_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_advisories"(uuid, jsonb) to authenticated, service_role;

-- The tracked vulnerabilities as a keyset page, by id (ADR 1077). filters is { severity (a value or a list), kev (true keeps exploited ones), search (id, summary), sort (vulnId, cvssScore, epssScore), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_vulnerabilities.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', page_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('severity') then
      raise exception 'facet is one of severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('vulnId', 'cvssScore', 'epssScore') then
    raise exception 'sort is one of vulnId, cvssScore, epssScore' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."cvss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."cvss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."cvss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."cvss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."cvss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."cvss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."epss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."epss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."epss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."epss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."epss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."epss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."tenant_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."advisory_products" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_products" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_products" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_products" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_product_versions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_product_versions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_product_versions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_product_versions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sbom_components" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sbom_components" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sbom_components" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sbom_components" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vex_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vex_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vex_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vex_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisories" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisories" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisories" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisories" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_vulnerabilities" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_vulnerabilities" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_vulnerabilities" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_vulnerabilities" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_revisions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_revisions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_revisions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_revisions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."advisory_products"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vulnerabilities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vex_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."advisories"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block-data advisories
-- @bsb-hash sha256:094b7d1f5a897653ebe15e328532177af1785e66afc5a320404d736edb77b705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('advisories', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block advisories@1 managed
-- @bsb-hash sha256:794c5384c58123323b4f0172cfb3ce1ddca36c8b07272dd1a2692a3ca9482bdc
-- Security advisories for a software vendor: products and versions with CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV catalog on a schedule, OpenVEX statements per version, and CSAF 2.0 advisories with a /.well-known/csaf handler, linked to incidents and risks through relations.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Security advisories for a software vendor: products and versions with their
-- CycloneDX components, vulnerabilities enriched from OSV, EPSS and the CISA KEV
-- catalog, OpenVEX statements per version and CSAF 2.0 advisories.

create table "better_supabase"."advisory_products" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  -- Names the product in OpenVEX and CSAF documents.
  "key" text not null constraint bsb_advisory_products_key_check check ("key" ~ '^[a-z0-9][a-z0-9._-]{0,62}$'),
  "name" text not null constraint bsb_advisory_products_name_check check (length("name") >= 1 and length("name") <= 200),
  "vendor" text constraint bsb_advisory_products_vendor_check check ("vendor" is null or length("vendor") <= 200),
  "description" text constraint bsb_advisory_products_description_check check ("description" is null or length("description") <= 5000),
  -- The OpenVEX document version: one more each time a statement changes.
  "vex_version" integer not null default 0 constraint bsb_advisory_products_vex_version_check check ("vex_version" >= 0),
  "archived_at" timestamptz,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisory_products_key_idx" on "better_supabase"."advisory_products" ("org_id", "key");
alter table "better_supabase"."advisory_products" enable row level security;
revoke all on "better_supabase"."advisory_products" from public, anon, authenticated;
grant select on "better_supabase"."advisory_products" to authenticated;
grant all on "better_supabase"."advisory_products" to service_role;
create policy bsb_advisory_products_read on "better_supabase"."advisory_products"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_product_versions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "product_id" uuid not null,
  "version" text not null constraint bsb_advisory_product_versions_version_check check (length("version") >= 1 and length("version") <= 100),
  "released_at" timestamptz,
  "end_of_support_at" timestamptz,
  -- The BOM the components came from: its serial (a CycloneDX urn:uuid or
  -- an SPDX id) and its format version.
  "sbom_serial" text,
  "sbom_spec" text,
  "sbom_component_count" integer not null default 0,
  "sbom_imported_at" timestamptz,
  "created_at" timestamptz not null default now()
);
create unique index "advisory_product_versions_product_idx" on "better_supabase"."advisory_product_versions" ("org_id", "product_id", "version");
alter table "better_supabase"."advisory_product_versions" enable row level security;
revoke all on "better_supabase"."advisory_product_versions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_product_versions" to authenticated;
grant all on "better_supabase"."advisory_product_versions" to service_role;
create policy bsb_advisory_product_versions_read on "better_supabase"."advisory_product_versions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."sbom_components" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "version_id" uuid not null,
  "bom_ref" text,
  "component_type" text not null default 'library',
  "name" text not null constraint bsb_sbom_components_name_check check (length("name") >= 1 and length("name") <= 500),
  "component_version" text,
  "purl" text,
  -- The purl without version, qualifiers and subpath, which vulnerabilities match on.
  "package_purl" text,
  "cpe" text,
  "supplier" text,
  "licenses" text[] not null default '{}',
  "hashes" jsonb not null default '[]'
);
create index "sbom_components_version_idx" on "better_supabase"."sbom_components" ("org_id", "version_id");
create index "sbom_components_package_idx" on "better_supabase"."sbom_components" ("org_id", "package_purl") where "package_purl" is not null;
alter table "better_supabase"."sbom_components" enable row level security;
revoke all on "better_supabase"."sbom_components" from public, anon, authenticated;
grant select on "better_supabase"."sbom_components" to authenticated;
grant all on "better_supabase"."sbom_components" to service_role;
create policy bsb_sbom_components_read on "better_supabase"."sbom_components"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vulnerabilities" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "vuln_id" text not null constraint bsb_vulnerabilities_vuln_id_check check ("vuln_id" ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$'),
  "aliases" text[] not null default '{}',
  "summary" text constraint bsb_vulnerabilities_summary_check check ("summary" is null or length("summary") <= 1000),
  "details" text constraint bsb_vulnerabilities_details_check check ("details" is null or length("details") <= 20000),
  "cvss_vector" text constraint bsb_vulnerabilities_cvss_vector_check check ("cvss_vector" is null or length("cvss_vector") <= 300),
  "cvss_version" text constraint bsb_vulnerabilities_cvss_version_check check ("cvss_version" is null or "cvss_version" in ('3.0', '3.1', '4.0')),
  "cvss_score" numeric(3, 1) constraint bsb_vulnerabilities_cvss_score_check check ("cvss_score" is null or "cvss_score" >= 0 and "cvss_score" <= 10),
  "severity" text constraint bsb_vulnerabilities_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "epss_score" numeric(6, 5) constraint bsb_vulnerabilities_epss_score_check check ("epss_score" is null or "epss_score" >= 0 and "epss_score" <= 1),
  "epss_percentile" numeric(6, 5) constraint bsb_vulnerabilities_epss_percentile_check check ("epss_percentile" is null or "epss_percentile" >= 0 and "epss_percentile" <= 1),
  "epss_date" date,
  "kev" boolean not null default false,
  "kev_added_on" date,
  "kev_due_on" date,
  "kev_ransomware" boolean not null default false,
  -- Package URLs without a version, from OSV; exposure matches components on them.
  "affected_purls" text[] not null default '{}',
  "reference_links" jsonb not null default '[]',
  "published_at" timestamptz,
  "modified_at" timestamptz,
  "enriched_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vulnerabilities_vuln_idx" on "better_supabase"."vulnerabilities" ("org_id", "vuln_id");
create index "vulnerabilities_purls_idx" on "better_supabase"."vulnerabilities" using gin ("affected_purls");
create index "vulnerabilities_due_idx" on "better_supabase"."vulnerabilities" ("enriched_at" nulls first);
alter table "better_supabase"."vulnerabilities" enable row level security;
revoke all on "better_supabase"."vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."vulnerabilities" to authenticated;
grant all on "better_supabase"."vulnerabilities" to service_role;
create policy bsb_vulnerabilities_read on "better_supabase"."vulnerabilities"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."vex_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "product_id" uuid not null,
  -- Null: the statement covers every version of the product.
  "version_id" uuid,
  "vulnerability_id" uuid not null,
  "status" text not null constraint bsb_vex_statements_status_check check ("status" in ('not_affected', 'affected', 'fixed', 'under_investigation')),
  "justification" text constraint bsb_vex_statements_justification_check check ("justification" is null or "justification" in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')),
  "impact_statement" text constraint bsb_vex_statements_impact_statement_check check ("impact_statement" is null or length("impact_statement") <= 5000),
  "action_statement" text constraint bsb_vex_statements_action_statement_check check ("action_statement" is null or length("action_statement") <= 5000),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "vex_statements_scope_idx" on "better_supabase"."vex_statements" ("org_id", "product_id", "vulnerability_id", coalesce("version_id", '00000000-0000-0000-0000-000000000000'::uuid));
alter table "better_supabase"."vex_statements" enable row level security;
revoke all on "better_supabase"."vex_statements" from public, anon, authenticated;
grant select on "better_supabase"."vex_statements" to authenticated;
grant all on "better_supabase"."vex_statements" to service_role;
create policy bsb_vex_statements_read on "better_supabase"."vex_statements"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisories" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  -- The CSAF tracking id, such as ACME-SA-2026-001.
  "tracking_id" text not null constraint bsb_advisories_tracking_id_check check ("tracking_id" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$'),
  "title" text not null constraint bsb_advisories_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_advisories_summary_check check ("summary" is null or length("summary") <= 10000),
  "product_id" uuid not null,
  "severity" text constraint bsb_advisories_severity_check check ("severity" is null or "severity" in ('none', 'low', 'medium', 'high', 'critical')),
  "status" text not null default 'draft' constraint bsb_advisories_status_check check ("status" in ('draft', 'interim', 'final')),
  -- The CSAF document version: 0 for a draft, then one more per publication.
  "revision" integer not null default 0 constraint bsb_advisories_revision_check check ("revision" >= 0),
  "initial_release_at" timestamptz,
  "current_release_at" timestamptz,
  -- [{ number, date, summary }], one entry per publication.
  "revision_history" jsonb not null default '[]' constraint bsb_advisories_revision_history_check check (jsonb_typeof("revision_history") = 'array'),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);
create unique index "advisories_tracking_idx" on "better_supabase"."advisories" ("org_id", "tracking_id");
create index "advisories_status_idx" on "better_supabase"."advisories" ("org_id", "status", "created_at" desc);
alter table "better_supabase"."advisories" enable row level security;
revoke all on "better_supabase"."advisories" from public, anon, authenticated;
grant select on "better_supabase"."advisories" to authenticated;
grant all on "better_supabase"."advisories" to service_role;
create policy bsb_advisories_read on "better_supabase"."advisories"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

create table "better_supabase"."advisory_vulnerabilities" (
  "org_id" uuid not null,
  "advisory_id" uuid not null,
  "vulnerability_id" uuid not null,
  "created_at" timestamptz not null default now(),
  primary key ("advisory_id", "vulnerability_id")
);
create index "advisory_vulnerabilities_vuln_idx" on "better_supabase"."advisory_vulnerabilities" ("org_id", "vulnerability_id");
alter table "better_supabase"."advisory_vulnerabilities" enable row level security;
revoke all on "better_supabase"."advisory_vulnerabilities" from public, anon, authenticated;
grant select on "better_supabase"."advisory_vulnerabilities" to authenticated;
grant all on "better_supabase"."advisory_vulnerabilities" to service_role;
create policy bsb_advisory_vulnerabilities_read on "better_supabase"."advisory_vulnerabilities"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));

-- One immutable snapshot of the CSAF document per publication: the public
-- handler serves these, so a later edit of the draft never changes what was
-- published. A new publication adds a revision.
create table "better_supabase"."advisory_revisions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "advisory_id" uuid not null,
  "revision" integer not null constraint bsb_advisory_revisions_revision_check check ("revision" >= 1),
  "document" jsonb not null constraint bsb_advisory_revisions_document_check check (jsonb_typeof("document") = 'object'),
  "published_by" uuid,
  "published_at" timestamptz not null default now(),
  unique ("advisory_id", "revision")
);
create index "advisory_revisions_tenant_idx" on "better_supabase"."advisory_revisions" ("org_id", "advisory_id", "revision" desc);
alter table "better_supabase"."advisory_revisions" enable row level security;
revoke all on "better_supabase"."advisory_revisions" from public, anon, authenticated;
grant select on "better_supabase"."advisory_revisions" to authenticated;
grant all on "better_supabase"."advisory_revisions" to service_role;
create policy bsb_advisory_revisions_read on "better_supabase"."advisory_revisions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))));
create or replace function "better_supabase"."keep_advisory_revision"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'a published revision can''t change; publish a new one' using errcode = '55000', hint = 'ADVISORY_REVISION_IMMUTABLE';
end;
$$;
revoke execute on function "better_supabase"."keep_advisory_revision"() from public, anon, authenticated;
create trigger "bsb_advisory_revision_immutable" before update on "better_supabase"."advisory_revisions"
  for each row execute function "better_supabase"."keep_advisory_revision"();


-- The organization's products, the newest first.
create or replace function "better_supabase"."list_advisory_products"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisory_products.tenant is not null and coalesce(better_supabase.can('tenant', list_advisory_products.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'key', y."key", 'name', y."name", 'vendor', y."vendor", 'description', y."description", 'vexVersion', y."vex_version", 'archivedAt', y."archived_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisory_products" y where y."org_id" = list_advisory_products.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisory_products"(uuid) from public, anon;
grant execute on function "better_supabase"."list_advisory_products"(uuid) to authenticated, service_role;

-- Creates a product or, with product_id, changes one. The key is lowercase
-- letters, digits, dots, dashes and underscores; it names the product in OpenVEX
-- and CSAF documents. archived true takes the product off the lists.
create or replace function "better_supabase"."upsert_advisory_product"(tenant uuid, key text, name text, vendor text default null, description text default null, archived boolean default null, product_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_products";
  v_old "better_supabase"."advisory_products";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory_product.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory_product.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory_product.key, '') !~ '^[a-z0-9][a-z0-9._-]{0,62}$' then
    raise exception 'key must be lowercase letters, digits, dots, dashes and underscores, 1 to 63 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory_product.name)), 0) not between 1 and 200 then
    raise exception 'name must be 1 to 200 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_advisory_product.vendor) > 200 or length(upsert_advisory_product.description) > 5000 then
    raise exception 'vendor is at most 200 characters and description at most 5000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory_product.product_id is not null then
    select * into v_old from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory_product.product_id and y."org_id" = upsert_advisory_product.tenant
    for update;
    if not found then
      raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisory_products" ("org_id", "key", "name", "vendor", "description", "created_by")
    values (upsert_advisory_product.tenant, upsert_advisory_product.key, trim(upsert_advisory_product.name), nullif(trim(upsert_advisory_product.vendor), ''), nullif(trim(upsert_advisory_product.description), ''), (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisory_products" y set
      "key" = upsert_advisory_product.key,
      "name" = trim(upsert_advisory_product.name),
      "vendor" = nullif(trim(upsert_advisory_product.vendor), ''),
      "description" = nullif(trim(upsert_advisory_product.description), ''),
      "archived_at" = case
        when upsert_advisory_product.archived is null then y."archived_at"
        when upsert_advisory_product.archived then coalesce(y."archived_at", now())
        else null end,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'key', v_row."key", 'name', v_row."name", 'vendor', v_row."vendor", 'description', v_row."description", 'vexVersion', v_row."vex_version", 'archivedAt', v_row."archived_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when unique_violation then
  raise exception 'another product of this organization has this key' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory_product"(uuid, text, text, text, text, boolean, uuid) to authenticated, service_role;

-- Adds a version to a product. Versions are free text, such as 2.4.1.
create or replace function "better_supabase"."create_product_version"(tenant uuid, product_id uuid, version text, released_at timestamptz default null, end_of_support_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_product_version.tenant is not null and coalesce(better_supabase.can('tenant', create_product_version.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(length(trim(create_product_version.version)), 0) not between 1 and 100 then
    raise exception 'version must be 1 to 100 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = create_product_version.product_id and y."org_id" = create_product_version.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  insert into "better_supabase"."advisory_product_versions" ("org_id", "product_id", "version", "released_at", "end_of_support_at")
  values (create_product_version.tenant, create_product_version.product_id, trim(create_product_version.version), create_product_version.released_at, create_product_version.end_of_support_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
exception when unique_violation then
  raise exception 'this product already has this version' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) from public, anon;
grant execute on function "better_supabase"."create_product_version"(uuid, uuid, text, timestamptz, timestamptz) to authenticated, service_role;

-- The versions of a product, the newest first.
create or replace function "better_supabase"."list_product_versions"(tenant uuid, product_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_product_versions.tenant is not null and coalesce(better_supabase.can('tenant', list_product_versions.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'productId', y."product_id", 'version', y."version", 'releasedAt', y."released_at", 'endOfSupportAt', y."end_of_support_at", 'sbomSerial', y."sbom_serial", 'sbomSpec', y."sbom_spec", 'sbomComponents', y."sbom_component_count", 'sbomImportedAt', y."sbom_imported_at", 'createdAt', y."created_at") order by y."created_at" desc, y."version")
    from "better_supabase"."advisory_product_versions" y
    where y."org_id" = list_product_versions.tenant and y."product_id" = list_product_versions.product_id
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_product_versions"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_product_versions"(uuid, uuid) to authenticated, service_role;

-- Replaces the components of a version with a parsed SBOM. components
-- is [{ bomRef, type, name, version, purl, cpe, supplier, licenses, hashes }];
-- the TypeScript client parses the document, this function validates and stores
-- the result. package_purl is the purl without version, qualifiers and subpath,
-- the key vulnerabilities match on.
create or replace function "better_supabase"."import_sbom"(tenant uuid, version_id uuid, components jsonb, serial_number text default null, spec_version text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisory_product_versions";
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (import_sbom.tenant is not null and coalesce(better_supabase.can('tenant', import_sbom.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(import_sbom.components) is distinct from 'array' or jsonb_array_length(import_sbom.components) > 20000 then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(import_sbom.components) e
    where jsonb_typeof(e) <> 'object' or coalesce(length(trim(e ->> 'name')), 0) not between 1 and 500
      or length(e ->> 'purl') > 2000 or length(e ->> 'version') > 200
      or (e ? 'licenses' and jsonb_typeof(e -> 'licenses') <> 'array')
      or (e ? 'hashes' and jsonb_typeof(e -> 'hashes') <> 'array')
  ) then
    raise exception 'components must be a list of at most 20000 components, each with a name' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_row from "better_supabase"."advisory_product_versions" y
  where y."id" = import_sbom.version_id and y."org_id" = import_sbom.tenant
  for update;
  if not found then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  delete from "better_supabase"."sbom_components" z where z."org_id" = import_sbom.tenant and z."version_id" = import_sbom.version_id;
  insert into "better_supabase"."sbom_components" ("org_id", "version_id", "bom_ref", "component_type", "name", "component_version", "purl", "package_purl", "cpe", "supplier", "licenses", "hashes")
  select import_sbom.tenant, import_sbom.version_id,
    nullif(e ->> 'bomRef', ''), coalesce(nullif(e ->> 'type', ''), 'library'), trim(e ->> 'name'),
    nullif(e ->> 'version', ''), nullif(e ->> 'purl', ''),
    case when nullif(e ->> 'purl', '') is null then null
      else regexp_replace(regexp_replace(e ->> 'purl', '[?#].*$', ''), '@[^@/]*$', '') end,
    nullif(e ->> 'cpe', ''), nullif(e ->> 'supplier', ''),
    case when jsonb_typeof(e -> 'licenses') = 'array' then array(select jsonb_array_elements_text(e -> 'licenses')) else '{}'::text[] end,
    case when jsonb_typeof(e -> 'hashes') = 'array' then e -> 'hashes' else '[]'::jsonb end
  from jsonb_array_elements(import_sbom.components) e;
  get diagnostics v_count = row_count;
  update "better_supabase"."advisory_product_versions" y set
    "sbom_serial" = nullif(import_sbom.serial_number, ''),
    "sbom_spec" = nullif(import_sbom.spec_version, ''),
    "sbom_component_count" = v_count,
    "sbom_imported_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'productId', v_row."product_id", 'version', v_row."version", 'releasedAt', v_row."released_at", 'endOfSupportAt', v_row."end_of_support_at", 'sbomSerial', v_row."sbom_serial", 'sbomSpec', v_row."sbom_spec", 'sbomComponents', v_row."sbom_component_count", 'sbomImportedAt', v_row."sbom_imported_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) from public, anon;
grant execute on function "better_supabase"."import_sbom"(uuid, uuid, jsonb, text, text) to authenticated, service_role;

-- The components of a version by name.
create or replace function "better_supabase"."list_sbom_components"(tenant uuid, version_id uuid, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_sbom_components.tenant is not null and coalesce(better_supabase.can('tenant', list_sbom_components.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'bomRef', t."bom_ref", 'type', t."component_type", 'name', t."name", 'version', t."component_version", 'purl', t."purl", 'cpe', t."cpe", 'supplier', t."supplier", 'licenses', to_jsonb(t."licenses"), 'hashes', t."hashes") order by t."name", t."component_version")
    from (
      select z.* from "better_supabase"."sbom_components" z
      where z."org_id" = list_sbom_components.tenant and z."version_id" = list_sbom_components.version_id
      order by z."name", z."component_version"
      limit least(greatest(coalesce(list_sbom_components.max_count, 1000), 1), 5000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_sbom_components"(uuid, uuid, integer) to authenticated, service_role;

-- Registers a vulnerability the organization tracks, or changes what a person
-- entered. A null argument keeps the stored value. cvss_version is 3.0, 3.1 or
-- 4.0; the TypeScript client parses the vector and passes the version and score.
create or replace function "better_supabase"."upsert_vulnerability"(tenant uuid, vuln_id text, summary text default null, details text default null, aliases text[] default null, cvss_vector text default null, cvss_version text default null, cvss_score numeric default null, affected_purls text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  v_id text := case when upper(trim(upsert_vulnerability.vuln_id)) like 'CVE-%' then upper(trim(upsert_vulnerability.vuln_id)) else trim(upsert_vulnerability.vuln_id) end;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vulnerability.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vulnerability.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(v_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$' then
    raise exception 'vuln_id must be a CVE, GHSA or other vulnerability id of 3 to 128 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vulnerability.summary) > 1000 or length(upsert_vulnerability.details) > 20000 or length(upsert_vulnerability.cvss_vector) > 300 then
    raise exception 'summary is at most 1000 characters, details 20000 and the CVSS vector 300' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_version is not null and upsert_vulnerability.cvss_version not in ('3.0', '3.1', '4.0') then
    raise exception 'cvss_version must be 3.0, 3.1 or 4.0' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vulnerability.cvss_score is not null and upsert_vulnerability.cvss_score not between 0 and 10 then
    raise exception 'cvss_score must be between 0 and 10' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."org_id" = upsert_vulnerability.tenant and y."vuln_id" = v_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vulnerabilities" ("org_id", "vuln_id", "summary", "details", "aliases", "cvss_vector", "cvss_version", "cvss_score", "severity", "affected_purls")
    values (upsert_vulnerability.tenant, v_id, nullif(trim(upsert_vulnerability.summary), ''), nullif(trim(upsert_vulnerability.details), ''),
      coalesce(upsert_vulnerability.aliases, '{}'::text[]), upsert_vulnerability.cvss_vector, upsert_vulnerability.cvss_version, upsert_vulnerability.cvss_score,
      (case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), coalesce(upsert_vulnerability.affected_purls, '{}'::text[]))
    returning * into v_row;
    null;
  else
    update "better_supabase"."vulnerabilities" y set
      "summary" = coalesce(nullif(trim(upsert_vulnerability.summary), ''), y."summary"),
      "details" = coalesce(nullif(trim(upsert_vulnerability.details), ''), y."details"),
      "aliases" = coalesce(upsert_vulnerability.aliases, y."aliases"),
      "cvss_vector" = coalesce(upsert_vulnerability.cvss_vector, y."cvss_vector"),
      "cvss_version" = coalesce(upsert_vulnerability.cvss_version, y."cvss_version"),
      "cvss_score" = coalesce(upsert_vulnerability.cvss_score, y."cvss_score"),
      "severity" = coalesce((case when upsert_vulnerability.cvss_score is null then null when upsert_vulnerability.cvss_score = 0 then 'none' when upsert_vulnerability.cvss_score < 4 then 'low' when upsert_vulnerability.cvss_score < 7 then 'medium' when upsert_vulnerability.cvss_score < 9 then 'high' else 'critical' end), y."severity"),
      "affected_purls" = coalesce(upsert_vulnerability.affected_purls, y."affected_purls"),
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) from public, anon;
grant execute on function "better_supabase"."upsert_vulnerability"(uuid, text, text, text, text[], text, text, numeric, text[]) to authenticated, service_role;

-- Stores what the vulnerability feed found for a tracked vulnerability: OSV
-- fields, the EPSS score and the CISA KEV entry. enrichment is { summary,
-- details, aliases, affectedPurls, cvssVector, cvssVersion, cvssScore, severity,
-- publishedAt, modifiedAt, epss: { score, percentile, date }, kev: { addedOn,
-- dueOn, ransomware }, references }. A summary or details a person wrote stay;
-- every other key replaces the stored value when it is present.
create or replace function "better_supabase"."record_vulnerability_enrichment"(tenant uuid, vuln_id text, enrichment jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vulnerabilities";
  v_old "better_supabase"."vulnerabilities";
  e jsonb := coalesce(record_vulnerability_enrichment.enrichment, '{}'::jsonb);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (record_vulnerability_enrichment.tenant is not null and coalesce(better_supabase.can('tenant', record_vulnerability_enrichment.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if jsonb_typeof(e) <> 'object' then
    raise exception 'enrichment must be an object' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."vulnerabilities" y
  where y."org_id" = record_vulnerability_enrichment.tenant and y."vuln_id" = record_vulnerability_enrichment.vuln_id
  for update;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  update "better_supabase"."vulnerabilities" y set
    "summary" = coalesce(y."summary", left(nullif(trim(e ->> 'summary'), ''), 1000)),
    "details" = coalesce(y."details", left(nullif(trim(e ->> 'details'), ''), 20000)),
    "aliases" = case when jsonb_typeof(e -> 'aliases') = 'array'
      then (select coalesce(array_agg(distinct a order by a), '{}'::text[]) from unnest(y."aliases" || array(select jsonb_array_elements_text(e -> 'aliases'))) a)
      else y."aliases" end,
    "affected_purls" = case when jsonb_typeof(e -> 'affectedPurls') = 'array'
      then array(select jsonb_array_elements_text(e -> 'affectedPurls'))
      else y."affected_purls" end,
    "cvss_vector" = coalesce(e ->> 'cvssVector', y."cvss_vector"),
    "cvss_version" = coalesce(e ->> 'cvssVersion', y."cvss_version"),
    "cvss_score" = coalesce((e ->> 'cvssScore')::numeric, y."cvss_score"),
    "severity" = coalesce(e ->> 'severity', (case when (e ->> 'cvssScore')::numeric is null then null when (e ->> 'cvssScore')::numeric = 0 then 'none' when (e ->> 'cvssScore')::numeric < 4 then 'low' when (e ->> 'cvssScore')::numeric < 7 then 'medium' when (e ->> 'cvssScore')::numeric < 9 then 'high' else 'critical' end), y."severity"),
    "published_at" = coalesce((e ->> 'publishedAt')::timestamptz, y."published_at"),
    "modified_at" = coalesce((e ->> 'modifiedAt')::timestamptz, y."modified_at"),
    "epss_score" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'score')::numeric else y."epss_score" end,
    "epss_percentile" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'percentile')::numeric else y."epss_percentile" end,
    "epss_date" = case when jsonb_typeof(e -> 'epss') = 'object' then (e -> 'epss' ->> 'date')::date else y."epss_date" end,
    "kev" = y."kev" or jsonb_typeof(e -> 'kev') = 'object',
    "kev_added_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'addedOn')::date else y."kev_added_on" end,
    "kev_due_on" = case when jsonb_typeof(e -> 'kev') = 'object' then (e -> 'kev' ->> 'dueOn')::date else y."kev_due_on" end,
    "kev_ransomware" = case when jsonb_typeof(e -> 'kev') = 'object' then coalesce((e -> 'kev' ->> 'ransomware')::boolean, false) else y."kev_ransomware" end,
    "reference_links" = case when jsonb_typeof(e -> 'references') = 'array' then e -> 'references' else y."reference_links" end,
    "enriched_at" = now(),
    "updated_at" = now()
  where y."id" = v_old."id"
  returning * into v_row;
  null;
  if v_row."kev" and not v_old."kev" then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'vulnId', v_row."vuln_id", 'aliases', to_jsonb(v_row."aliases"), 'summary', v_row."summary", 'details', v_row."details", 'cvssVector', v_row."cvss_vector", 'cvssVersion', v_row."cvss_version", 'cvssScore', v_row."cvss_score", 'severity', v_row."severity", 'epssScore', v_row."epss_score", 'epssPercentile', v_row."epss_percentile", 'epssDate', v_row."epss_date", 'kev', v_row."kev", 'kevAddedOn', v_row."kev_added_on", 'kevDueOn', v_row."kev_due_on", 'kevRansomware', v_row."kev_ransomware", 'affectedPurls', to_jsonb(v_row."affected_purls"), 'references', v_row."reference_links", 'publishedAt', v_row."published_at", 'modifiedAt', v_row."modified_at", 'enrichedAt', v_row."enriched_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
  raise exception 'enrichment holds a number or date that doesn''t parse' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."record_vulnerability_enrichment"(uuid, text, jsonb) to authenticated, service_role;

-- The vulnerabilities to enrich next, never enriched first: { organizationId,
-- vulnId } rows for a cron. The service role may pass a null tenant to cover
-- every organization. stale_after defaults to one day.
create or replace function "better_supabase"."vulnerabilities_due"(tenant uuid default null, max_count integer default null, stale_after interval default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (vulnerabilities_due.tenant is not null and coalesce(better_supabase.can('tenant', vulnerabilities_due.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', t."org_id", 'vulnId', t."vuln_id") order by t."enriched_at" nulls first, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where (vulnerabilities_due.tenant is null or y."org_id" = vulnerabilities_due.tenant)
        and (y."enriched_at" is null or y."enriched_at" < now() - coalesce(vulnerabilities_due.stale_after, interval '1 day'))
      order by y."enriched_at" nulls first, y."vuln_id"
      limit least(greatest(coalesce(vulnerabilities_due.max_count, 25), 1), 500)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) from public, anon;
grant execute on function "better_supabase"."vulnerabilities_due"(uuid, integer, interval) to authenticated, service_role;

-- The tracked vulnerabilities: exploited ones first, then the likeliest to be
-- exploited (EPSS), then the highest CVSS score.
create or replace function "better_supabase"."list_vulnerabilities"(tenant uuid, kev_only boolean default false, max_count integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', list_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', t."id", 'organizationId', t."org_id", 'vulnId', t."vuln_id", 'aliases', to_jsonb(t."aliases"), 'summary', t."summary", 'details', t."details", 'cvssVector', t."cvss_vector", 'cvssVersion', t."cvss_version", 'cvssScore', t."cvss_score", 'severity', t."severity", 'epssScore', t."epss_score", 'epssPercentile', t."epss_percentile", 'epssDate', t."epss_date", 'kev', t."kev", 'kevAddedOn', t."kev_added_on", 'kevDueOn', t."kev_due_on", 'kevRansomware', t."kev_ransomware", 'affectedPurls', to_jsonb(t."affected_purls"), 'references', t."reference_links", 'publishedAt', t."published_at", 'modifiedAt', t."modified_at", 'enrichedAt', t."enriched_at", 'createdAt', t."created_at", 'updatedAt', t."updated_at") order by t."kev" desc, t."epss_score" desc nulls last, t."cvss_score" desc nulls last, t."vuln_id")
    from (
      select y.* from "better_supabase"."vulnerabilities" y
      where y."org_id" = list_vulnerabilities.tenant
        and (not coalesce(list_vulnerabilities.kev_only, false) or y."kev")
      order by y."kev" desc, y."epss_score" desc nulls last, y."cvss_score" desc nulls last, y."vuln_id"
      limit least(greatest(coalesce(list_vulnerabilities.max_count, 200), 1), 1000)
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) from public, anon;
grant execute on function "better_supabase"."list_vulnerabilities"(uuid, boolean, integer) to authenticated, service_role;

-- The tracked vulnerabilities that match components of a version by package,
-- with the product's VEX status for each. A version without its own statement
-- falls back to the statement for every version. Matching is by package, not by
-- affected version range, so each row is a candidate to triage.
create or replace function "better_supabase"."version_exposure"(tenant uuid, version_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (version_exposure.tenant is not null and coalesce(better_supabase.can('tenant', version_exposure.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = version_exposure.version_id and y."org_id" = version_exposure.tenant
  ) then
    raise exception 'no such product version in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'vulnerabilityId', t.vulnerability_id, 'vulnId', t.vuln_id, 'severity', t.severity, 'cvssScore', t.cvss_score,
      'epssScore', t.epss_score, 'kev', t.kev, 'componentId', t.component_id, 'componentName', t.component_name,
      'componentVersion', t.component_version, 'purl', t.purl, 'vexStatus', t.vex_status
    ) order by t.kev desc, t.cvss_score desc nulls last, t.vuln_id, t.component_name)
    from (
      select y."id" as vulnerability_id, y."vuln_id" as vuln_id, y."severity" as severity,
        y."cvss_score" as cvss_score, y."epss_score" as epss_score, y."kev" as kev,
        z."id" as component_id, z."name" as component_name, z."component_version" as component_version,
        z."purl" as purl,
        (select w."status" from "better_supabase"."vex_statements" w
          where w."org_id" = y."org_id" and w."vulnerability_id" = y."id"
            and w."product_id" = ver."product_id"
            and (w."version_id" = ver."id" or w."version_id" is null)
          order by (w."version_id" is null) limit 1) as vex_status
      from "better_supabase"."advisory_product_versions" ver
      join "better_supabase"."sbom_components" z on z."org_id" = ver."org_id" and z."version_id" = ver."id"
      join "better_supabase"."vulnerabilities" y on y."org_id" = ver."org_id" and z."package_purl" = any (y."affected_purls")
      where ver."id" = version_exposure.version_id and ver."org_id" = version_exposure.tenant
      limit 5000
    ) t
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."version_exposure"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."version_exposure"(uuid, uuid) to authenticated, service_role;

-- Sets the product's statement for a vulnerability, for one version or, with a
-- null version_id, for every version. not_affected needs a justification; the
-- other statuses take none. affected needs an action_statement, as OpenVEX
-- requires. A change raises the product's OpenVEX document version.
create or replace function "better_supabase"."upsert_vex_statement"(tenant uuid, product_id uuid, vulnerability_id uuid, status text, version_id uuid default null, justification text default null, impact_statement text default null, action_statement text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."vex_statements";
  v_old "better_supabase"."vex_statements";
  v_vuln text;
  v_label text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_vex_statement.tenant is not null and coalesce(better_supabase.can('tenant', upsert_vex_statement.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_vex_statement.status, '') not in ('not_affected', 'affected', 'fixed', 'under_investigation') then
    raise exception 'status must be one of not_affected, affected, fixed, under_investigation' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'not_affected' and (upsert_vex_statement.justification is null and nullif(trim(upsert_vex_statement.impact_statement), '') is null) then
    raise exception 'not_affected needs a justification or an impact statement' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.status = 'affected' and nullif(trim(upsert_vex_statement.action_statement), '') is null then
    raise exception 'affected needs an action_statement: what users should do about it' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_vex_statement.justification is not null and (upsert_vex_statement.status <> 'not_affected' or upsert_vex_statement.justification not in ('component_not_present', 'vulnerable_code_not_present', 'vulnerable_code_not_in_execute_path', 'vulnerable_code_cannot_be_controlled_by_adversary', 'inline_mitigations_already_exist')) then
    raise exception 'a justification applies to not_affected and is one of the OpenVEX justifications' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(upsert_vex_statement.impact_statement) > 5000 or length(upsert_vex_statement.action_statement) > 5000 then
    raise exception 'impact_statement and action_statement are at most 5000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_vex_statement.product_id and y."org_id" = upsert_vex_statement.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select y."vuln_id" into v_vuln from "better_supabase"."vulnerabilities" y
  where y."id" = upsert_vex_statement.vulnerability_id and y."org_id" = upsert_vex_statement.tenant;
  if not found then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_vex_statement.version_id is not null and not exists (
    select 1 from "better_supabase"."advisory_product_versions" y
    where y."id" = upsert_vex_statement.version_id and y."org_id" = upsert_vex_statement.tenant
      and y."product_id" = upsert_vex_statement.product_id
  ) then
    raise exception 'no such version of this product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select * into v_old from "better_supabase"."vex_statements" w
  where w."org_id" = upsert_vex_statement.tenant and w."product_id" = upsert_vex_statement.product_id
    and w."vulnerability_id" = upsert_vex_statement.vulnerability_id
    and w."version_id" is not distinct from upsert_vex_statement.version_id
  for update;
  if v_old."id" is null then
    insert into "better_supabase"."vex_statements" ("org_id", "product_id", "version_id", "vulnerability_id", "status", "justification", "impact_statement", "action_statement", "created_by")
    values (upsert_vex_statement.tenant, upsert_vex_statement.product_id, upsert_vex_statement.version_id, upsert_vex_statement.vulnerability_id, upsert_vex_statement.status,
      upsert_vex_statement.justification, nullif(trim(upsert_vex_statement.impact_statement), ''), nullif(trim(upsert_vex_statement.action_statement), ''), (select auth.uid()))
    returning * into v_row;
  else
    update "better_supabase"."vex_statements" w set
      "status" = upsert_vex_statement.status,
      "justification" = upsert_vex_statement.justification,
      "impact_statement" = nullif(trim(upsert_vex_statement.impact_statement), ''),
      "action_statement" = nullif(trim(upsert_vex_statement.action_statement), ''),
      "updated_at" = now()
    where w."id" = v_old."id"
    returning * into v_row;
  end if;
  if v_old."id" is null
    or (v_old."status", v_old."justification", v_old."impact_statement", v_old."action_statement")
      is distinct from (v_row."status", v_row."justification", v_row."impact_statement", v_row."action_statement") then
    update "better_supabase"."advisory_products" y set "vex_version" = y."vex_version" + 1
    where y."id" = v_row."product_id" and y."org_id" = v_row."org_id";
  end if;
  null;
  select y."version" into v_label from "better_supabase"."advisory_product_versions" y where y."id" = v_row."version_id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'productId', v_row."product_id", 'versionId', v_row."version_id", 'version', v_label, 'vulnerabilityId', v_row."vulnerability_id", 'vulnId', v_vuln, 'status', v_row."status", 'justification', v_row."justification", 'impactStatement', v_row."impact_statement", 'actionStatement', v_row."action_statement", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) from public, anon;
grant execute on function "better_supabase"."upsert_vex_statement"(uuid, uuid, uuid, text, uuid, text, text, text) to authenticated, service_role;

-- The product's statements, with the vulnerability id and version they name.
-- With version_id: the ones for that version and for every version.
create or replace function "better_supabase"."list_vex_statements"(tenant uuid, product_id uuid, version_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_vex_statements.tenant is not null and coalesce(better_supabase.can('tenant', list_vex_statements.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', w."id", 'organizationId', w."org_id", 'productId', w."product_id", 'versionId', w."version_id", 'version', ver."version", 'vulnerabilityId', w."vulnerability_id", 'vulnId', y."vuln_id", 'status', w."status", 'justification', w."justification", 'impactStatement', w."impact_statement", 'actionStatement', w."action_statement", 'createdBy', w."created_by", 'createdAt', w."created_at", 'updatedAt', w."updated_at") order by y."vuln_id", ver."version" nulls first)
    from "better_supabase"."vex_statements" w
    join "better_supabase"."vulnerabilities" y on y."id" = w."vulnerability_id" and y."org_id" = w."org_id"
    left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
    where w."org_id" = list_vex_statements.tenant and w."product_id" = list_vex_statements.product_id
      and (list_vex_statements.version_id is null or w."version_id" is null or w."version_id" = list_vex_statements.version_id)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) from public, anon;
grant execute on function "better_supabase"."list_vex_statements"(uuid, uuid, uuid) to authenticated, service_role;

-- Creates a draft advisory about a product and the vulnerabilities it covers,
-- or, with advisory_id, changes one. The tracking id (the CSAF tracking.id,
-- such as ACME-SA-2026-001) can't change after the first publication.
create or replace function "better_supabase"."upsert_advisory"(tenant uuid, tracking_id text, title text, summary text, product_id uuid, vulnerability_ids uuid[], severity text default null, advisory_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_ids uuid[] := coalesce(upsert_advisory.vulnerability_ids, '{}'::uuid[]);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_advisory.tenant is not null and coalesce(better_supabase.can('tenant', upsert_advisory.tenant, 'advisories.write'), false))) then
    raise exception 'not allowed to change advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(upsert_advisory.tracking_id, '') !~ '^[A-Za-z0-9][A-Za-z0-9._-]{2,99}$' then
    raise exception 'tracking_id must be 3 to 100 letters, digits, dots, dashes and underscores' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if coalesce(length(trim(upsert_advisory.title)), 0) not between 1 and 300 or length(upsert_advisory.summary) > 10000 then
    raise exception 'title must be 1 to 300 characters and summary at most 10000' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if upsert_advisory.severity is not null and upsert_advisory.severity not in ('none', 'low', 'medium', 'high', 'critical') then
    raise exception 'severity must be one of none, low, medium, high, critical' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if cardinality(v_ids) > 500 then
    raise exception 'an advisory covers at most 500 vulnerabilities' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."advisory_products" y
    where y."id" = upsert_advisory.product_id and y."org_id" = upsert_advisory.tenant
  ) then
    raise exception 'no such product in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if (select count(*) from "better_supabase"."vulnerabilities" y where y."org_id" = upsert_advisory.tenant and y."id" = any (v_ids))
    <> (select count(distinct i) from unnest(v_ids) i) then
    raise exception 'no such vulnerability in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if upsert_advisory.advisory_id is not null then
    select * into v_old from "better_supabase"."advisories" y
    where y."id" = upsert_advisory.advisory_id and y."org_id" = upsert_advisory.tenant
    for update;
    if not found then
      raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
    end if;
    if v_old."initial_release_at" is not null and v_old."tracking_id" <> upsert_advisory.tracking_id then
      raise exception 'a published advisory keeps its tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
  end if;
  if v_old."id" is null then
    insert into "better_supabase"."advisories" ("org_id", "tracking_id", "title", "summary", "product_id", "severity", "created_by")
    values (upsert_advisory.tenant, upsert_advisory.tracking_id, trim(upsert_advisory.title), nullif(trim(upsert_advisory.summary), ''), upsert_advisory.product_id, upsert_advisory.severity, (select auth.uid()))
    returning * into v_row;
    null;
  else
    update "better_supabase"."advisories" y set
      "tracking_id" = upsert_advisory.tracking_id,
      "title" = trim(upsert_advisory.title),
      "summary" = nullif(trim(upsert_advisory.summary), ''),
      "product_id" = upsert_advisory.product_id,
      "severity" = upsert_advisory.severity,
      "updated_at" = now()
    where y."id" = v_old."id"
    returning * into v_row;
    null;
  end if;
  delete from "better_supabase"."advisory_vulnerabilities" k where k."org_id" = v_row."org_id" and k."advisory_id" = v_row."id";
  insert into "better_supabase"."advisory_vulnerabilities" ("org_id", "advisory_id", "vulnerability_id")
  select v_row."org_id", v_row."id", i from (select distinct unnest(v_ids) as i) d;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object('vulnerabilityIds', to_jsonb(array(select distinct unnest(v_ids))));
exception when unique_violation then
  raise exception 'another advisory of this organization has this tracking id' using errcode = '22023', hint = 'ADVISORY_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_advisory"(uuid, text, text, text, uuid, uuid[], text, uuid) to authenticated, service_role;

-- Publishes an advisory as interim or final, or publishes a new revision of one
-- already published. The CSAF document version and revision history advance on
-- every call, and the document as published is kept as an immutable revision
-- that get_published_advisory serves. A final advisory can't go back to
-- interim. Needs advisories.publish.
create or replace function "better_supabase"."publish_advisory"(tenant uuid, advisory_id uuid, status text default 'final', note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_old "better_supabase"."advisories";
  v_revision integer;
  v_now timestamptz := now();
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (publish_advisory.tenant is not null and coalesce(better_supabase.can('tenant', publish_advisory.tenant, 'advisories.publish'), false))) then
    raise exception 'not allowed to publish advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if coalesce(publish_advisory.status, '') not in ('interim', 'final') then
    raise exception 'status must be interim or final' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if length(publish_advisory.note) > 1000 then
    raise exception 'note is at most 1000 characters' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select * into v_old from "better_supabase"."advisories" y
  where y."id" = publish_advisory.advisory_id and y."org_id" = publish_advisory.tenant
  for update;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  if v_old."status" = 'final' and publish_advisory.status = 'interim' then
    raise exception 'a final advisory can''t go back to interim' using errcode = '55000', hint = 'ADVISORY_FINAL';
  end if;
  if not exists (select 1 from "better_supabase"."advisory_vulnerabilities" k where k."org_id" = v_old."org_id" and k."advisory_id" = v_old."id") then
    raise exception 'an advisory needs at least one vulnerability before it is published' using errcode = '55000', hint = 'ADVISORY_EMPTY';
  end if;
  v_revision := v_old."revision" + 1;
  update "better_supabase"."advisories" y set
    "status" = publish_advisory.status,
    "revision" = v_revision,
    "initial_release_at" = coalesce(y."initial_release_at", v_now),
    "current_release_at" = v_now,
    "revision_history" = y."revision_history" || jsonb_build_array(jsonb_build_object(
      'number', v_revision::text,
      'date', to_jsonb(v_now),
      'summary', coalesce(nullif(trim(publish_advisory.note), ''), case when y."initial_release_at" is null then 'Initial release' else 'Revised' end))),
    "updated_at" = v_now
  where y."id" = v_old."id"
  returning * into v_row;
  insert into "better_supabase"."advisory_revisions" ("org_id", "advisory_id", "revision", "document", "published_by", "published_at")
  values (v_row."org_id", v_row."id", v_revision, jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."org_id" = y."org_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id")), (select auth.uid()), v_now);
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."publish_advisory"(uuid, uuid, text, text) to authenticated, service_role;

-- The organization's advisories, the newest first, optionally of one status.
create or replace function "better_supabase"."list_advisories"(tenant uuid, status text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_advisories.tenant is not null and coalesce(better_supabase.can('tenant', list_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") order by y."created_at" desc)
    from "better_supabase"."advisories" y
    where y."org_id" = list_advisories.tenant
      and (list_advisories.status is null or y."status" = list_advisories.status)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_advisories"(uuid, text) from public, anon;
grant execute on function "better_supabase"."list_advisories"(uuid, text) to authenticated, service_role;

-- One advisory with the ids of the vulnerabilities it covers.
create or replace function "better_supabase"."get_advisory"(tenant uuid, advisory_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (get_advisory.tenant is not null and coalesce(better_supabase.can('tenant', get_advisory.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."advisories" y
  where y."id" = get_advisory.advisory_id and y."org_id" = get_advisory.tenant;
  if not found then
    raise exception 'no such advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', v_row."summary", 'productId', v_row."product_id", 'severity', v_row."severity", 'status', v_row."status", 'revision', v_row."revision", 'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") || jsonb_build_object(
    'revisionHistory', v_row."revision_history",
    'vulnerabilityIds', coalesce((select jsonb_agg(k."vulnerability_id") from "better_supabase"."advisory_vulnerabilities" k where k."org_id" = v_row."org_id" and k."advisory_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_advisory"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."get_advisory"(uuid, uuid) to authenticated, service_role;

-- A published advisory as it was published: the snapshot of its latest
-- revision, or of revision when given, with everything a CSAF document needs.
-- Edits after publication change the draft, never this. An advisory published
-- before revisions were kept is read live until its next publication. Service
-- role only, for the public /.well-known/csaf handler.

create or replace function "better_supabase"."get_published_advisory"(tenant uuid, tracking_id text, revision integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."advisories";
  v_document jsonb;
begin
  select * into v_row from "better_supabase"."advisories" y
  where y."org_id" = get_published_advisory.tenant and y."tracking_id" = get_published_advisory.tracking_id
    and y."initial_release_at" is not null;
  if not found then
    raise exception 'no such published advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  select z."document" into v_document from "better_supabase"."advisory_revisions" z
  where z."org_id" = v_row."org_id" and z."advisory_id" = v_row."id"
    and (get_published_advisory.revision is null or z."revision" = get_published_advisory.revision)
  order by z."revision" desc
  limit 1;
  if v_document is not null then
    return v_document;
  end if;
  if get_published_advisory.revision is not null and get_published_advisory.revision <> v_row."revision" then
    raise exception 'no such revision of this advisory in this organization' using errcode = 'P0002', hint = 'ADVISORY_NOT_FOUND';
  end if;
  return jsonb_build_object(
    'trackingId', v_row."tracking_id", 'title', v_row."title", 'summary', coalesce(v_row."summary", ''),
    'status', v_row."status", 'version', v_row."revision",
    'initialReleaseAt', v_row."initial_release_at", 'currentReleaseAt', v_row."current_release_at",
    'revisionHistory', v_row."revision_history",
    'product', (select jsonb_build_object('key', y."key", 'name', y."name",
      'versions', (select coalesce(jsonb_agg(ver."version" order by ver."created_at", ver."version"), '[]'::jsonb)
        from "better_supabase"."advisory_product_versions" ver where ver."org_id" = y."org_id" and ver."product_id" = y."id"))
      from "better_supabase"."advisory_products" y where y."id" = v_row."product_id"),
    'vulnerabilities', (select coalesce(jsonb_agg(jsonb_build_object(
        'vulnId', z."vuln_id", 'aliases', to_jsonb(z."aliases"), 'summary', z."summary", 'details', z."details",
        'cvssVector', z."cvss_vector", 'cvssVersion', z."cvss_version", 'cvssScore', z."cvss_score",
        'kevAddedOn', z."kev_added_on",
        'statements', (select coalesce(jsonb_agg(jsonb_build_object(
            'version', ver."version", 'status', w."status", 'justification', w."justification",
            'impactStatement', w."impact_statement", 'actionStatement', w."action_statement"
          ) order by ver."version" nulls first), '[]'::jsonb)
          from "better_supabase"."vex_statements" w left join "better_supabase"."advisory_product_versions" ver on ver."id" = w."version_id"
          where w."vulnerability_id" = z."id" and w."product_id" = v_row."product_id")
      ) order by z."vuln_id"), '[]'::jsonb)
      from "better_supabase"."advisory_vulnerabilities" k join "better_supabase"."vulnerabilities" z on z."id" = k."vulnerability_id"
      where k."advisory_id" = v_row."id"));
end;
$$;
revoke execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."get_published_advisory"(uuid, text, integer) to service_role;

-- The published advisories for the CSAF index, the newest release first, as
-- their latest revision has them.
create or replace function "better_supabase"."list_published_advisories"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'trackingId', y."tracking_id", 'title', coalesce(z."document" ->> 'title', y."title"),
      'status', coalesce(z."document" ->> 'status', y."status"), 'version', coalesce(z."revision", y."revision"),
      'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', coalesce(z."published_at", y."current_release_at")
    ) order by coalesce(z."published_at", y."current_release_at") desc)
    from "better_supabase"."advisories" y
    left join lateral (
      select w.* from "better_supabase"."advisory_revisions" w
      where w."org_id" = y."org_id" and w."advisory_id" = y."id"
      order by w."revision" desc
      limit 1
    ) z on true
    where y."org_id" = list_published_advisories.tenant and y."initial_release_at" is not null
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_published_advisories"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."list_published_advisories"(uuid) to service_role;

-- The organization's advisories as a keyset page, newest first (ADR 1077). filters is { status, severity, productId (each a value or a list), search (title, tracking id, summary), sort (createdAt, trackingId, title), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_advisories"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_advisories.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_advisories.tenant is not null and coalesce(better_supabase.can('tenant', page_advisories.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'severity') then
      raise exception 'facet is one of status, severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (y."status"::text)::text when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'trackingId', 'title') then
    raise exception 'sort is one of createdAt, trackingId, title' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."created_at" >= (v_after ->> 0)::timestamptz
          and (
            (y."created_at" > (v_after ->> 0)::timestamptz)
            or (y."created_at" = (v_after ->> 0)::timestamptz and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."created_at" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."created_at")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."created_at", y."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by y."created_at" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."tracking_id" >= (v_after ->> 0)::text
          and (
            (y."tracking_id" > (v_after ->> 0)::text)
            or (y."tracking_id" = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by y."tracking_id" asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'trackingId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."tracking_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."tracking_id", y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."tracking_id" desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          lower(y."title") >= (v_after ->> 0)::text
          and (
            (lower(y."title") > (v_after ->> 0)::text)
            or (lower(y."title") = (v_after ->> 0)::text and y."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by lower(y."title") asc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'trackingId', y."tracking_id", 'title', y."title", 'summary', y."summary", 'productId', y."product_id", 'severity', y."severity", 'status', y."status", 'revision', y."revision", 'initialReleaseAt', y."initial_release_at", 'currentReleaseAt', y."current_release_at", 'createdBy', y."created_by", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((lower(y."title"))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (lower(y."title"), y."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(y."title") desc, y."id" desc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."advisories" y
      where y."org_id" = page_advisories.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or y."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or y."severity"::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'productId' is not null
        and jsonb_typeof(v_filters -> 'productId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'productId') = 'array'
          and jsonb_array_length(v_filters -> 'productId') = 0
        )
      )
      or y."product_id" = any((case
        when jsonb_typeof(v_filters -> 'productId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'productId'))
        else array[v_filters ->> 'productId']
      end)::uuid[])
    )
        and (v_search is null or y."title" ilike v_search or y."tracking_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_advisories"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_advisories"(uuid, jsonb) to authenticated, service_role;

-- The tracked vulnerabilities as a keyset page, by id (ADR 1077). filters is { severity (a value or a list), kev (true keeps exploited ones), search (id, summary), sort (vulnId, cvssScore, epssScore), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_vulnerabilities"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_vulnerabilities.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_vulnerabilities.tenant is not null and coalesce(better_supabase.can('tenant', page_vulnerabilities.tenant, 'advisories.read'), false))) then
    raise exception 'not allowed to read advisories' using errcode = '42501', hint = 'ADVISORY_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('severity') then
      raise exception 'facet is one of severity' using errcode = '22023', hint = 'ADVISORY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'severity' then (coalesce(y."severity"::text, 'none'))::text end) as v
      from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('vulnId', 'cvssScore', 'epssScore') then
    raise exception 'sort is one of vulnId, cvssScore, epssScore' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (y."vuln_id", y."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by y."vuln_id" asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'vulnId' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((y."vuln_id")::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          y."vuln_id" <= (v_after ->> 0)::text
          and (
            (y."vuln_id" < (v_after ->> 0)::text)
            or (y."vuln_id" = (v_after ->> 0)::text and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by y."vuln_id" desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."cvss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."cvss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'cvssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."cvss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."cvss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."cvss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."cvss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."cvss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (coalesce(y."epss_score", -1), y."id") > ((v_after ->> 0)::numeric, (v_after ->> 1)::uuid))
      order by coalesce(y."epss_score", -1) asc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  elsif v_sort = 'epssScore' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ADVISORY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'vulnId', y."vuln_id", 'aliases', to_jsonb(y."aliases"), 'summary', y."summary", 'details', y."details", 'cvssVector', y."cvss_vector", 'cvssVersion', y."cvss_version", 'cvssScore', y."cvss_score", 'severity', y."severity", 'epssScore', y."epss_score", 'epssPercentile', y."epss_percentile", 'epssDate', y."epss_date", 'kev', y."kev", 'kevAddedOn', y."kev_added_on", 'kevDueOn', y."kev_due_on", 'kevRansomware', y."kev_ransomware", 'affectedPurls', to_jsonb(y."affected_purls"), 'references', y."reference_links", 'publishedAt', y."published_at", 'modifiedAt', y."modified_at", 'enrichedAt', y."enriched_at", 'createdAt', y."created_at", 'updatedAt', y."updated_at") as j, jsonb_build_array((coalesce(y."epss_score", -1))::text, (y."id")::text) as k
    from (
      select * from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
        and (v_after is null or (
          coalesce(y."epss_score", -1) <= (v_after ->> 0)::numeric
          and (
            (coalesce(y."epss_score", -1) < (v_after ->> 0)::numeric)
            or (coalesce(y."epss_score", -1) = (v_after ->> 0)::numeric and y."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(y."epss_score", -1) desc, y."id" asc
      limit v_limit + 1
    ) y
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."vulnerabilities" y
      where y."org_id" = page_vulnerabilities.tenant
        and (
      not (
        v_filters -> 'severity' is not null
        and jsonb_typeof(v_filters -> 'severity') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'severity') = 'array'
          and jsonb_array_length(v_filters -> 'severity') = 0
        )
      )
      or (coalesce(y."severity"::text, 'none'))::text = any((case
        when jsonb_typeof(v_filters -> 'severity') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'severity'))
        else array[v_filters ->> 'severity']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'kev') = 'array' then v_filters #>> '{kev,0}' else v_filters ->> 'kev' end, '') = 'true', false) or y."kev")
        and (v_search is null or y."vuln_id" ilike v_search or y."summary" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_vulnerabilities"(uuid, jsonb) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."advisory_products" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_products" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_products" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_products" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_product_versions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_product_versions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_product_versions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_product_versions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."sbom_components" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."sbom_components" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."sbom_components" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."sbom_components" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vulnerabilities" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vulnerabilities" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vulnerabilities" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vulnerabilities" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."vex_statements" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."vex_statements" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."vex_statements" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."vex_statements" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisories" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisories" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisories" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisories" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_vulnerabilities" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_vulnerabilities" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_vulnerabilities" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_vulnerabilities" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."advisory_revisions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('advisories.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."advisory_revisions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."advisory_revisions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."advisory_revisions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."advisory_products"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vulnerabilities"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."vex_statements"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."advisories"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_180_advisories.sql
-- better-supabase module: advisories
-- @bsb-block-data advisories
-- @bsb-hash sha256:094b7d1f5a897653ebe15e328532177af1785e66afc5a320404d736edb77b705
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('advisories', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
