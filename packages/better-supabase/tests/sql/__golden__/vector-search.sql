-- ==== alone: schema supabase/schemas/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block vector-search@2 managed
-- @bsb-hash sha256:dfb5926803fb3f01f1bdab4e2af760dea49ad3570d13abc9984b7682fe2d755a
-- search_<table>(query, k) for each table in vectorSearch: the k nearest rows the caller can read, with pgvector iterative index scans so RLS filters still return k rows. search_<table>_scores returns each row's rank, and its score only to the service role.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists vector with schema extensions;

-- Functions for the tables in `vectorSearch` (better-supabase.config.ts); `upgrade` rewrites them.
-- They are security invoker, so RLS (a tenant policy, say) filters inside the
-- index scan. hnsw.iterative_scan keeps scanning until k visible rows are found
-- (pgvector 0.8+) instead of returning fewer.

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block-data vector-search
-- @bsb-hash sha256:f0bfec18205b7f1d189f070ed799f686ca698e9cb76ddbfb73ba4dd0f3d30137
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "vector" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('vector-search', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block vector-search@2 managed
-- @bsb-hash sha256:dfb5926803fb3f01f1bdab4e2af760dea49ad3570d13abc9984b7682fe2d755a
-- search_<table>(query, k) for each table in vectorSearch: the k nearest rows the caller can read, with pgvector iterative index scans so RLS filters still return k rows. search_<table>_scores returns each row's rank, and its score only to the service role.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists vector with schema extensions;

-- Functions for the tables in `vectorSearch` (better-supabase.config.ts); `upgrade` rewrites them.
-- They are security invoker, so RLS (a tenant policy, say) filters inside the
-- index scan. hnsw.iterative_scan keeps scanning until k visible rows are found
-- (pgvector 0.8+) instead of returning fewer.

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block-data vector-search
-- @bsb-hash sha256:f0bfec18205b7f1d189f070ed799f686ca698e9cb76ddbfb73ba4dd0f3d30137
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "vector" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('vector-search', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block vector-search@2 managed
-- @bsb-hash sha256:e04fe0cb646fe5a5e80aa5a79493ba19b28e3c9199d5e503660baa2266525d4c
-- search_<table>(query, k) for each table in vectorSearch: the k nearest rows the caller can read, with pgvector iterative index scans so RLS filters still return k rows. search_<table>_scores returns each row's rank, and its score only to the service role.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create extension if not exists vector with schema extensions;

-- Functions for the tables in `vectorSearch` (better-supabase.config.ts); `upgrade` rewrites them.
-- They are security invoker, so RLS (a tenant policy, say) filters inside the
-- index scan. hnsw.iterative_scan keeps scanning until k visible rows are found
-- (pgvector 0.8+) instead of returning fewer.

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block-data vector-search
-- @bsb-hash sha256:f0bfec18205b7f1d189f070ed799f686ca698e9cb76ddbfb73ba4dd0f3d30137
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "vector" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('vector-search', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block vector-search@2 managed
-- @bsb-hash sha256:dfb5926803fb3f01f1bdab4e2af760dea49ad3570d13abc9984b7682fe2d755a
-- search_<table>(query, k) for each table in vectorSearch: the k nearest rows the caller can read, with pgvector iterative index scans so RLS filters still return k rows. search_<table>_scores returns each row's rank, and its score only to the service role.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists vector with schema extensions;

-- Functions for the tables in `vectorSearch` (better-supabase.config.ts); `upgrade` rewrites them.
-- They are security invoker, so RLS (a tenant policy, say) filters inside the
-- index scan. hnsw.iterative_scan keeps scanning until k visible rows are found
-- (pgvector 0.8+) instead of returning fewer.

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_018_vector_search.sql
-- better-supabase module: vector-search
-- @bsb-block-data vector-search
-- @bsb-hash sha256:f0bfec18205b7f1d189f070ed799f686ca698e9cb76ddbfb73ba4dd0f3d30137
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "vector" with schema "extensions";

insert into better_supabase.blocks (name, version, mode)
values ('vector-search', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
