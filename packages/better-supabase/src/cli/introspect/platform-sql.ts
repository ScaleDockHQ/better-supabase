/**
 * The part of a hosted Supabase database that app SQL refers to, for replaying
 * SQL files into an in-memory Postgres (`replay.ts`). It holds shapes, not
 * behavior: a function here has the right signature and an empty body, because
 * a replay reads the catalog afterwards and never runs the app.
 */

/** Roles, schemas, Auth, Storage and Realtime, as a new project has them. */
export const PLATFORM_SQL = `
create role anon nologin noinherit;
create role authenticated nologin noinherit;
create role service_role nologin noinherit bypassrls;
create role authenticator login noinherit;
create role supabase_admin superuser;
create role supabase_auth_admin login noinherit;
create role supabase_storage_admin login noinherit;
create role supabase_realtime_admin nologin noinherit;
create role supabase_functions_admin nologin noinherit;
create role supabase_replication_admin login;
create role supabase_read_only_user login bypassrls;
create role supabase_etl_admin login;
create role supabase_privileged_role nologin;
create role dashboard_user nologin;
create role pgbouncer login;
grant anon, authenticated, service_role to authenticator;

create schema extensions;
create schema auth;
create schema storage;
create schema realtime;
create schema graphql;
create schema graphql_public;
create schema supabase_functions;
grant usage on schema public, extensions, auth, storage, realtime, graphql, graphql_public, supabase_functions to anon, authenticated, service_role;
grant usage on schema auth to supabase_auth_admin;

alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;

create extension pgcrypto with schema extensions;
create extension "uuid-ossp" with schema extensions;

create type auth.aal_level as enum ('aal1', 'aal2', 'aal3');
create type auth.factor_type as enum ('totp', 'webauthn', 'phone');
create type auth.factor_status as enum ('unverified', 'verified');

create table auth.users (
  instance_id uuid, id uuid primary key, aud varchar(255), role varchar(255), email varchar(255),
  encrypted_password varchar(255), email_confirmed_at timestamptz, invited_at timestamptz,
  confirmation_token varchar(255), confirmation_sent_at timestamptz, recovery_token varchar(255),
  recovery_sent_at timestamptz, email_change_token_new varchar(255), email_change varchar(255),
  email_change_sent_at timestamptz, last_sign_in_at timestamptz, raw_app_meta_data jsonb,
  raw_user_meta_data jsonb, is_super_admin boolean, created_at timestamptz, updated_at timestamptz,
  phone text unique default null, phone_confirmed_at timestamptz, phone_change text default '',
  phone_change_token varchar(255) default '', phone_change_sent_at timestamptz,
  confirmed_at timestamptz generated always as (least(email_confirmed_at, phone_confirmed_at)) stored,
  email_change_token_current varchar(255) default '', email_change_confirm_status smallint default 0,
  banned_until timestamptz, reauthentication_token varchar(255) default '', reauthentication_sent_at timestamptz,
  is_sso_user boolean not null default false, deleted_at timestamptz, is_anonymous boolean not null default false
);
create table auth.identities (
  provider_id text not null, user_id uuid not null references auth.users on delete cascade,
  identity_data jsonb not null, provider text not null, last_sign_in_at timestamptz, created_at timestamptz,
  updated_at timestamptz, email text generated always as (lower(identity_data ->> 'email')) stored,
  id uuid primary key default gen_random_uuid(), unique (provider_id, provider)
);
create table auth.sessions (
  id uuid primary key, user_id uuid not null references auth.users on delete cascade, created_at timestamptz,
  updated_at timestamptz, factor_id uuid, aal auth.aal_level, not_after timestamptz, refreshed_at timestamp,
  user_agent text, ip inet, tag text, oauth_client_id uuid, refresh_token_hmac_key text,
  refresh_token_counter bigint, scopes text
);
create table auth.refresh_tokens (
  instance_id uuid, id bigserial primary key, token varchar(255) unique, user_id varchar(255), revoked boolean,
  created_at timestamptz, updated_at timestamptz, parent varchar(255),
  session_id uuid references auth.sessions on delete cascade
);
create table auth.mfa_factors (
  id uuid primary key, user_id uuid not null references auth.users on delete cascade, friendly_name text,
  factor_type auth.factor_type not null, status auth.factor_status not null, created_at timestamptz not null,
  updated_at timestamptz not null, secret text, phone text, last_challenged_at timestamptz unique,
  web_authn_credential jsonb, web_authn_aaguid uuid, last_webauthn_challenge_data jsonb
);
create table auth.audit_log_entries (
  instance_id uuid, id uuid primary key, payload json, created_at timestamptz, ip_address varchar(64) not null default ''
);
create function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
create function auth.role() returns text language sql stable as $$ select null::text $$;
create function auth.email() returns text language sql stable as $$ select null::text $$;
create function auth.jwt() returns jsonb language sql stable as $$ select null::jsonb $$;

create type storage.buckettype as enum ('STANDARD', 'ANALYTICS', 'VECTOR');
create table storage.buckets (
  id text primary key, name text not null unique, owner uuid, created_at timestamptz default now(),
  updated_at timestamptz default now(), public boolean default false, avif_autodetection boolean default false,
  file_size_limit bigint, allowed_mime_types text[], owner_id text,
  type storage.buckettype not null default 'STANDARD', versioning_status text not null default 'DISABLED',
  lifecycle_configuration jsonb, lifecycle_configuration_generation uuid
);
create table storage.objects (
  id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets, name text, owner uuid,
  created_at timestamptz default now(), updated_at timestamptz default now(), last_accessed_at timestamptz default now(),
  metadata jsonb, path_tokens text[] generated always as (string_to_array(name, '/')) stored, version text,
  owner_id text, user_metadata jsonb, archived_at timestamptz, is_delete_marker boolean not null default false,
  is_versioned boolean not null default false
);
alter table storage.buckets enable row level security;
alter table storage.objects enable row level security;
create function storage.foldername(name text) returns text[] language sql immutable as $$ select null::text[] $$;
create function storage.filename(name text) returns text language sql immutable as $$ select null::text $$;
create function storage.extension(name text) returns text language sql immutable as $$ select null::text $$;
create function storage.operation() returns text language sql stable as $$ select null::text $$;
create function storage.allow_only_operation(expected_operation text) returns boolean language sql stable as $$ select false $$;
create function storage.allow_any_operation(expected_operations text[]) returns boolean language sql stable as $$ select false $$;

create table realtime.messages (
  topic text not null, extension text not null, payload jsonb, event text, private boolean default false,
  updated_at timestamp not null default now(), inserted_at timestamp not null default now(),
  id uuid not null default gen_random_uuid(), binary_payload bytea, skip_broadcast boolean not null default false,
  primary key (id, inserted_at)
) partition by range (inserted_at);
alter table realtime.messages enable row level security;
create function realtime.topic() returns text language sql stable as $$ select null::text $$;
create function realtime.send(payload jsonb, event text, topic text, private boolean default true) returns void language sql as $$ select $$;
create function realtime.send_binary(payload bytea, event text, topic text, private boolean default true) returns void language sql as $$ select $$;
create function realtime.broadcast_changes(topic_name text, event_name text, operation text, table_name text, table_schema text, new record, old record, level text default 'ROW') returns void language plpgsql as $$ begin end $$;
create function supabase_functions.http_request() returns trigger language plpgsql as $$ begin return new; end $$;

create publication supabase_realtime;

create extension supabase_vault;
create extension pg_stat_statements with schema extensions;

-- What a project's postgres role has. The catalog prints an expression with or
-- without a schema by this path, so a replay prints what the database would.
alter role postgres set search_path to "$user", public, extensions;
set search_path to "$user", public, extensions;
-- An extension stand-in may lack a function that a body calls.
set check_function_bodies = off;
`;

/** An extension PGlite cannot load, as SQL that declares what apps call. */
export interface ExtensionStub {
  /** The schema `create extension` uses when the statement names none. */
  readonly schema?: string;
  readonly sql: string;
}

const PGMQ_SEND = ["send", "send_batch"].flatMap((name) => {
  const message = name === "send" ? "msg jsonb" : "msgs jsonb[]";
  const headers = name === "send" ? "headers jsonb" : "headers jsonb[]";

  return [
    message,
    `${message}, delay integer`,
    `${message}, delay timestamptz`,
    `${message}, ${headers}`,
    `${message}, ${headers}, delay integer`,
    `${message}, ${headers}, delay timestamptz`,
  ].map(
    (args) =>
      `create function pgmq.${name}(queue_name text, ${args}) returns setof bigint language sql as $$ select 1::bigint $$;`,
  );
});

const GEO_TYPES = ["geometry", "geography"].map(
  (name) => `
create type ${name};
create function ${name}_in(cstring) returns ${name} language internal immutable strict as 'textin';
create function ${name}_out(${name}) returns cstring language internal immutable strict as 'textout';
create type ${name} (input = ${name}_in, output = ${name}_out, like = text);`,
);

/** `st_*` signatures that differ per argument type, written for both. */
const forGeo = (sql: string): string =>
  ["geometry", "geography"]
    .map((type) => sql.replaceAll("$geo", type))
    .join("\n");

/**
 * Extensions a hosted project has and PGlite doesn't. `create extension` in an
 * app's SQL installs the stand-in, so the file replays unchanged.
 */
export const EXTENSION_STUBS: Readonly<Record<string, ExtensionStub>> = {
  pg_stat_statements: {
    sql: "create view pg_stat_statements as select null::text as query, null::bigint as calls where false;",
  },
  supabase_vault: {
    schema: "vault",
    sql: `
create table vault.secrets (
  id uuid primary key default gen_random_uuid(), name text, description text not null default '', secret text not null,
  key_id uuid, nonce bytea, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create view vault.decrypted_secrets as
  select id, name, description, secret, secret as decrypted_secret, key_id, nonce, created_at, updated_at from vault.secrets;
create function vault.create_secret(new_secret text, new_name text default null, new_description text default '', new_key_id uuid default null) returns uuid language sql as $$ select null::uuid $$;
create function vault.update_secret(secret_id uuid, new_secret text default null, new_name text default null, new_description text default null, new_key_id uuid default null) returns void language sql as $$ select $$;`,
  },
  pg_jsonschema: {
    sql: `
create function json_matches_schema(schema json, instance json) returns boolean language sql immutable strict as $$ select true $$;
create function jsonb_matches_schema(schema json, instance jsonb) returns boolean language sql immutable strict as $$ select true $$;
create function jsonschema_is_valid(schema json) returns boolean language sql immutable strict as $$ select true $$;
create function jsonschema_validation_errors(schema json, instance json) returns text[] language sql immutable strict as $$ select '{}'::text[] $$;`,
  },
  pg_net: {
    schema: "net",
    sql: `
create table net.http_request_queue (id bigserial primary key, method text, url text, headers jsonb, body bytea, timeout_milliseconds integer);
create table net._http_response (id bigint, status_code integer, content_type text, headers jsonb, content text, timed_out boolean, error_msg text, created timestamptz default now());
create function net.http_get(url text, params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds integer default 5000) returns bigint language sql as $$ select 1::bigint $$;
create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds integer default 5000) returns bigint language sql as $$ select 1::bigint $$;
create function net.http_delete(url text, params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds integer default 5000, body jsonb default null) returns bigint language sql as $$ select 1::bigint $$;`,
  },
  pg_cron: {
    schema: "cron",
    sql: `
create table cron.job (
  jobid bigserial primary key, schedule text not null, command text not null, nodename text not null default 'localhost',
  nodeport integer not null default 5432, database text not null default 'postgres', username text not null default current_user,
  active boolean not null default true, jobname text
);
create table cron.job_run_details (
  jobid bigint, runid bigserial primary key, job_pid integer, database text, username text, command text, status text,
  return_message text, start_time timestamptz, end_time timestamptz
);
create function cron.schedule(schedule text, command text) returns bigint language sql as $$ select 1::bigint $$;
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as $$ select 1::bigint $$;
create function cron.schedule_in_database(job_name text, schedule text, command text, database text, username text default null, active boolean default true) returns bigint language sql as $$ select 1::bigint $$;
create function cron.alter_job(job_id bigint, schedule text default null, command text default null, database text default null, username text default null, active boolean default null) returns void language sql as $$ select $$;
create function cron.unschedule(job_id bigint) returns boolean language sql as $$ select true $$;
create function cron.unschedule(job_name text) returns boolean language sql as $$ select true $$;`,
  },
  pgmq: {
    schema: "pgmq",
    sql: `
create table pgmq.meta (queue_name varchar not null unique, is_partitioned boolean not null, is_unlogged boolean not null, created_at timestamptz not null default now());
create type pgmq.message_record as (msg_id bigint, read_ct integer, enqueued_at timestamptz, vt timestamptz, message jsonb, headers jsonb);
create type pgmq.queue_record as (queue_name varchar, is_partitioned boolean, is_unlogged boolean, created_at timestamptz);
create type pgmq.metrics_result as (queue_name text, queue_length bigint, newest_msg_age_sec integer, oldest_msg_age_sec integer, total_messages bigint, scrape_time timestamptz, queue_visible_length bigint);
create function pgmq.create(queue_name text) returns void language plpgsql as $$
begin
  if exists (select from pgmq.meta m where m.queue_name = $1) then return; end if;
  execute format('create table pgmq.%I (msg_id bigint primary key generated always as identity, read_ct integer not null default 0, enqueued_at timestamptz not null default now(), vt timestamptz not null, message jsonb, headers jsonb)', 'q_' || lower($1));
  execute format('create table pgmq.%I (msg_id bigint primary key, read_ct integer not null default 0, enqueued_at timestamptz not null default now(), archived_at timestamptz not null default now(), vt timestamptz not null, message jsonb, headers jsonb)', 'a_' || lower($1));
  insert into pgmq.meta values ($1, false, false);
end $$;
create function pgmq.create_non_partitioned(queue_name text) returns void language sql as $$ select pgmq.create($1) $$;
create function pgmq.create_unlogged(queue_name text) returns void language sql as $$ select pgmq.create($1) $$;
create function pgmq.create_partitioned(queue_name text, partition_interval text default '10000', retention_interval text default '100000') returns void language sql as $$ select pgmq.create($1) $$;
create function pgmq.drop_queue(queue_name text) returns boolean language plpgsql as $$
begin
  execute format('drop table if exists pgmq.%I, pgmq.%I', 'q_' || lower($1), 'a_' || lower($1));
  delete from pgmq.meta m where m.queue_name = $1;
  return true;
end $$;
${PGMQ_SEND.join("\n")}
create function pgmq.read(queue_name text, vt integer, qty integer, conditional jsonb default '{}') returns setof pgmq.message_record language sql as $$ select null::pgmq.message_record where false $$;
create function pgmq.read_with_poll(queue_name text, vt integer, qty integer, max_poll_seconds integer default 5, poll_interval_ms integer default 100, conditional jsonb default '{}') returns setof pgmq.message_record language sql as $$ select null::pgmq.message_record where false $$;
create function pgmq.pop(queue_name text) returns setof pgmq.message_record language sql as $$ select null::pgmq.message_record where false $$;
create function pgmq.set_vt(queue_name text, msg_id bigint, vt integer) returns setof pgmq.message_record language sql as $$ select null::pgmq.message_record where false $$;
create function pgmq.archive(queue_name text, msg_id bigint) returns boolean language sql as $$ select true $$;
create function pgmq.archive(queue_name text, msg_ids bigint[]) returns setof bigint language sql as $$ select 1::bigint $$;
create function pgmq.delete(queue_name text, msg_id bigint) returns boolean language sql as $$ select true $$;
create function pgmq.delete(queue_name text, msg_ids bigint[]) returns setof bigint language sql as $$ select 1::bigint $$;
create function pgmq.purge_queue(queue_name text) returns bigint language sql as $$ select 0::bigint $$;
create function pgmq.list_queues() returns setof pgmq.queue_record language sql as $$ select null::pgmq.queue_record where false $$;
create function pgmq.metrics(queue_name text) returns pgmq.metrics_result language sql as $$ select null::pgmq.metrics_result $$;
create function pgmq.metrics_all() returns setof pgmq.metrics_result language sql as $$ select null::pgmq.metrics_result where false $$;`,
  },
  postgis: {
    sql: [
      ...GEO_TYPES,
      "create cast (geometry as geography) without function as implicit;",
      "create cast (geography as geometry) without function;",
      "create function st_setsrid(geom geometry, srid integer) returns geometry language sql immutable as $$ select $1 $$;",
      "create function st_makepoint(double precision, double precision) returns geometry language sql immutable as $$ select null::geometry $$;",
      "create function st_geomfromgeojson(text) returns geometry language sql immutable as $$ select null::geometry $$;",
      "create function st_geomfromgeojson(jsonb) returns geometry language sql immutable as $$ select null::geometry $$;",
      "create function st_geomfromtext(text) returns geometry language sql immutable as $$ select null::geometry $$;",
      "create function st_multi(geometry) returns geometry language sql immutable as $$ select $1 $$;",
      "create function st_forcepolygonccw(geometry) returns geometry language sql immutable as $$ select $1 $$;",
      "create function st_isvalid(geometry) returns boolean language sql immutable as $$ select true $$;",
      "create function st_x(geometry) returns double precision language sql immutable as $$ select 0::double precision $$;",
      "create function st_y(geometry) returns double precision language sql immutable as $$ select 0::double precision $$;",
      "create function st_area(geometry) returns double precision language sql immutable as $$ select 0::double precision $$;",
      "create function st_area(geog geography, use_spheroid boolean default true) returns double precision language sql immutable as $$ select 0::double precision $$;",
      "create function st_distance(geom1 geometry, geom2 geometry) returns double precision language sql immutable as $$ select 0::double precision $$;",
      "create function st_distance(geog1 geography, geog2 geography, use_spheroid boolean default true) returns double precision language sql immutable as $$ select 0::double precision $$;",
      "create function st_dwithin(geom1 geometry, geom2 geometry, double precision) returns boolean language sql immutable as $$ select false $$;",
      "create function st_dwithin(geog1 geography, geog2 geography, tolerance double precision, use_spheroid boolean default true) returns boolean language sql immutable as $$ select false $$;",
      forGeo(
        "create function st_asgeojson(geom $geo, maxdecimaldigits integer default 9, options integer default 8) returns text language sql immutable as $$ select null::text $$;",
      ),
      forGeo(
        "create function st_covers($geo, $geo) returns boolean language sql immutable as $$ select false $$;",
      ),
      forGeo(
        "create function st_intersects($geo, $geo) returns boolean language sql immutable as $$ select false $$;",
      ),
      // An index is only ever built here on an empty table, so the box support
      // functions are never called with a geometry.
      forGeo(`
create function gist_$geo_consistent(internal, $geo, smallint, oid, internal) returns boolean language internal as 'gist_box_consistent';
create function gist_$geo_union(internal, internal) returns box language internal as 'gist_box_union';
create function gist_$geo_penalty(internal, internal, internal) returns internal language internal as 'gist_box_penalty';
create function gist_$geo_picksplit(internal, internal) returns internal language internal as 'gist_box_picksplit';
create function gist_$geo_same(box, box, internal) returns internal language internal as 'gist_box_same';
create operator class gist_$geo_ops default for type $geo using gist as
  function 1 gist_$geo_consistent(internal, $geo, smallint, oid, internal), function 2 gist_$geo_union(internal, internal),
  function 5 gist_$geo_penalty(internal, internal, internal), function 6 gist_$geo_picksplit(internal, internal),
  function 7 gist_$geo_same(box, box, internal), storage box;`),
    ].join("\n"),
  },
};

/** Extensions PGlite ships as real modules, by their import path. */
export const PGLITE_EXTENSIONS: Readonly<Record<string, string>> = {
  "uuid-ossp": "contrib/uuid_ossp#uuid_ossp",
  btree_gin: "contrib/btree_gin#btree_gin",
  btree_gist: "contrib/btree_gist#btree_gist",
  citext: "contrib/citext#citext",
  cube: "contrib/cube#cube",
  fuzzystrmatch: "contrib/fuzzystrmatch#fuzzystrmatch",
  hstore: "contrib/hstore#hstore",
  intarray: "contrib/intarray#intarray",
  pg_trgm: "contrib/pg_trgm#pg_trgm",
  pgtap: "pgtap#pgtap",
  tablefunc: "contrib/tablefunc#tablefunc",
  unaccent: "contrib/unaccent#unaccent",
  vector: "vector#vector",
};
