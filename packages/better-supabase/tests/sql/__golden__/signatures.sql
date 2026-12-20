-- ==== alone: schema supabase/schemas/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block signatures@2 managed
-- @bsb-hash sha256:78295d2869ef60d662a6e3105d4b0a62a51d37811df384e1c06a90551f01a20c
-- Simple electronic signatures on a frozen version of a record: drawn, typed or click signatures in parallel or in order, a hash that detects edits after signing, and an approval step a signer can decide.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."signature_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "version_id" uuid not null references "better_supabase"."versions" ("id") on delete restrict,
  "content_hash" text not null,
  "signers" uuid[] not null constraint bsb_signature_requests_signers_check check (cardinality("signers") >= 1 and cardinality("signers") <= 20 and array_position("signers", null) is null),
  "sign_order" text not null default 'parallel' constraint bsb_signature_requests_sign_order_check check ("sign_order" in ('parallel', 'sequential')),
  "status" text not null default 'pending',
  "approval_request_id" uuid,
  "message" text constraint bsb_signature_requests_message_check check ("message" is null or length("message") <= 2000),
  "meaning" text,
  "requested_by" uuid,
  "created_at" timestamptz not null default now(),
  "completed_at" timestamptz
);
-- What signing means (blocks.signatures.options.meanings), such as approved.

-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table "better_supabase"."signature_requests" add column "verification" text[];
alter table "better_supabase"."signature_requests" add column "verification_ttl" integer;
alter table "better_supabase"."signature_requests" add column "verify_until" timestamptz;
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_status"
  check ("status" in ('pending', 'awaiting_verification', 'completed', 'declined', 'cancelled', 'expired'));
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_verification"
  check ("verification" is null or "verification" <@ array['code', 'idin', 'voicelog']::text[]);
create index "signature_requests_subject_idx" on "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id");
create index "signature_requests_version_idx" on "better_supabase"."signature_requests" ("version_id");
create index "signature_requests_created_idx" on "better_supabase"."signature_requests" ("tenant_id", "created_at" desc, "id" desc);
create index "signature_requests_signers_idx" on "better_supabase"."signature_requests" using gin ("signers");
alter table "better_supabase"."signature_requests" enable row level security;
revoke all on "better_supabase"."signature_requests" from public, anon, authenticated;
grant select on "better_supabase"."signature_requests" to authenticated;
grant all on "better_supabase"."signature_requests" to service_role;
create policy bsb_signature_requests_read on "better_supabase"."signature_requests"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"));

create table "better_supabase"."signatures" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "method" text not null constraint bsb_signatures_method_check check ("method" in ('drawn', 'typed', 'click')),
  "typed_name" text constraint bsb_signatures_typed_name_check check ("typed_name" is null or length("typed_name") >= 1 and length("typed_name") <= 200),
  "image_attachment_id" uuid,
  "signed_hash" text not null,
  "ip" text constraint bsb_signatures_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signatures_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "signed_at" timestamptz not null,
  constraint bsb_signatures_check check ("method" <> 'typed' or "typed_name" is not null),
  constraint bsb_signatures_check1 check ("method" <> 'drawn' or "image_attachment_id" is not null),
  unique ("request_id", "signer")
);
-- How signed_hash was computed (sha-256-jcs: over the RFC 8785 evidence),
-- the session's assurance level and methods when the signer signed, and the
-- seal and RFC 3161 timestamp token an app's SignatureSealer adds.
alter table "better_supabase"."signatures" add column "hash_alg" text;
alter table "better_supabase"."signatures" alter column "hash_alg" set not null;
alter table "better_supabase"."signatures" add constraint "bsb_signatures_hash_alg"
  check ("hash_alg" in ('sha-256-jcs', 'sha-256-concat'));
alter table "better_supabase"."signatures" add column "aal" text constraint bsb_signatures_aal_check check ("aal" in ('aal1', 'aal2', 'aal3'));
alter table "better_supabase"."signatures" add column "amr" text[];
alter table "better_supabase"."signatures" add column "seal" text constraint bsb_signatures_seal_check check (length("seal") <= 65536);
alter table "better_supabase"."signatures" add column "timestamp_token" text constraint bsb_signatures_timestamp_token_check check (length("timestamp_token") <= 65536);
alter table "better_supabase"."signatures" add column "sealed_at" timestamptz;
alter table "better_supabase"."signatures" enable row level security;
revoke all on "better_supabase"."signatures" from public, anon, authenticated;
grant select on "better_supabase"."signatures" to authenticated;
grant all on "better_supabase"."signatures" to service_role;
create policy bsb_signatures_read on "better_supabase"."signatures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));
-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
create table "better_supabase"."signature_proofs" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "kind" text not null constraint bsb_signature_proofs_kind_check check ("kind" in ('code', 'idin', 'voicelog')),
  "status" text not null default 'pending' constraint bsb_signature_proofs_status_check check ("status" in ('pending', 'verified', 'failed', 'expired', 'superseded')),
  "channel" text constraint bsb_signature_proofs_channel_check check ("channel" in ('email', 'sms')),
  "destination_hash" text,
  "code_hash" text,
  "expires_at" timestamptz,
  "attempts" integer not null default 0 constraint bsb_signature_proofs_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 5 constraint bsb_signature_proofs_max_attempts_check check ("max_attempts" >= 1 and "max_attempts" <= 20),
  "result" jsonb,
  "path" text constraint bsb_signature_proofs_path_check check ("path" is null or (length("path") <= 1024 and "path" !~ '^[a-z][a-z0-9+.-]*:')),
  "ip" text constraint bsb_signature_proofs_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signature_proofs_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "verified_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_signature_proofs_check check ("kind" <> 'code' or ("channel" is not null and "code_hash" is not null and "expires_at" is not null)),
  constraint bsb_signature_proofs_check1 check ("kind" <> 'voicelog' or "path" is not null)
);
create index "signature_proofs_request_idx" on "better_supabase"."signature_proofs" ("request_id", "kind", "created_at" desc);
create index "signature_proofs_tenant_idx" on "better_supabase"."signature_proofs" ("tenant_id", "created_at" desc);
alter table "better_supabase"."signature_proofs" enable row level security;
revoke all on "better_supabase"."signature_proofs" from public, anon, authenticated;
grant select on "better_supabase"."signature_proofs" to authenticated;
grant all on "better_supabase"."signature_proofs" to service_role;
create policy bsb_signature_proofs_read on "better_supabase"."signature_proofs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));


-- Asks members to sign one version of a record. The version is frozen, so
-- retention and delete_version keep it; without one, the record's columns
-- are snapshotted first. meaning says what signing means, one of
-- blocks.signatures.options.meanings. fields: the extra columns
-- (columns your schema files add) to set.

create or replace function "better_supabase"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_version uuid := create_signature_request.version_id;
  v_hash text;
  v_row "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', create_signature_request.tenant, 'signatures.request'), false) and true)) then
    raise exception 'not allowed to request signatures on this record' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if create_signature_request.meaning is not null and create_signature_request.meaning not in ('authored', 'reviewed', 'approved', 'released', 'acknowledged', 'agreed') then
    raise exception 'meaning must be one of authored, reviewed, approved, released, acknowledged, agreed' using errcode = '22023', hint = 'SIGNATURE_REQUEST_MEANING_UNKNOWN';
  end if;
  if create_signature_request.sign_order not in ('parallel', 'sequential') then
    raise exception 'sign_order must be parallel or sequential' using errcode = '22023', hint = 'SIGNATURE_ORDER_INVALID';
  end if;
  if coalesce(cardinality(create_signature_request.signers), 0) not between 1 and 20
    or array_position(create_signature_request.signers, null) is not null
    or (select count(distinct x) from unnest(create_signature_request.signers) x) <> cardinality(create_signature_request.signers) then
    raise exception 'name between 1 and 20 different signers' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if exists (
    select 1 from unnest(create_signature_request.signers) x
    where not exists (
      select 1 from "better_supabase"."memberships" m
      where m."organization_id" = create_signature_request.tenant and m."user_id" = x
    )
  ) then
    raise exception 'every signer must be a member of the organization' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if create_signature_request.approval_request_id is not null then
    raise exception 'linking an approval request needs the approvals module' using errcode = '22023', hint = 'SIGNATURE_APPROVAL_UNSUPPORTED';
  end if;
  if v_version is null then
    v_version := ("better_supabase"."snapshot_version"(create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id) ->> 'id')::uuid;
  end if;
  select x."content_hash" into v_hash
    from "better_supabase"."versions" x
    where x."id" = v_version
      and x."tenant_id" = create_signature_request.tenant
      and x."subject_type" = create_signature_request.subject_type
      and x."subject_id" = create_signature_request.subject_id;
  if v_hash is null then
    raise exception 'the version isn''t a version of this record' using errcode = '22023', hint = 'SIGNATURE_VERSION_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_request"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version;
    end if;
  end;
  update "better_supabase"."versions" x set "frozen" = true where x."id" = v_version and not x."frozen";
  insert into "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id", "version_id", "content_hash", "signers", "sign_order", "approval_request_id", "message", "meaning", "requested_by")
  values (create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version, v_hash, create_signature_request.signers, create_signature_request.sign_order, create_signature_request.approval_request_id, nullif(trim(create_signature_request.message), ''), create_signature_request.meaning, auth.uid())
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_request"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'versionId', v_row."version_id", 'contentHash', v_row."content_hash", 'signers', to_jsonb(v_row."signers"), 'order', v_row."sign_order", 'status', v_row."status", 'approvalRequestId', v_row."approval_request_id", 'message', v_row."message", 'meaning', v_row."meaning", 'requiredProofs', to_jsonb(v_row."verification"), 'verifyBy', v_row."verify_until", 'requestedBy', v_row."requested_by", 'createdAt', v_row."created_at", 'completedAt', v_row."completed_at");
end;
$$;
revoke execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

-- Recomputes the signed version's hash from its content and each signature's
-- hash, and reports whether the record has a newer version since.
create or replace function "better_supabase"."signature_verification"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_req_hash text;
  v_current text;
  v_latest uuid;
  v_latest_hash text;
  v_items jsonb;
  v_signed boolean;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = signature_verification.request_id;
  if not found then
    return null;
  end if;
  v_req_hash := v_req."content_hash";
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  select x."id", x."content_hash" into v_latest, v_latest_hash
    from "better_supabase"."versions" x
    where x."subject_type" = v_req."subject_type" and x."subject_id" = v_req."subject_id"
    order by x."number" desc
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'signer', g."signer", 'valid', g."signed_hash" = case when g."hash_alg" = 'sha-256-jcs' then encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((g."aal")::text)::text, 'null') || ',' || '"amr":' || case when g."amr" is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(g."amr") with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req_hash)::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((g."image_attachment_id")::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((g."method")::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((g."request_id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((g."signer")::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((g."typed_name")::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex') else encode(extensions.digest(g."request_id"::text || ':' || v_req_hash || ':' || g."signer"::text || ':' || g."method" || ':' || coalesce(g."typed_name", '') || ':' || coalesce(g."image_attachment_id"::text, '') || ':' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'sha256'), 'hex') end) order by g."signed_at"), '[]'::jsonb)
    into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  select coalesce(bool_and((i ->> 'valid')::boolean), true) into v_signed from jsonb_array_elements(v_items) i;
  return jsonb_build_object(
    'valid', v_current is not distinct from v_req_hash and v_signed,
    'contentMatches', v_current is not distinct from v_req_hash,
    'changedSince', v_latest_hash is distinct from v_req_hash,
    'latestVersionId', v_latest,
    'signatures', v_items
  );
end;
$$;
revoke execute on function "better_supabase"."signature_verification"(uuid) from public, anon, authenticated;

-- @bsb-human-only
create or replace function "better_supabase"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_at timestamptz := clock_timestamp();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signatures"%rowtype;
  v_typed text := nullif(trim(sign_signature.typed_name), '');
  v_current text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_count integer;
  v_aal text := nullif(auth.jwt() ->> 'aal', '');
  v_amr text[] := case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then array(
    select coalesce(m.value ->> 'method', m.value #>> '{}') from jsonb_array_elements(auth.jwt() -> 'amr') as m (value)
  ) end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to sign' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if sign_signature.method not in ('drawn', 'typed', 'click') then
    raise exception 'method must be drawn, typed or click' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'typed' and v_typed is null then
    raise exception 'a typed signature needs the typed name' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'drawn' and sign_signature.image_attachment_id is null then
    raise exception 'a drawn signature needs its image attachment' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = sign_signature.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id" and g."signer" = v_me) then
    raise exception 'you already signed this request' using errcode = '23505', hint = 'SIGNATURE_ALREADY_SIGNED';
  end if;
  select count(*) into v_count from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  if v_req."sign_order" = 'sequential' and array_position(v_req."signers", v_me) <> v_count + 1 then
    raise exception 'an earlier signer hasn''t signed yet' using errcode = '55000', hint = 'SIGNATURE_OUT_OF_ORDER';
  end if;
  if sign_signature.method = 'drawn' then
    raise exception 'a drawn signature needs the attachments module for its image' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  if v_current is distinct from v_req."content_hash" then
    raise exception 'the version to sign changed after the request was made' using errcode = '55000', hint = 'SIGNATURE_CONTENT_CHANGED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_sign"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using v_req."id", v_me, sign_signature.method;
    end if;
  end;
  insert into "better_supabase"."signatures" ("request_id", "tenant_id", "signer", "method", "typed_name", "image_attachment_id", "signed_hash", "hash_alg", "aal", "amr", "ip", "user_agent", "signed_at")
  values (v_req."id", v_req."tenant_id", v_me, sign_signature.method, v_typed, sign_signature.image_attachment_id,
    encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((v_aal)::text)::text, 'null') || ',' || '"amr":' || case when v_amr is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(v_amr) with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req."content_hash")::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((sign_signature.image_attachment_id)::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((sign_signature.method)::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((v_req."id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(v_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((v_me)::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((v_typed)::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex'),
    'sha-256-jcs', v_aal, v_amr,
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512),
    v_at)
  returning * into v_row;
  null;
  if v_count + 1 >= cardinality(v_req."signers") then
    if coalesce(cardinality(v_req."verification"), 0) > 0 then
      update "better_supabase"."signature_requests" x set "status" = 'awaiting_verification',
        "verify_until" = v_at + make_interval(secs => coalesce(v_req."verification_ttl", 86400))
        where x."id" = v_req."id"
        returning * into v_req;
      null;
      perform "better_supabase"."complete_signature_request"(v_req."id");
      select * into v_req from "better_supabase"."signature_requests" x where x."id" = v_req."id";
    else
      update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = v_at
      where x."id" = v_req."id"
      returning * into v_req;
    null;
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_sign"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_row."id", v_req."status";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at") || jsonb_build_object('requestStatus', v_req."status");
end;
$$;
revoke execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

-- Stores the seal and RFC 3161 timestamp token an app's SignatureSealer made
-- over the signature's hash, once: the signer or the service role, and only
-- while the signature has none.
-- @bsb-human-only
create or replace function "better_supabase"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."signatures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if seal_signature.seal is null and seal_signature.timestamp_token is null then
    raise exception 'pass a seal, a timestamp token or both' using errcode = '22023', hint = 'SIGNATURE_SEAL_EMPTY';
  end if;
  update "better_supabase"."signatures" g set
    "seal" = seal_signature.seal,
    "timestamp_token" = seal_signature.timestamp_token,
    "sealed_at" = clock_timestamp()
  where g."id" = seal_signature.signature_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or g."signer" = auth.uid())
    and g."seal" is null and g."timestamp_token" is null
  returning * into v_row;
  if not found then
    raise exception 'no unsealed signature of yours has this id' using errcode = 'P0002', hint = 'SIGNATURE_SEAL_REFUSED';
  end if;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at");
end;
$$;
revoke execute on function "better_supabase"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seal_signature"(uuid, text, text) to authenticated, service_role;

-- A signer refuses; the request closes for everyone.
-- @bsb-human-only
create or replace function "better_supabase"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = decline_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'declined', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "better_supabase"."decline_signature_request"(uuid, text) to authenticated, service_role;

-- The requester, or a holder of the manage permission, withdraws a request that
-- waits for a signature or for a proof of consent.
create or replace function "better_supabase"."cancel_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = cancel_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to cancel this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'cancelled', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_signature_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_items jsonb;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = get_signature_request.request_id;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'requestId', g."request_id", 'signer', g."signer", 'method', g."method", 'typedName', g."typed_name", 'imageAttachmentId', g."image_attachment_id", 'signedHash', g."signed_hash", 'hashAlg', g."hash_alg", 'aal', g."aal", 'amr', to_jsonb(g."amr"), 'seal', g."seal", 'timestampToken', g."timestamp_token", 'sealedAt', g."sealed_at", 'ip', g."ip", 'userAgent', g."user_agent", 'signedAt', g."signed_at") order by g."signed_at"), '[]'::jsonb) into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at") || jsonb_build_object('signatures', v_items, 'verification', "better_supabase"."signature_verification"(v_req."id"));
end;
$$;
revoke execute on function "better_supabase"."get_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_signature_request"(uuid) to authenticated, service_role;

-- A record's requests, or with mine the requests the caller is asked to sign,
-- newest first. before and before_id (the last request's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_signature_requests.mine or coalesce(better_supabase.can('tenant', list_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'versionId', q."version_id", 'contentHash', q."content_hash", 'signers', to_jsonb(q."signers"), 'order', q."sign_order", 'status', q."status", 'approvalRequestId', q."approval_request_id", 'message', q."message", 'meaning', q."meaning", 'requiredProofs', to_jsonb(q."verification"), 'verifyBy', q."verify_until", 'requestedBy', q."requested_by", 'createdAt', q."created_at", 'completedAt', q."completed_at") order by q."created_at" desc, q."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."signature_requests" x
    where x."tenant_id" = list_signature_requests.tenant
      and (list_signature_requests.subject_type is null or x."subject_type" = list_signature_requests.subject_type)
      and (list_signature_requests.subject_id is null or x."subject_id" = list_signature_requests.subject_id)
      and (list_signature_requests.status is null or x."status" = list_signature_requests.status)
      and (list_signature_requests.before is null or (x."created_at", x."id") < (list_signature_requests.before, coalesce(list_signature_requests.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (not list_signature_requests.mine or auth.uid() = any (x."signers"))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_signature_requests.page_size, 50), 1), 200)
  ) q;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

-- A keyset page of signature requests, newest first (ADR 1077). filters is
-- { status, subjectType, subjectId (each a value or a list), mine, search,
-- sort (createdAt, completedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. A caller sees the requests they are asked to sign
-- and the ones they can read.
create or replace function "better_supabase"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_signature_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or coalesce(better_supabase.can('tenant', page_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'SIGNATURE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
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
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'completedAt') then
    raise exception 'sort is one of createdAt, completedAt' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (coalesce(x."completed_at", timestamptz '-infinity'), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."completed_at", timestamptz '-infinity') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          coalesce(x."completed_at", timestamptz '-infinity') <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."completed_at", timestamptz '-infinity') < (v_after ->> 0)::timestamptz)
            or (coalesce(x."completed_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."completed_at", timestamptz '-infinity') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function "better_supabase"."signature_proofs_met"(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from "better_supabase"."signature_requests" x
    cross join unnest(x."signers") as s (signer)
    cross join unnest(coalesce(x."verification", array[]::text[])) as k (kind)
    where x."id" = signature_proofs_met.request_id
      and not exists (
        select 1 from "better_supabase"."signature_proofs" q
        where q."request_id" = x."id" and q."signer" = s.signer
          and q."kind" = k.kind and q."status" = 'verified'
      )
  );
$$;
revoke execute on function "better_supabase"."signature_proofs_met"(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function "better_supabase"."complete_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;

begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = complete_signature_request.request_id for update;
  if not found or v_req."status" <> 'awaiting_verification' then
    return null;
  end if;
  if v_req."verify_until" is not null and v_req."verify_until" < clock_timestamp() then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  if not "better_supabase"."signature_proofs_met"(v_req."id") then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = clock_timestamp()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."complete_signature_request"(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function "better_supabase"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = require_signature_verification.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to ask for proofs on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' or exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id") then
    raise exception 'proofs can be asked only of a pending request nobody signed yet' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array['code', 'idin', 'voicelog']::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    raise exception 'kinds is a list of different values from code, idin, voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    raise exception 'ttl_seconds is between 60 and 2592000' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_requests" x set "verification" = require_signature_verification.kinds, "verification_ttl" = require_signature_verification.ttl_seconds
    where x."id" = v_req."id"
    returning * into v_req;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function "better_supabase"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role issues codes' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = issue_signature_code.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('code' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no one-time code' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (issue_signature_code.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    raise exception 'channel is email or sms' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    raise exception 'pass the SHA-256 hex hash of the code and the address it went to' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    raise exception 'ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'superseded'
    where q."request_id" = v_req."id" and q."signer" = issue_signature_code.signer
      and q."kind" = 'code' and q."status" = 'pending';
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "channel", "destination_hash", "code_hash", "expires_at", "max_attempts")
  values (v_req."id", v_req."tenant_id", issue_signature_code.signer, 'code', issue_signature_code.channel,
    encode(extensions.digest(convert_to(lower(trim(issue_signature_code.destination)), 'UTF8'), 'sha256'), 'hex'),
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function "better_supabase"."signature_code_hash"(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(signature_code_hash.request_id::text || ':' || signature_code_hash.code, 'UTF8')), 'hex') $$;
revoke execute on function "better_supabase"."signature_code_hash"(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function "better_supabase"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to verify a code' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = verify_signature_code.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer open' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  select * into v_row from "better_supabase"."signature_proofs" q
    where q."request_id" = v_req."id" and q."signer" = v_me and q."kind" = 'code' and q."status" = 'pending'
    order by q."created_at" desc limit 1
    for update;
  if not found then
    return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."expires_at" < clock_timestamp() then
    update "better_supabase"."signature_proofs" q set "status" = 'expired' where q."id" = v_row."id";
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."code_hash" is distinct from encode(sha256(convert_to(v_req."id"::text || ':' || verify_signature_code.code, 'UTF8')), 'hex') then
    update "better_supabase"."signature_proofs" q set "attempts" = q."attempts" + 1,
      "status" = case when q."attempts" + 1 >= q."max_attempts" then 'failed' else q."status" end
      where q."id" = v_row."id"
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row."status" = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row."max_attempts" - v_row."attempts", 0), 'requestStatus', v_req."status");
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'verified', "verified_at" = clock_timestamp(), "attempts" = q."attempts" + 1,
    "ip" = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    "user_agent" = left(v_headers ->> 'user-agent', 512)
    where q."id" = v_row."id";
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "better_supabase"."verify_signature_code"(uuid, text) to authenticated, service_role;

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function "better_supabase"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records an iDIN result' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    raise exception 'result is an object with status success or failed' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = record_signature_idin.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('idin' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no iDIN result' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (record_signature_idin.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "result", "verified_at")
  values (v_req."id", v_req."tenant_id", record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function "better_supabase"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = attach_signature_voicelog.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if attach_signature_voicelog.signer is not null and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role attaches a voicelog for another signer' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('voicelog' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    raise exception 'path is the storage path of the recording, not a URL' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "path", "ip", "user_agent", "verified_at")
  values (v_req."id", v_req."tenant_id", v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function "better_supabase"."expire_signature_requests"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_count integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role expires requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  for v_req in
    select * from "better_supabase"."signature_requests" x
    where x."status" = 'awaiting_verification' and x."verify_until" < clock_timestamp()
    order by x."verify_until"
    for update skip locked
  loop
    update "better_supabase"."signature_requests" x set "status" = 'expired', "completed_at" = clock_timestamp()
      where x."id" = v_req."id"
      returning * into v_req;
    update "better_supabase"."signature_proofs" q set "status" = 'expired'
      where q."request_id" = v_req."id" and q."status" = 'pending';
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_signature_requests"() to service_role;

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function "better_supabase"."list_signature_proofs"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = list_signature_proofs.request_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q."id", 'requestId', q."request_id", 'signer', q."signer", 'kind', q."kind", 'status', q."status", 'channel', q."channel", 'expiresAt', q."expires_at", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'result', q."result", 'path', q."path", 'ip', q."ip", 'verifiedAt', q."verified_at", 'createdAt', q."created_at") order by q."created_at") from "better_supabase"."signature_proofs" q where q."request_id" = v_req."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_proofs"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."signature_requests" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_requests" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_requests" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_requests" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signatures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signatures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signatures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signatures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signature_proofs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_proofs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_proofs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_proofs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "signatures_tenant_idx" on "better_supabase"."signatures" ("tenant_id");

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block-data signatures
-- @bsb-hash sha256:cf342804420302d9273649d75906a117aeb5df8eeaf49354e997fd5f9785958f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block signatures@2 managed
-- @bsb-hash sha256:21a0e8340a6def61bec71ada10eee3fc65380de5b3ae6c01d5a25ad76650aedc
-- Simple electronic signatures on a frozen version of a record: drawn, typed or click signatures in parallel or in order, a hash that detects edits after signing, and an approval step a signer can decide.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."signature_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "version_id" uuid not null references "better_supabase"."versions" ("id") on delete restrict,
  "content_hash" text not null,
  "signers" uuid[] not null constraint bsb_signature_requests_signers_check check (cardinality("signers") >= 1 and cardinality("signers") <= 20 and array_position("signers", null) is null),
  "sign_order" text not null default 'parallel' constraint bsb_signature_requests_sign_order_check check ("sign_order" in ('parallel', 'sequential')),
  "status" text not null default 'pending',
  "approval_request_id" uuid,
  "message" text constraint bsb_signature_requests_message_check check ("message" is null or length("message") <= 2000),
  "meaning" text,
  "requested_by" uuid,
  "created_at" timestamptz not null default now(),
  "completed_at" timestamptz
);
-- What signing means (blocks.signatures.options.meanings), such as approved.

-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table "better_supabase"."signature_requests" add column "verification" text[];
alter table "better_supabase"."signature_requests" add column "verification_ttl" integer;
alter table "better_supabase"."signature_requests" add column "verify_until" timestamptz;
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_status"
  check ("status" in ('pending', 'awaiting_verification', 'completed', 'declined', 'cancelled', 'expired'));
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_verification"
  check ("verification" is null or "verification" <@ array['code', 'idin', 'voicelog']::text[]);
create index "signature_requests_subject_idx" on "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id");
create index "signature_requests_version_idx" on "better_supabase"."signature_requests" ("version_id");
create index "signature_requests_created_idx" on "better_supabase"."signature_requests" ("tenant_id", "created_at" desc, "id" desc);
create index "signature_requests_signers_idx" on "better_supabase"."signature_requests" using gin ("signers");
alter table "better_supabase"."signature_requests" enable row level security;
revoke all on "better_supabase"."signature_requests" from public, anon, authenticated;
grant select on "better_supabase"."signature_requests" to authenticated;
grant all on "better_supabase"."signature_requests" to service_role;
create policy bsb_signature_requests_read on "better_supabase"."signature_requests"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"));

create table "better_supabase"."signatures" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "method" text not null constraint bsb_signatures_method_check check ("method" in ('drawn', 'typed', 'click')),
  "typed_name" text constraint bsb_signatures_typed_name_check check ("typed_name" is null or length("typed_name") >= 1 and length("typed_name") <= 200),
  "image_attachment_id" uuid,
  "signed_hash" text not null,
  "ip" text constraint bsb_signatures_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signatures_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "signed_at" timestamptz not null,
  constraint bsb_signatures_check check ("method" <> 'typed' or "typed_name" is not null),
  constraint bsb_signatures_check1 check ("method" <> 'drawn' or "image_attachment_id" is not null),
  unique ("request_id", "signer")
);
-- How signed_hash was computed (sha-256-jcs: over the RFC 8785 evidence),
-- the session's assurance level and methods when the signer signed, and the
-- seal and RFC 3161 timestamp token an app's SignatureSealer adds.
alter table "better_supabase"."signatures" add column "hash_alg" text;
alter table "better_supabase"."signatures" alter column "hash_alg" set not null;
alter table "better_supabase"."signatures" add constraint "bsb_signatures_hash_alg"
  check ("hash_alg" in ('sha-256-jcs', 'sha-256-concat'));
alter table "better_supabase"."signatures" add column "aal" text constraint bsb_signatures_aal_check check ("aal" in ('aal1', 'aal2', 'aal3'));
alter table "better_supabase"."signatures" add column "amr" text[];
alter table "better_supabase"."signatures" add column "seal" text constraint bsb_signatures_seal_check check (length("seal") <= 65536);
alter table "better_supabase"."signatures" add column "timestamp_token" text constraint bsb_signatures_timestamp_token_check check (length("timestamp_token") <= 65536);
alter table "better_supabase"."signatures" add column "sealed_at" timestamptz;
alter table "better_supabase"."signatures" enable row level security;
revoke all on "better_supabase"."signatures" from public, anon, authenticated;
grant select on "better_supabase"."signatures" to authenticated;
grant all on "better_supabase"."signatures" to service_role;
create policy bsb_signatures_read on "better_supabase"."signatures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));
-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
create table "better_supabase"."signature_proofs" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "kind" text not null constraint bsb_signature_proofs_kind_check check ("kind" in ('code', 'idin', 'voicelog')),
  "status" text not null default 'pending' constraint bsb_signature_proofs_status_check check ("status" in ('pending', 'verified', 'failed', 'expired', 'superseded')),
  "channel" text constraint bsb_signature_proofs_channel_check check ("channel" in ('email', 'sms')),
  "destination_hash" text,
  "code_hash" text,
  "expires_at" timestamptz,
  "attempts" integer not null default 0 constraint bsb_signature_proofs_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 5 constraint bsb_signature_proofs_max_attempts_check check ("max_attempts" >= 1 and "max_attempts" <= 20),
  "result" jsonb,
  "path" text constraint bsb_signature_proofs_path_check check ("path" is null or (length("path") <= 1024 and "path" !~ '^[a-z][a-z0-9+.-]*:')),
  "ip" text constraint bsb_signature_proofs_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signature_proofs_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "verified_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_signature_proofs_check check ("kind" <> 'code' or ("channel" is not null and "code_hash" is not null and "expires_at" is not null)),
  constraint bsb_signature_proofs_check1 check ("kind" <> 'voicelog' or "path" is not null)
);
create index "signature_proofs_request_idx" on "better_supabase"."signature_proofs" ("request_id", "kind", "created_at" desc);
create index "signature_proofs_tenant_idx" on "better_supabase"."signature_proofs" ("tenant_id", "created_at" desc);
alter table "better_supabase"."signature_proofs" enable row level security;
revoke all on "better_supabase"."signature_proofs" from public, anon, authenticated;
grant select on "better_supabase"."signature_proofs" to authenticated;
grant all on "better_supabase"."signature_proofs" to service_role;
create policy bsb_signature_proofs_read on "better_supabase"."signature_proofs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));


-- Asks members to sign one version of a record. The version is frozen, so
-- retention and delete_version keep it; without one, the record's columns
-- are snapshotted first. meaning says what signing means, one of
-- blocks.signatures.options.meanings. fields: the extra columns
-- (columns your schema files add) to set.

create or replace function "better_supabase"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_version uuid := create_signature_request.version_id;
  v_hash text;
  v_row "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', create_signature_request.tenant, 'signatures.request'), false) and true)) then
    raise exception 'not allowed to request signatures on this record' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if create_signature_request.meaning is not null and create_signature_request.meaning not in ('authored', 'reviewed', 'approved', 'released', 'acknowledged', 'agreed') then
    raise exception 'meaning must be one of authored, reviewed, approved, released, acknowledged, agreed' using errcode = '22023', hint = 'SIGNATURE_REQUEST_MEANING_UNKNOWN';
  end if;
  if create_signature_request.sign_order not in ('parallel', 'sequential') then
    raise exception 'sign_order must be parallel or sequential' using errcode = '22023', hint = 'SIGNATURE_ORDER_INVALID';
  end if;
  if coalesce(cardinality(create_signature_request.signers), 0) not between 1 and 20
    or array_position(create_signature_request.signers, null) is not null
    or (select count(distinct x) from unnest(create_signature_request.signers) x) <> cardinality(create_signature_request.signers) then
    raise exception 'name between 1 and 20 different signers' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if exists (
    select 1 from unnest(create_signature_request.signers) x
    where not exists (
      select 1 from "better_supabase"."memberships" m
      where m."organization_id" = create_signature_request.tenant and m."user_id" = x
    )
  ) then
    raise exception 'every signer must be a member of the organization' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if create_signature_request.approval_request_id is not null and not exists (
    select 1 from "better_supabase"."approval_requests" a
    where a."id" = create_signature_request.approval_request_id
      and a."tenant_id" = create_signature_request.tenant
      and a."subject_type" = create_signature_request.subject_type
      and a."subject_id" = create_signature_request.subject_id
  ) then
    raise exception 'the approval request isn''t for this record' using errcode = '22023', hint = 'SIGNATURE_APPROVAL_NOT_FOUND';
  end if;
  if v_version is null then
    v_version := ("better_supabase"."snapshot_version"(create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id) ->> 'id')::uuid;
  end if;
  select x."content_hash" into v_hash
    from "better_supabase"."versions" x
    where x."id" = v_version
      and x."tenant_id" = create_signature_request.tenant
      and x."subject_type" = create_signature_request.subject_type
      and x."subject_id" = create_signature_request.subject_id;
  if v_hash is null then
    raise exception 'the version isn''t a version of this record' using errcode = '22023', hint = 'SIGNATURE_VERSION_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_request"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version;
    end if;
  end;
  update "better_supabase"."versions" x set "frozen" = true where x."id" = v_version and not x."frozen";
  insert into "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id", "version_id", "content_hash", "signers", "sign_order", "approval_request_id", "message", "meaning", "requested_by")
  values (create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version, v_hash, create_signature_request.signers, create_signature_request.sign_order, create_signature_request.approval_request_id, nullif(trim(create_signature_request.message), ''), create_signature_request.meaning, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event(
    'signature_request.requested',
    jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'id', v_row."id", 'versionId', v_row."version_id"),
    'signature-requests/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  perform better_supabase.audit_event(
    event_type => 'signature_request.requested',
    category => 'data',
    target_type => 'signature_request',
    record_id => v_row."id"::text,
    summary => 'requested signatures on ' || v_row."subject_type" || ' ' || v_row."subject_id",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'id', v_row."id", 'versionId', v_row."version_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_request"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'versionId', v_row."version_id", 'contentHash', v_row."content_hash", 'signers', to_jsonb(v_row."signers"), 'order', v_row."sign_order", 'status', v_row."status", 'approvalRequestId', v_row."approval_request_id", 'message', v_row."message", 'meaning', v_row."meaning", 'requiredProofs', to_jsonb(v_row."verification"), 'verifyBy', v_row."verify_until", 'requestedBy', v_row."requested_by", 'createdAt', v_row."created_at", 'completedAt', v_row."completed_at");
end;
$$;
revoke execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

-- Recomputes the signed version's hash from its content and each signature's
-- hash, and reports whether the record has a newer version since.
create or replace function "better_supabase"."signature_verification"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_req_hash text;
  v_current text;
  v_latest uuid;
  v_latest_hash text;
  v_items jsonb;
  v_signed boolean;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = signature_verification.request_id;
  if not found then
    return null;
  end if;
  v_req_hash := v_req."content_hash";
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  select x."id", x."content_hash" into v_latest, v_latest_hash
    from "better_supabase"."versions" x
    where x."subject_type" = v_req."subject_type" and x."subject_id" = v_req."subject_id"
    order by x."number" desc
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'signer', g."signer", 'valid', g."signed_hash" = case when g."hash_alg" = 'sha-256-jcs' then encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((g."aal")::text)::text, 'null') || ',' || '"amr":' || case when g."amr" is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(g."amr") with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req_hash)::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((g."image_attachment_id")::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((g."method")::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((g."request_id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((g."signer")::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((g."typed_name")::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex') else encode(extensions.digest(g."request_id"::text || ':' || v_req_hash || ':' || g."signer"::text || ':' || g."method" || ':' || coalesce(g."typed_name", '') || ':' || coalesce(g."image_attachment_id"::text, '') || ':' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'sha256'), 'hex') end) order by g."signed_at"), '[]'::jsonb)
    into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  select coalesce(bool_and((i ->> 'valid')::boolean), true) into v_signed from jsonb_array_elements(v_items) i;
  return jsonb_build_object(
    'valid', v_current is not distinct from v_req_hash and v_signed,
    'contentMatches', v_current is not distinct from v_req_hash,
    'changedSince', v_latest_hash is distinct from v_req_hash,
    'latestVersionId', v_latest,
    'signatures', v_items
  );
end;
$$;
revoke execute on function "better_supabase"."signature_verification"(uuid) from public, anon, authenticated;

-- @bsb-human-only
create or replace function "better_supabase"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_at timestamptz := clock_timestamp();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signatures"%rowtype;
  v_typed text := nullif(trim(sign_signature.typed_name), '');
  v_current text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_count integer;
  v_aal text := nullif(auth.jwt() ->> 'aal', '');
  v_amr text[] := case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then array(
    select coalesce(m.value ->> 'method', m.value #>> '{}') from jsonb_array_elements(auth.jwt() -> 'amr') as m (value)
  ) end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to sign' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if sign_signature.method not in ('drawn', 'typed', 'click') then
    raise exception 'method must be drawn, typed or click' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'typed' and v_typed is null then
    raise exception 'a typed signature needs the typed name' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'drawn' and sign_signature.image_attachment_id is null then
    raise exception 'a drawn signature needs its image attachment' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = sign_signature.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id" and g."signer" = v_me) then
    raise exception 'you already signed this request' using errcode = '23505', hint = 'SIGNATURE_ALREADY_SIGNED';
  end if;
  select count(*) into v_count from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  if v_req."sign_order" = 'sequential' and array_position(v_req."signers", v_me) <> v_count + 1 then
    raise exception 'an earlier signer hasn''t signed yet' using errcode = '55000', hint = 'SIGNATURE_OUT_OF_ORDER';
  end if;
  if sign_signature.image_attachment_id is not null and not exists (
    select 1 from "better_supabase"."attachments" a
    where a."id" = sign_signature.image_attachment_id
      and a."tenant_id" = v_req."tenant_id"
  ) then
    raise exception 'the signature image isn''t an attachment in this organization' using errcode = '22023', hint = 'SIGNATURE_IMAGE_NOT_FOUND';
  end if;
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  if v_current is distinct from v_req."content_hash" then
    raise exception 'the version to sign changed after the request was made' using errcode = '55000', hint = 'SIGNATURE_CONTENT_CHANGED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_sign"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using v_req."id", v_me, sign_signature.method;
    end if;
  end;
  insert into "better_supabase"."signatures" ("request_id", "tenant_id", "signer", "method", "typed_name", "image_attachment_id", "signed_hash", "hash_alg", "aal", "amr", "ip", "user_agent", "signed_at")
  values (v_req."id", v_req."tenant_id", v_me, sign_signature.method, v_typed, sign_signature.image_attachment_id,
    encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((v_aal)::text)::text, 'null') || ',' || '"amr":' || case when v_amr is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(v_amr) with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req."content_hash")::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((sign_signature.image_attachment_id)::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((sign_signature.method)::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((v_req."id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(v_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((v_me)::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((v_typed)::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex'),
    'sha-256-jcs', v_aal, v_amr,
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512),
    v_at)
  returning * into v_row;
  perform "better_supabase".emit_event(
    'signature_request.signed',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'signatureId', v_row."id", 'signer', v_me, 'method', v_row."method"),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  perform better_supabase.audit_event(
    event_type => 'signature_request.signed',
    category => 'data',
    target_type => 'signature_request',
    record_id => v_req."id"::text,
    summary => 'signed ' || v_req."subject_type" || ' ' || v_req."subject_id",
    tenant => (v_req."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'signatureId', v_row."id", 'signer', v_me, 'method', v_row."method")
  );
  -- A signer who approves the linked request's current step decides it.
  if v_req."approval_request_id" is not null and "better_supabase"."approval_eligible"(v_req."approval_request_id") then
    perform "better_supabase"."decide_approval"(v_req."approval_request_id", 'approved', 'Signed electronically');
  end if;
  if v_count + 1 >= cardinality(v_req."signers") then
    if coalesce(cardinality(v_req."verification"), 0) > 0 then
      update "better_supabase"."signature_requests" x set "status" = 'awaiting_verification',
        "verify_until" = v_at + make_interval(secs => coalesce(v_req."verification_ttl", 86400))
        where x."id" = v_req."id"
        returning * into v_req;
      perform "better_supabase".emit_event(
    'signature_request.verification_started',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'verification', to_jsonb(v_req."verification")),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
      perform "better_supabase"."complete_signature_request"(v_req."id");
      select * into v_req from "better_supabase"."signature_requests" x where x."id" = v_req."id";
    else
      update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = v_at
      where x."id" = v_req."id"
      returning * into v_req;
    perform "better_supabase".emit_event(
    'signature_request.completed',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'versionId', v_req."version_id", 'meaning', v_req."meaning"),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_sign"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_row."id", v_req."status";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at") || jsonb_build_object('requestStatus', v_req."status");
end;
$$;
revoke execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

-- Stores the seal and RFC 3161 timestamp token an app's SignatureSealer made
-- over the signature's hash, once: the signer or the service role, and only
-- while the signature has none.
-- @bsb-human-only
create or replace function "better_supabase"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."signatures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if seal_signature.seal is null and seal_signature.timestamp_token is null then
    raise exception 'pass a seal, a timestamp token or both' using errcode = '22023', hint = 'SIGNATURE_SEAL_EMPTY';
  end if;
  update "better_supabase"."signatures" g set
    "seal" = seal_signature.seal,
    "timestamp_token" = seal_signature.timestamp_token,
    "sealed_at" = clock_timestamp()
  where g."id" = seal_signature.signature_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or g."signer" = auth.uid())
    and g."seal" is null and g."timestamp_token" is null
  returning * into v_row;
  if not found then
    raise exception 'no unsealed signature of yours has this id' using errcode = 'P0002', hint = 'SIGNATURE_SEAL_REFUSED';
  end if;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at");
end;
$$;
revoke execute on function "better_supabase"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seal_signature"(uuid, text, text) to authenticated, service_role;

-- A signer refuses; the request closes for everyone.
-- @bsb-human-only
create or replace function "better_supabase"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = decline_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'declined', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  perform "better_supabase".emit_event(
    'signature_request.declined',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'signer', v_me),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  perform better_supabase.audit_event(
    event_type => 'signature_request.declined',
    category => 'data',
    target_type => 'signature_request',
    record_id => v_req."id"::text,
    summary => 'declined to sign' || coalesce(': ' || left(decline_signature_request.reason, 200), ''),
    tenant => (v_req."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'signer', v_me)
  );
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "better_supabase"."decline_signature_request"(uuid, text) to authenticated, service_role;

-- The requester, or a holder of the manage permission, withdraws a request that
-- waits for a signature or for a proof of consent.
create or replace function "better_supabase"."cancel_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = cancel_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to cancel this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'cancelled', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  perform "better_supabase".emit_event(
    'signature_request.cancelled',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id"),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  perform better_supabase.audit_event(
    event_type => 'signature_request.cancelled',
    category => 'data',
    target_type => 'signature_request',
    record_id => v_req."id"::text,
    summary => 'cancelled a signature request',
    tenant => (v_req."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id")
  );
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_signature_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_items jsonb;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = get_signature_request.request_id;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'requestId', g."request_id", 'signer', g."signer", 'method', g."method", 'typedName', g."typed_name", 'imageAttachmentId', g."image_attachment_id", 'signedHash', g."signed_hash", 'hashAlg', g."hash_alg", 'aal', g."aal", 'amr', to_jsonb(g."amr"), 'seal', g."seal", 'timestampToken', g."timestamp_token", 'sealedAt', g."sealed_at", 'ip', g."ip", 'userAgent', g."user_agent", 'signedAt', g."signed_at") order by g."signed_at"), '[]'::jsonb) into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at") || jsonb_build_object('signatures', v_items, 'verification', "better_supabase"."signature_verification"(v_req."id"));
end;
$$;
revoke execute on function "better_supabase"."get_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_signature_request"(uuid) to authenticated, service_role;

-- A record's requests, or with mine the requests the caller is asked to sign,
-- newest first. before and before_id (the last request's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_signature_requests.mine or coalesce(better_supabase.can('tenant', list_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'versionId', q."version_id", 'contentHash', q."content_hash", 'signers', to_jsonb(q."signers"), 'order', q."sign_order", 'status', q."status", 'approvalRequestId', q."approval_request_id", 'message', q."message", 'meaning', q."meaning", 'requiredProofs', to_jsonb(q."verification"), 'verifyBy', q."verify_until", 'requestedBy', q."requested_by", 'createdAt', q."created_at", 'completedAt', q."completed_at") order by q."created_at" desc, q."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."signature_requests" x
    where x."tenant_id" = list_signature_requests.tenant
      and (list_signature_requests.subject_type is null or x."subject_type" = list_signature_requests.subject_type)
      and (list_signature_requests.subject_id is null or x."subject_id" = list_signature_requests.subject_id)
      and (list_signature_requests.status is null or x."status" = list_signature_requests.status)
      and (list_signature_requests.before is null or (x."created_at", x."id") < (list_signature_requests.before, coalesce(list_signature_requests.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (not list_signature_requests.mine or auth.uid() = any (x."signers"))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_signature_requests.page_size, 50), 1), 200)
  ) q;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

-- A keyset page of signature requests, newest first (ADR 1077). filters is
-- { status, subjectType, subjectId (each a value or a list), mine, search,
-- sort (createdAt, completedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. A caller sees the requests they are asked to sign
-- and the ones they can read.
create or replace function "better_supabase"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_signature_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or coalesce(better_supabase.can('tenant', page_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'SIGNATURE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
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
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'completedAt') then
    raise exception 'sort is one of createdAt, completedAt' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (coalesce(x."completed_at", timestamptz '-infinity'), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."completed_at", timestamptz '-infinity') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          coalesce(x."completed_at", timestamptz '-infinity') <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."completed_at", timestamptz '-infinity') < (v_after ->> 0)::timestamptz)
            or (coalesce(x."completed_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."completed_at", timestamptz '-infinity') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function "better_supabase"."signature_proofs_met"(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from "better_supabase"."signature_requests" x
    cross join unnest(x."signers") as s (signer)
    cross join unnest(coalesce(x."verification", array[]::text[])) as k (kind)
    where x."id" = signature_proofs_met.request_id
      and not exists (
        select 1 from "better_supabase"."signature_proofs" q
        where q."request_id" = x."id" and q."signer" = s.signer
          and q."kind" = k.kind and q."status" = 'verified'
      )
  );
$$;
revoke execute on function "better_supabase"."signature_proofs_met"(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function "better_supabase"."complete_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_deal uuid;
  v_origin text;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = complete_signature_request.request_id for update;
  if not found or v_req."status" <> 'awaiting_verification' then
    return null;
  end if;
  if v_req."verify_until" is not null and v_req."verify_until" < clock_timestamp() then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  if not "better_supabase"."signature_proofs_met"(v_req."id") then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = clock_timestamp()
    where x."id" = v_req."id"
    returning * into v_req;
  perform "better_supabase".emit_event(
    'signature_request.verified',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'verification', to_jsonb(v_req."verification")),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  perform better_supabase.audit_event(
    event_type => 'signature_request.verified',
    category => 'data',
    target_type => 'signature_request',
    record_id => v_req."id"::text,
    summary => 'verified the consent of the signers of ' || v_req."subject_type" || ' ' || v_req."subject_id",
    tenant => (v_req."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'verification', to_jsonb(v_req."verification"))
  );
  perform "better_supabase".emit_event(
    'signature_request.completed',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id", 'versionId', v_req."version_id", 'meaning', v_req."meaning"),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  if v_req."subject_type" = 'deal' and v_req."subject_id" ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_deal := v_req."subject_id"::uuid;
  elsif v_req."subject_type" = 'quote' and v_req."subject_id" ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select x."origin_id" into v_origin from "better_supabase"."quotes" x
    where x."id" = v_req."subject_id"::uuid
      and x."origin_type" = 'deal';
    if v_origin ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      v_deal := v_origin::uuid;
    end if;
  end if;
  if v_deal is not null then
    perform "better_supabase"."mark_deal_won"(v_deal, 'Signed with proof of consent');
  end if;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."complete_signature_request"(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function "better_supabase"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = require_signature_verification.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to ask for proofs on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' or exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id") then
    raise exception 'proofs can be asked only of a pending request nobody signed yet' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array['code', 'idin', 'voicelog']::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    raise exception 'kinds is a list of different values from code, idin, voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    raise exception 'ttl_seconds is between 60 and 2592000' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_requests" x set "verification" = require_signature_verification.kinds, "verification_ttl" = require_signature_verification.ttl_seconds
    where x."id" = v_req."id"
    returning * into v_req;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function "better_supabase"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role issues codes' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = issue_signature_code.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('code' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no one-time code' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (issue_signature_code.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    raise exception 'channel is email or sms' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    raise exception 'pass the SHA-256 hex hash of the code and the address it went to' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    raise exception 'ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'superseded'
    where q."request_id" = v_req."id" and q."signer" = issue_signature_code.signer
      and q."kind" = 'code' and q."status" = 'pending';
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "channel", "destination_hash", "code_hash", "expires_at", "max_attempts")
  values (v_req."id", v_req."tenant_id", issue_signature_code.signer, 'code', issue_signature_code.channel,
    encode(extensions.digest(convert_to(lower(trim(issue_signature_code.destination)), 'UTF8'), 'sha256'), 'hex'),
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function "better_supabase"."signature_code_hash"(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(signature_code_hash.request_id::text || ':' || signature_code_hash.code, 'UTF8')), 'hex') $$;
revoke execute on function "better_supabase"."signature_code_hash"(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function "better_supabase"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to verify a code' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = verify_signature_code.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer open' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  select * into v_row from "better_supabase"."signature_proofs" q
    where q."request_id" = v_req."id" and q."signer" = v_me and q."kind" = 'code' and q."status" = 'pending'
    order by q."created_at" desc limit 1
    for update;
  if not found then
    return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."expires_at" < clock_timestamp() then
    update "better_supabase"."signature_proofs" q set "status" = 'expired' where q."id" = v_row."id";
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."code_hash" is distinct from encode(sha256(convert_to(v_req."id"::text || ':' || verify_signature_code.code, 'UTF8')), 'hex') then
    update "better_supabase"."signature_proofs" q set "attempts" = q."attempts" + 1,
      "status" = case when q."attempts" + 1 >= q."max_attempts" then 'failed' else q."status" end
      where q."id" = v_row."id"
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row."status" = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row."max_attempts" - v_row."attempts", 0), 'requestStatus', v_req."status");
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'verified', "verified_at" = clock_timestamp(), "attempts" = q."attempts" + 1,
    "ip" = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    "user_agent" = left(v_headers ->> 'user-agent', 512)
    where q."id" = v_row."id";
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "better_supabase"."verify_signature_code"(uuid, text) to authenticated, service_role;

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function "better_supabase"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records an iDIN result' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    raise exception 'result is an object with status success or failed' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = record_signature_idin.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('idin' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no iDIN result' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (record_signature_idin.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "result", "verified_at")
  values (v_req."id", v_req."tenant_id", record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function "better_supabase"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = attach_signature_voicelog.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if attach_signature_voicelog.signer is not null and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role attaches a voicelog for another signer' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('voicelog' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    raise exception 'path is the storage path of the recording, not a URL' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "path", "ip", "user_agent", "verified_at")
  values (v_req."id", v_req."tenant_id", v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function "better_supabase"."expire_signature_requests"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_count integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role expires requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  for v_req in
    select * from "better_supabase"."signature_requests" x
    where x."status" = 'awaiting_verification' and x."verify_until" < clock_timestamp()
    order by x."verify_until"
    for update skip locked
  loop
    update "better_supabase"."signature_requests" x set "status" = 'expired', "completed_at" = clock_timestamp()
      where x."id" = v_req."id"
      returning * into v_req;
    update "better_supabase"."signature_proofs" q set "status" = 'expired'
      where q."request_id" = v_req."id" and q."status" = 'pending';
    perform "better_supabase".emit_event(
    'signature_request.expired',
    jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id"),
    'signature-requests/' || v_req."id"::text,
    (v_req."tenant_id")::text,
    null,
    'better-supabase/signatures'
  );
  perform better_supabase.audit_event(
    event_type => 'signature_request.expired',
    category => 'data',
    target_type => 'signature_request',
    record_id => v_req."id"::text,
    summary => 'ended the wait for proofs of consent',
    tenant => (v_req."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'id', v_req."id")
  );
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_signature_requests"() to service_role;

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function "better_supabase"."list_signature_proofs"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = list_signature_proofs.request_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q."id", 'requestId', q."request_id", 'signer', q."signer", 'kind', q."kind", 'status', q."status", 'channel', q."channel", 'expiresAt', q."expires_at", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'result', q."result", 'path', q."path", 'ip', q."ip", 'verifiedAt', q."verified_at", 'createdAt', q."created_at") order by q."created_at") from "better_supabase"."signature_proofs" q where q."request_id" = v_req."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_proofs"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."signature_requests" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_requests" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_requests" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_requests" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signatures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signatures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signatures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signatures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signature_proofs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_proofs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_proofs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_proofs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "signatures_tenant_idx" on "better_supabase"."signatures" ("tenant_id");

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.signature_requests deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"signature_request","event_prefix":"signature_request"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block-data signatures
-- @bsb-hash sha256:cf342804420302d9273649d75906a117aeb5df8eeaf49354e997fd5f9785958f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block signatures@2 managed
-- @bsb-hash sha256:1e18859a688fc105aa65f635640723344c3fb72626cc128454d6a1d828c7192c
-- Simple electronic signatures on a frozen version of a record: drawn, typed or click signatures in parallel or in order, a hash that detects edits after signing, and an approval step a signer can decide.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create table "app_private"."signature_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "version_id" uuid not null references "better_supabase"."versions" ("id") on delete restrict,
  "content_hash" text not null,
  "signers" uuid[] not null constraint bsb_signature_requests_signers_check check (cardinality("signers") >= 1 and cardinality("signers") <= 20 and array_position("signers", null) is null),
  "sign_order" text not null default 'parallel' constraint bsb_signature_requests_sign_order_check check ("sign_order" in ('parallel', 'sequential')),
  "status" text not null default 'pending',
  "approval_request_id" uuid,
  "message" text constraint bsb_signature_requests_message_check check ("message" is null or length("message") <= 2000),
  "meaning" text,
  "requested_by" uuid,
  "created_at" timestamptz not null default now(),
  "completed_at" timestamptz
);
-- What signing means (blocks.signatures.options.meanings), such as approved.

-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table "app_private"."signature_requests" add column "verification" text[];
alter table "app_private"."signature_requests" add column "verification_ttl" integer;
alter table "app_private"."signature_requests" add column "verify_until" timestamptz;
alter table "app_private"."signature_requests" add constraint "bsb_signatures_status"
  check ("status" in ('pending', 'awaiting_verification', 'completed', 'declined', 'cancelled', 'expired'));
alter table "app_private"."signature_requests" add constraint "bsb_signatures_verification"
  check ("verification" is null or "verification" <@ array['code', 'idin', 'voicelog']::text[]);
create index "signature_requests_subject_idx" on "app_private"."signature_requests" ("tenant_id", "subject_type", "subject_id");
create index "signature_requests_version_idx" on "app_private"."signature_requests" ("version_id");
create index "signature_requests_created_idx" on "app_private"."signature_requests" ("tenant_id", "created_at" desc, "id" desc);
create index "signature_requests_signers_idx" on "app_private"."signature_requests" using gin ("signers");
alter table "app_private"."signature_requests" enable row level security;
revoke all on "app_private"."signature_requests" from public, anon, authenticated;
grant select on "app_private"."signature_requests" to authenticated;
grant all on "app_private"."signature_requests" to service_role;
create policy bsb_signature_requests_read on "app_private"."signature_requests"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"));

create table "app_private"."signatures" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "app_private"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "method" text not null constraint bsb_signatures_method_check check ("method" in ('drawn', 'typed', 'click')),
  "typed_name" text constraint bsb_signatures_typed_name_check check ("typed_name" is null or length("typed_name") >= 1 and length("typed_name") <= 200),
  "image_attachment_id" uuid,
  "signed_hash" text not null,
  "ip" text constraint bsb_signatures_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signatures_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "signed_at" timestamptz not null,
  constraint bsb_signatures_check check ("method" <> 'typed' or "typed_name" is not null),
  constraint bsb_signatures_check1 check ("method" <> 'drawn' or "image_attachment_id" is not null),
  unique ("request_id", "signer")
);
-- How signed_hash was computed (sha-256-jcs: over the RFC 8785 evidence),
-- the session's assurance level and methods when the signer signed, and the
-- seal and RFC 3161 timestamp token an app's SignatureSealer adds.
alter table "app_private"."signatures" add column "hash_alg" text;
alter table "app_private"."signatures" alter column "hash_alg" set not null;
alter table "app_private"."signatures" add constraint "bsb_signatures_hash_alg"
  check ("hash_alg" in ('sha-256-jcs', 'sha-256-concat'));
alter table "app_private"."signatures" add column "aal" text constraint bsb_signatures_aal_check check ("aal" in ('aal1', 'aal2', 'aal3'));
alter table "app_private"."signatures" add column "amr" text[];
alter table "app_private"."signatures" add column "seal" text constraint bsb_signatures_seal_check check (length("seal") <= 65536);
alter table "app_private"."signatures" add column "timestamp_token" text constraint bsb_signatures_timestamp_token_check check (length("timestamp_token") <= 65536);
alter table "app_private"."signatures" add column "sealed_at" timestamptz;
alter table "app_private"."signatures" enable row level security;
revoke all on "app_private"."signatures" from public, anon, authenticated;
grant select on "app_private"."signatures" to authenticated;
grant all on "app_private"."signatures" to service_role;
create policy bsb_signatures_read on "app_private"."signatures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));
-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
create table "app_private"."signature_proofs" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "app_private"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "kind" text not null constraint bsb_signature_proofs_kind_check check ("kind" in ('code', 'idin', 'voicelog')),
  "status" text not null default 'pending' constraint bsb_signature_proofs_status_check check ("status" in ('pending', 'verified', 'failed', 'expired', 'superseded')),
  "channel" text constraint bsb_signature_proofs_channel_check check ("channel" in ('email', 'sms')),
  "destination_hash" text,
  "code_hash" text,
  "expires_at" timestamptz,
  "attempts" integer not null default 0 constraint bsb_signature_proofs_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 5 constraint bsb_signature_proofs_max_attempts_check check ("max_attempts" >= 1 and "max_attempts" <= 20),
  "result" jsonb,
  "path" text constraint bsb_signature_proofs_path_check check ("path" is null or (length("path") <= 1024 and "path" !~ '^[a-z][a-z0-9+.-]*:')),
  "ip" text constraint bsb_signature_proofs_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signature_proofs_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "verified_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_signature_proofs_check check ("kind" <> 'code' or ("channel" is not null and "code_hash" is not null and "expires_at" is not null)),
  constraint bsb_signature_proofs_check1 check ("kind" <> 'voicelog' or "path" is not null)
);
create index "signature_proofs_request_idx" on "app_private"."signature_proofs" ("request_id", "kind", "created_at" desc);
create index "signature_proofs_tenant_idx" on "app_private"."signature_proofs" ("tenant_id", "created_at" desc);
alter table "app_private"."signature_proofs" enable row level security;
revoke all on "app_private"."signature_proofs" from public, anon, authenticated;
grant select on "app_private"."signature_proofs" to authenticated;
grant all on "app_private"."signature_proofs" to service_role;
create policy bsb_signature_proofs_read on "app_private"."signature_proofs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));


-- Asks members to sign one version of a record. The version is frozen, so
-- retention and delete_version keep it; without one, the record's columns
-- are snapshotted first. meaning says what signing means, one of
-- blocks.signatures.options.meanings. fields: the extra columns
-- (columns your schema files add) to set.

create or replace function "app_private"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_version uuid := create_signature_request.version_id;
  v_hash text;
  v_row "app_private"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', create_signature_request.tenant, 'signatures.request'), false) and true)) then
    raise exception 'not allowed to request signatures on this record' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if create_signature_request.meaning is not null and create_signature_request.meaning not in ('authored', 'reviewed', 'approved', 'released', 'acknowledged', 'agreed') then
    raise exception 'meaning must be one of authored, reviewed, approved, released, acknowledged, agreed' using errcode = '22023', hint = 'SIGNATURE_REQUEST_MEANING_UNKNOWN';
  end if;
  if create_signature_request.sign_order not in ('parallel', 'sequential') then
    raise exception 'sign_order must be parallel or sequential' using errcode = '22023', hint = 'SIGNATURE_ORDER_INVALID';
  end if;
  if coalesce(cardinality(create_signature_request.signers), 0) not between 1 and 20
    or array_position(create_signature_request.signers, null) is not null
    or (select count(distinct x) from unnest(create_signature_request.signers) x) <> cardinality(create_signature_request.signers) then
    raise exception 'name between 1 and 20 different signers' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if exists (
    select 1 from unnest(create_signature_request.signers) x
    where not exists (
      select 1 from "better_supabase"."memberships" m
      where m."organization_id" = create_signature_request.tenant and m."user_id" = x
    )
  ) then
    raise exception 'every signer must be a member of the organization' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if create_signature_request.approval_request_id is not null then
    raise exception 'linking an approval request needs the approvals module' using errcode = '22023', hint = 'SIGNATURE_APPROVAL_UNSUPPORTED';
  end if;
  if v_version is null then
    v_version := ("better_supabase"."snapshot_version"(create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id) ->> 'id')::uuid;
  end if;
  select x."content_hash" into v_hash
    from "better_supabase"."versions" x
    where x."id" = v_version
      and x."tenant_id" = create_signature_request.tenant
      and x."subject_type" = create_signature_request.subject_type
      and x."subject_id" = create_signature_request.subject_id;
  if v_hash is null then
    raise exception 'the version isn''t a version of this record' using errcode = '22023', hint = 'SIGNATURE_VERSION_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_request"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version;
    end if;
  end;
  update "better_supabase"."versions" x set "frozen" = true where x."id" = v_version and not x."frozen";
  insert into "app_private"."signature_requests" ("tenant_id", "subject_type", "subject_id", "version_id", "content_hash", "signers", "sign_order", "approval_request_id", "message", "meaning", "requested_by")
  values (create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version, v_hash, create_signature_request.signers, create_signature_request.sign_order, create_signature_request.approval_request_id, nullif(trim(create_signature_request.message), ''), create_signature_request.meaning, auth.uid())
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_request"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'versionId', v_row."version_id", 'contentHash', v_row."content_hash", 'signers', to_jsonb(v_row."signers"), 'order', v_row."sign_order", 'status', v_row."status", 'approvalRequestId', v_row."approval_request_id", 'message', v_row."message", 'meaning', v_row."meaning", 'requiredProofs', to_jsonb(v_row."verification"), 'verifyBy', v_row."verify_until", 'requestedBy', v_row."requested_by", 'createdAt', v_row."created_at", 'completedAt', v_row."completed_at");
end;
$$;
revoke execute on function "app_private"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "app_private"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

-- Recomputes the signed version's hash from its content and each signature's
-- hash, and reports whether the record has a newer version since.
create or replace function "app_private"."signature_verification"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
  v_req_hash text;
  v_current text;
  v_latest uuid;
  v_latest_hash text;
  v_items jsonb;
  v_signed boolean;
begin
  select * into v_req from "app_private"."signature_requests" x where x."id" = signature_verification.request_id;
  if not found then
    return null;
  end if;
  v_req_hash := v_req."content_hash";
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  select x."id", x."content_hash" into v_latest, v_latest_hash
    from "better_supabase"."versions" x
    where x."subject_type" = v_req."subject_type" and x."subject_id" = v_req."subject_id"
    order by x."number" desc
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'signer', g."signer", 'valid', g."signed_hash" = case when g."hash_alg" = 'sha-256-jcs' then encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((g."aal")::text)::text, 'null') || ',' || '"amr":' || case when g."amr" is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(g."amr") with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req_hash)::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((g."image_attachment_id")::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((g."method")::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((g."request_id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((g."signer")::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((g."typed_name")::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex') else encode(extensions.digest(g."request_id"::text || ':' || v_req_hash || ':' || g."signer"::text || ':' || g."method" || ':' || coalesce(g."typed_name", '') || ':' || coalesce(g."image_attachment_id"::text, '') || ':' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'sha256'), 'hex') end) order by g."signed_at"), '[]'::jsonb)
    into v_items
    from "app_private"."signatures" g where g."request_id" = v_req."id";
  select coalesce(bool_and((i ->> 'valid')::boolean), true) into v_signed from jsonb_array_elements(v_items) i;
  return jsonb_build_object(
    'valid', v_current is not distinct from v_req_hash and v_signed,
    'contentMatches', v_current is not distinct from v_req_hash,
    'changedSince', v_latest_hash is distinct from v_req_hash,
    'latestVersionId', v_latest,
    'signatures', v_items
  );
end;
$$;
revoke execute on function "app_private"."signature_verification"(uuid) from public, anon, authenticated;

-- @bsb-human-only
create or replace function "app_private"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_at timestamptz := clock_timestamp();
  v_req "app_private"."signature_requests"%rowtype;
  v_row "app_private"."signatures"%rowtype;
  v_typed text := nullif(trim(sign_signature.typed_name), '');
  v_current text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_count integer;
  v_aal text := nullif(auth.jwt() ->> 'aal', '');
  v_amr text[] := case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then array(
    select coalesce(m.value ->> 'method', m.value #>> '{}') from jsonb_array_elements(auth.jwt() -> 'amr') as m (value)
  ) end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to sign' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if sign_signature.method not in ('drawn', 'typed', 'click') then
    raise exception 'method must be drawn, typed or click' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'typed' and v_typed is null then
    raise exception 'a typed signature needs the typed name' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'drawn' and sign_signature.image_attachment_id is null then
    raise exception 'a drawn signature needs its image attachment' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = sign_signature.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if exists (select 1 from "app_private"."signatures" g where g."request_id" = v_req."id" and g."signer" = v_me) then
    raise exception 'you already signed this request' using errcode = '23505', hint = 'SIGNATURE_ALREADY_SIGNED';
  end if;
  select count(*) into v_count from "app_private"."signatures" g where g."request_id" = v_req."id";
  if v_req."sign_order" = 'sequential' and array_position(v_req."signers", v_me) <> v_count + 1 then
    raise exception 'an earlier signer hasn''t signed yet' using errcode = '55000', hint = 'SIGNATURE_OUT_OF_ORDER';
  end if;
  if sign_signature.method = 'drawn' then
    raise exception 'a drawn signature needs the attachments module for its image' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  if v_current is distinct from v_req."content_hash" then
    raise exception 'the version to sign changed after the request was made' using errcode = '55000', hint = 'SIGNATURE_CONTENT_CHANGED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_sign"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using v_req."id", v_me, sign_signature.method;
    end if;
  end;
  insert into "app_private"."signatures" ("request_id", "tenant_id", "signer", "method", "typed_name", "image_attachment_id", "signed_hash", "hash_alg", "aal", "amr", "ip", "user_agent", "signed_at")
  values (v_req."id", v_req."tenant_id", v_me, sign_signature.method, v_typed, sign_signature.image_attachment_id,
    encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((v_aal)::text)::text, 'null') || ',' || '"amr":' || case when v_amr is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(v_amr) with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req."content_hash")::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((sign_signature.image_attachment_id)::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((sign_signature.method)::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((v_req."id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(v_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((v_me)::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((v_typed)::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex'),
    'sha-256-jcs', v_aal, v_amr,
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512),
    v_at)
  returning * into v_row;
  null;
  if v_count + 1 >= cardinality(v_req."signers") then
    if coalesce(cardinality(v_req."verification"), 0) > 0 then
      update "app_private"."signature_requests" x set "status" = 'awaiting_verification',
        "verify_until" = v_at + make_interval(secs => coalesce(v_req."verification_ttl", 86400))
        where x."id" = v_req."id"
        returning * into v_req;
      null;
      perform "app_private"."complete_signature_request"(v_req."id");
      select * into v_req from "app_private"."signature_requests" x where x."id" = v_req."id";
    else
      update "app_private"."signature_requests" x set "status" = 'completed', "completed_at" = v_at
      where x."id" = v_req."id"
      returning * into v_req;
    null;
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_sign"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_row."id", v_req."status";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at") || jsonb_build_object('requestStatus', v_req."status");
end;
$$;
revoke execute on function "app_private"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "app_private"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

-- Stores the seal and RFC 3161 timestamp token an app's SignatureSealer made
-- over the signature's hash, once: the signer or the service role, and only
-- while the signature has none.
-- @bsb-human-only
create or replace function "app_private"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."signatures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if seal_signature.seal is null and seal_signature.timestamp_token is null then
    raise exception 'pass a seal, a timestamp token or both' using errcode = '22023', hint = 'SIGNATURE_SEAL_EMPTY';
  end if;
  update "app_private"."signatures" g set
    "seal" = seal_signature.seal,
    "timestamp_token" = seal_signature.timestamp_token,
    "sealed_at" = clock_timestamp()
  where g."id" = seal_signature.signature_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or g."signer" = auth.uid())
    and g."seal" is null and g."timestamp_token" is null
  returning * into v_row;
  if not found then
    raise exception 'no unsealed signature of yours has this id' using errcode = 'P0002', hint = 'SIGNATURE_SEAL_REFUSED';
  end if;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at");
end;
$$;
revoke execute on function "app_private"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "app_private"."seal_signature"(uuid, text, text) to authenticated, service_role;

-- A signer refuses; the request closes for everyone.
-- @bsb-human-only
create or replace function "app_private"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "app_private"."signature_requests"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = decline_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "app_private"."signature_requests" x set "status" = 'declined', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "app_private"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "app_private"."decline_signature_request"(uuid, text) to authenticated, service_role;

-- The requester, or a holder of the manage permission, withdraws a request that
-- waits for a signature or for a proof of consent.
create or replace function "app_private"."cancel_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = cancel_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to cancel this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "app_private"."signature_requests" x set "status" = 'cancelled', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "app_private"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "app_private"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "app_private"."get_signature_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
  v_items jsonb;
begin
  select * into v_req from "app_private"."signature_requests" x where x."id" = get_signature_request.request_id;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'requestId', g."request_id", 'signer', g."signer", 'method', g."method", 'typedName', g."typed_name", 'imageAttachmentId', g."image_attachment_id", 'signedHash', g."signed_hash", 'hashAlg', g."hash_alg", 'aal', g."aal", 'amr', to_jsonb(g."amr"), 'seal', g."seal", 'timestampToken', g."timestamp_token", 'sealedAt', g."sealed_at", 'ip', g."ip", 'userAgent', g."user_agent", 'signedAt', g."signed_at") order by g."signed_at"), '[]'::jsonb) into v_items
    from "app_private"."signatures" g where g."request_id" = v_req."id";
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at") || jsonb_build_object('signatures', v_items, 'verification', "app_private"."signature_verification"(v_req."id"));
end;
$$;
revoke execute on function "app_private"."get_signature_request"(uuid) from public, anon;
grant execute on function "app_private"."get_signature_request"(uuid) to authenticated, service_role;

-- A record's requests, or with mine the requests the caller is asked to sign,
-- newest first. before and before_id (the last request's createdAt and id)
-- page back.

create or replace function "app_private"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_signature_requests.mine or coalesce(better_supabase.can('tenant', list_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'versionId', q."version_id", 'contentHash', q."content_hash", 'signers', to_jsonb(q."signers"), 'order', q."sign_order", 'status', q."status", 'approvalRequestId', q."approval_request_id", 'message', q."message", 'meaning', q."meaning", 'requiredProofs', to_jsonb(q."verification"), 'verifyBy', q."verify_until", 'requestedBy', q."requested_by", 'createdAt', q."created_at", 'completedAt', q."completed_at") order by q."created_at" desc, q."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "app_private"."signature_requests" x
    where x."tenant_id" = list_signature_requests.tenant
      and (list_signature_requests.subject_type is null or x."subject_type" = list_signature_requests.subject_type)
      and (list_signature_requests.subject_id is null or x."subject_id" = list_signature_requests.subject_id)
      and (list_signature_requests.status is null or x."status" = list_signature_requests.status)
      and (list_signature_requests.before is null or (x."created_at", x."id") < (list_signature_requests.before, coalesce(list_signature_requests.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (not list_signature_requests.mine or auth.uid() = any (x."signers"))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_signature_requests.page_size, 50), 1), 200)
  ) q;
  return v_rows;
end;
$$;
revoke execute on function "app_private"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "app_private"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

-- A keyset page of signature requests, newest first (ADR 1077). filters is
-- { status, subjectType, subjectId (each a value or a list), mine, search,
-- sort (createdAt, completedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. A caller sees the requests they are asked to sign
-- and the ones they can read.
create or replace function "app_private"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_signature_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or coalesce(better_supabase.can('tenant', page_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'SIGNATURE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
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
      select 1 from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'completedAt') then
    raise exception 'sort is one of createdAt, completedAt' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (coalesce(x."completed_at", timestamptz '-infinity'), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."completed_at", timestamptz '-infinity') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          coalesce(x."completed_at", timestamptz '-infinity') <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."completed_at", timestamptz '-infinity') < (v_after ->> 0)::timestamptz)
            or (coalesce(x."completed_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."completed_at", timestamptz '-infinity') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function "app_private"."signature_proofs_met"(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from "app_private"."signature_requests" x
    cross join unnest(x."signers") as s (signer)
    cross join unnest(coalesce(x."verification", array[]::text[])) as k (kind)
    where x."id" = signature_proofs_met.request_id
      and not exists (
        select 1 from "app_private"."signature_proofs" q
        where q."request_id" = x."id" and q."signer" = s.signer
          and q."kind" = k.kind and q."status" = 'verified'
      )
  );
$$;
revoke execute on function "app_private"."signature_proofs_met"(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function "app_private"."complete_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;

begin
  select * into v_req from "app_private"."signature_requests" x where x."id" = complete_signature_request.request_id for update;
  if not found or v_req."status" <> 'awaiting_verification' then
    return null;
  end if;
  if v_req."verify_until" is not null and v_req."verify_until" < clock_timestamp() then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  if not "app_private"."signature_proofs_met"(v_req."id") then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  update "app_private"."signature_requests" x set "status" = 'completed', "completed_at" = clock_timestamp()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "app_private"."complete_signature_request"(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function "app_private"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = require_signature_verification.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to ask for proofs on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' or exists (select 1 from "app_private"."signatures" g where g."request_id" = v_req."id") then
    raise exception 'proofs can be asked only of a pending request nobody signed yet' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array['code', 'idin', 'voicelog']::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    raise exception 'kinds is a list of different values from code, idin, voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    raise exception 'ttl_seconds is between 60 and 2592000' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "app_private"."signature_requests" x set "verification" = require_signature_verification.kinds, "verification_ttl" = require_signature_verification.ttl_seconds
    where x."id" = v_req."id"
    returning * into v_req;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "app_private"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "app_private"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function "app_private"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
  v_row "app_private"."signature_proofs"%rowtype;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role issues codes' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = issue_signature_code.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('code' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no one-time code' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (issue_signature_code.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    raise exception 'channel is email or sms' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    raise exception 'pass the SHA-256 hex hash of the code and the address it went to' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    raise exception 'ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "app_private"."signature_proofs" q set "status" = 'superseded'
    where q."request_id" = v_req."id" and q."signer" = issue_signature_code.signer
      and q."kind" = 'code' and q."status" = 'pending';
  insert into "app_private"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "channel", "destination_hash", "code_hash", "expires_at", "max_attempts")
  values (v_req."id", v_req."tenant_id", issue_signature_code.signer, 'code', issue_signature_code.channel,
    encode(extensions.digest(convert_to(lower(trim(issue_signature_code.destination)), 'UTF8'), 'sha256'), 'hex'),
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "app_private"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function "app_private"."signature_code_hash"(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(signature_code_hash.request_id::text || ':' || signature_code_hash.code, 'UTF8')), 'hex') $$;
revoke execute on function "app_private"."signature_code_hash"(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function "app_private"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "app_private"."signature_requests"%rowtype;
  v_row "app_private"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to verify a code' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = verify_signature_code.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer open' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  select * into v_row from "app_private"."signature_proofs" q
    where q."request_id" = v_req."id" and q."signer" = v_me and q."kind" = 'code' and q."status" = 'pending'
    order by q."created_at" desc limit 1
    for update;
  if not found then
    return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."expires_at" < clock_timestamp() then
    update "app_private"."signature_proofs" q set "status" = 'expired' where q."id" = v_row."id";
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."code_hash" is distinct from encode(sha256(convert_to(v_req."id"::text || ':' || verify_signature_code.code, 'UTF8')), 'hex') then
    update "app_private"."signature_proofs" q set "attempts" = q."attempts" + 1,
      "status" = case when q."attempts" + 1 >= q."max_attempts" then 'failed' else q."status" end
      where q."id" = v_row."id"
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row."status" = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row."max_attempts" - v_row."attempts", 0), 'requestStatus', v_req."status");
  end if;
  update "app_private"."signature_proofs" q set "status" = 'verified', "verified_at" = clock_timestamp(), "attempts" = q."attempts" + 1,
    "ip" = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    "user_agent" = left(v_headers ->> 'user-agent', 512)
    where q."id" = v_row."id";
  v_done := "app_private"."complete_signature_request"(v_req."id");
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "app_private"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "app_private"."verify_signature_code"(uuid, text) to authenticated, service_role;

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function "app_private"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
  v_row "app_private"."signature_proofs"%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records an iDIN result' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    raise exception 'result is an object with status success or failed' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = record_signature_idin.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('idin' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no iDIN result' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (record_signature_idin.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  insert into "app_private"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "result", "verified_at")
  values (v_req."id", v_req."tenant_id", record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := "app_private"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "app_private"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function "app_private"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req "app_private"."signature_requests"%rowtype;
  v_row "app_private"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "app_private"."signature_requests" x where x."id" = attach_signature_voicelog.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if attach_signature_voicelog.signer is not null and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role attaches a voicelog for another signer' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('voicelog' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    raise exception 'path is the storage path of the recording, not a URL' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  insert into "app_private"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "path", "ip", "user_agent", "verified_at")
  values (v_req."id", v_req."tenant_id", v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := "app_private"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "app_private"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "app_private"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function "app_private"."expire_signature_requests"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
  v_count integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role expires requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  for v_req in
    select * from "app_private"."signature_requests" x
    where x."status" = 'awaiting_verification' and x."verify_until" < clock_timestamp()
    order by x."verify_until"
    for update skip locked
  loop
    update "app_private"."signature_requests" x set "status" = 'expired', "completed_at" = clock_timestamp()
      where x."id" = v_req."id"
      returning * into v_req;
    update "app_private"."signature_proofs" q set "status" = 'expired'
      where q."request_id" = v_req."id" and q."status" = 'pending';
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "app_private"."expire_signature_requests"() to service_role;

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function "app_private"."list_signature_proofs"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "app_private"."signature_requests"%rowtype;
begin
  select * into v_req from "app_private"."signature_requests" x where x."id" = list_signature_proofs.request_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q."id", 'requestId', q."request_id", 'signer', q."signer", 'kind', q."kind", 'status', q."status", 'channel', q."channel", 'expiresAt', q."expires_at", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'result', q."result", 'path', q."path", 'ip', q."ip", 'verifiedAt', q."verified_at", 'createdAt', q."created_at") order by q."created_at") from "app_private"."signature_proofs" q where q."request_id" = v_req."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "app_private"."list_signature_proofs"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."signature_requests" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"))
  );
create policy bsb_tenant_scope_insert on "app_private"."signature_requests" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."signature_requests" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."signature_requests" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."signatures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."signatures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."signatures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."signatures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."signature_proofs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."signature_proofs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."signature_proofs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."signature_proofs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "signatures_tenant_idx" on "app_private"."signatures" ("tenant_id");

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block-data signatures
-- @bsb-hash sha256:cf342804420302d9273649d75906a117aeb5df8eeaf49354e997fd5f9785958f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block signatures@2 managed
-- @bsb-hash sha256:a1b39619efa52e3b6634f43f23bb3d443a079500ff0dd16959b68786486667d5
-- Simple electronic signatures on a frozen version of a record: drawn, typed or click signatures in parallel or in order, a hash that detects edits after signing, and an approval step a signer can decide.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."signature_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "version_id" uuid not null references "better_supabase"."versions" ("id") on delete restrict,
  "content_hash" text not null,
  "signers" uuid[] not null constraint bsb_signature_requests_signers_check check (cardinality("signers") >= 1 and cardinality("signers") <= 20 and array_position("signers", null) is null),
  "sign_order" text not null default 'parallel' constraint bsb_signature_requests_sign_order_check check ("sign_order" in ('parallel', 'sequential')),
  "status" text not null default 'pending',
  "approval_request_id" uuid,
  "message" text constraint bsb_signature_requests_message_check check ("message" is null or length("message") <= 2000),
  "meaning" text,
  "requested_by" uuid,
  "created_at" timestamptz not null default now(),
  "completed_at" timestamptz
);
-- What signing means (blocks.signatures.options.meanings), such as approved.

-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table "better_supabase"."signature_requests" add column "verification" text[];
alter table "better_supabase"."signature_requests" add column "verification_ttl" integer;
alter table "better_supabase"."signature_requests" add column "verify_until" timestamptz;
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_status"
  check ("status" in ('pending', 'awaiting_verification', 'completed', 'declined', 'cancelled', 'expired'));
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_verification"
  check ("verification" is null or "verification" <@ array['code', 'idin', 'voicelog']::text[]);
create index "signature_requests_subject_idx" on "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id");
create index "signature_requests_version_idx" on "better_supabase"."signature_requests" ("version_id");
create index "signature_requests_created_idx" on "better_supabase"."signature_requests" ("tenant_id", "created_at" desc, "id" desc);
create index "signature_requests_signers_idx" on "better_supabase"."signature_requests" using gin ("signers");
alter table "better_supabase"."signature_requests" enable row level security;
revoke all on "better_supabase"."signature_requests" from public, anon, authenticated;
grant select on "better_supabase"."signature_requests" to authenticated;
grant all on "better_supabase"."signature_requests" to service_role;
create policy bsb_signature_requests_read on "better_supabase"."signature_requests"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"));

create table "better_supabase"."signatures" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "method" text not null constraint bsb_signatures_method_check check ("method" in ('drawn', 'typed', 'click')),
  "typed_name" text constraint bsb_signatures_typed_name_check check ("typed_name" is null or length("typed_name") >= 1 and length("typed_name") <= 200),
  "image_attachment_id" uuid,
  "signed_hash" text not null,
  "ip" text constraint bsb_signatures_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signatures_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "signed_at" timestamptz not null,
  constraint bsb_signatures_check check ("method" <> 'typed' or "typed_name" is not null),
  constraint bsb_signatures_check1 check ("method" <> 'drawn' or "image_attachment_id" is not null),
  unique ("request_id", "signer")
);
-- How signed_hash was computed (sha-256-jcs: over the RFC 8785 evidence),
-- the session's assurance level and methods when the signer signed, and the
-- seal and RFC 3161 timestamp token an app's SignatureSealer adds.
alter table "better_supabase"."signatures" add column "hash_alg" text;
alter table "better_supabase"."signatures" alter column "hash_alg" set not null;
alter table "better_supabase"."signatures" add constraint "bsb_signatures_hash_alg"
  check ("hash_alg" in ('sha-256-jcs', 'sha-256-concat'));
alter table "better_supabase"."signatures" add column "aal" text constraint bsb_signatures_aal_check check ("aal" in ('aal1', 'aal2', 'aal3'));
alter table "better_supabase"."signatures" add column "amr" text[];
alter table "better_supabase"."signatures" add column "seal" text constraint bsb_signatures_seal_check check (length("seal") <= 65536);
alter table "better_supabase"."signatures" add column "timestamp_token" text constraint bsb_signatures_timestamp_token_check check (length("timestamp_token") <= 65536);
alter table "better_supabase"."signatures" add column "sealed_at" timestamptz;
alter table "better_supabase"."signatures" enable row level security;
revoke all on "better_supabase"."signatures" from public, anon, authenticated;
grant select on "better_supabase"."signatures" to authenticated;
grant all on "better_supabase"."signatures" to service_role;
create policy bsb_signatures_read on "better_supabase"."signatures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));
-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
create table "better_supabase"."signature_proofs" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "signer" uuid not null,
  "kind" text not null constraint bsb_signature_proofs_kind_check check ("kind" in ('code', 'idin', 'voicelog')),
  "status" text not null default 'pending' constraint bsb_signature_proofs_status_check check ("status" in ('pending', 'verified', 'failed', 'expired', 'superseded')),
  "channel" text constraint bsb_signature_proofs_channel_check check ("channel" in ('email', 'sms')),
  "destination_hash" text,
  "code_hash" text,
  "expires_at" timestamptz,
  "attempts" integer not null default 0 constraint bsb_signature_proofs_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 5 constraint bsb_signature_proofs_max_attempts_check check ("max_attempts" >= 1 and "max_attempts" <= 20),
  "result" jsonb,
  "path" text constraint bsb_signature_proofs_path_check check ("path" is null or (length("path") <= 1024 and "path" !~ '^[a-z][a-z0-9+.-]*:')),
  "ip" text constraint bsb_signature_proofs_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signature_proofs_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "verified_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_signature_proofs_check check ("kind" <> 'code' or ("channel" is not null and "code_hash" is not null and "expires_at" is not null)),
  constraint bsb_signature_proofs_check1 check ("kind" <> 'voicelog' or "path" is not null)
);
create index "signature_proofs_request_idx" on "better_supabase"."signature_proofs" ("request_id", "kind", "created_at" desc);
create index "signature_proofs_tenant_idx" on "better_supabase"."signature_proofs" ("tenant_id", "created_at" desc);
alter table "better_supabase"."signature_proofs" enable row level security;
revoke all on "better_supabase"."signature_proofs" from public, anon, authenticated;
grant select on "better_supabase"."signature_proofs" to authenticated;
grant all on "better_supabase"."signature_proofs" to service_role;
create policy bsb_signature_proofs_read on "better_supabase"."signature_proofs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));


-- Asks members to sign one version of a record. The version is frozen, so
-- retention and delete_version keep it; without one, the record's columns
-- are snapshotted first. meaning says what signing means, one of
-- blocks.signatures.options.meanings. fields: the extra columns
-- (columns your schema files add) to set.

create or replace function "better_supabase"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_version uuid := create_signature_request.version_id;
  v_hash text;
  v_row "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', create_signature_request.tenant, 'signatures.request'), false) and true)) then
    raise exception 'not allowed to request signatures on this record' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if create_signature_request.meaning is not null and create_signature_request.meaning not in ('authored', 'reviewed', 'approved', 'released', 'acknowledged', 'agreed') then
    raise exception 'meaning must be one of authored, reviewed, approved, released, acknowledged, agreed' using errcode = '22023', hint = 'SIGNATURE_REQUEST_MEANING_UNKNOWN';
  end if;
  if create_signature_request.sign_order not in ('parallel', 'sequential') then
    raise exception 'sign_order must be parallel or sequential' using errcode = '22023', hint = 'SIGNATURE_ORDER_INVALID';
  end if;
  if coalesce(cardinality(create_signature_request.signers), 0) not between 1 and 20
    or array_position(create_signature_request.signers, null) is not null
    or (select count(distinct x) from unnest(create_signature_request.signers) x) <> cardinality(create_signature_request.signers) then
    raise exception 'name between 1 and 20 different signers' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if exists (
    select 1 from unnest(create_signature_request.signers) x
    where not exists (
      select 1 from "better_supabase"."memberships" m
      where m."organization_id" = create_signature_request.tenant and m."user_id" = x
    )
  ) then
    raise exception 'every signer must be a member of the organization' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if create_signature_request.approval_request_id is not null then
    raise exception 'linking an approval request needs the approvals module' using errcode = '22023', hint = 'SIGNATURE_APPROVAL_UNSUPPORTED';
  end if;
  if v_version is null then
    v_version := ("better_supabase"."snapshot_version"(create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id) ->> 'id')::uuid;
  end if;
  select x."content_hash" into v_hash
    from "better_supabase"."versions" x
    where x."id" = v_version
      and x."tenant_id" = create_signature_request.tenant
      and x."subject_type" = create_signature_request.subject_type
      and x."subject_id" = create_signature_request.subject_id;
  if v_hash is null then
    raise exception 'the version isn''t a version of this record' using errcode = '22023', hint = 'SIGNATURE_VERSION_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_request"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version;
    end if;
  end;
  update "better_supabase"."versions" x set "frozen" = true where x."id" = v_version and not x."frozen";
  insert into "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id", "version_id", "content_hash", "signers", "sign_order", "approval_request_id", "message", "meaning", "requested_by")
  values (create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version, v_hash, create_signature_request.signers, create_signature_request.sign_order, create_signature_request.approval_request_id, nullif(trim(create_signature_request.message), ''), create_signature_request.meaning, auth.uid())
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_request"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'versionId', v_row."version_id", 'contentHash', v_row."content_hash", 'signers', to_jsonb(v_row."signers"), 'order', v_row."sign_order", 'status', v_row."status", 'approvalRequestId', v_row."approval_request_id", 'message', v_row."message", 'meaning', v_row."meaning", 'requiredProofs', to_jsonb(v_row."verification"), 'verifyBy', v_row."verify_until", 'requestedBy', v_row."requested_by", 'createdAt', v_row."created_at", 'completedAt', v_row."completed_at");
end;
$$;
revoke execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

-- Recomputes the signed version's hash from its content and each signature's
-- hash, and reports whether the record has a newer version since.
create or replace function "better_supabase"."signature_verification"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_req_hash text;
  v_current text;
  v_latest uuid;
  v_latest_hash text;
  v_items jsonb;
  v_signed boolean;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = signature_verification.request_id;
  if not found then
    return null;
  end if;
  v_req_hash := v_req."content_hash";
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  select x."id", x."content_hash" into v_latest, v_latest_hash
    from "better_supabase"."versions" x
    where x."subject_type" = v_req."subject_type" and x."subject_id" = v_req."subject_id"
    order by x."number" desc
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'signer', g."signer", 'valid', g."signed_hash" = case when g."hash_alg" = 'sha-256-jcs' then encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((g."aal")::text)::text, 'null') || ',' || '"amr":' || case when g."amr" is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(g."amr") with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req_hash)::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((g."image_attachment_id")::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((g."method")::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((g."request_id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((g."signer")::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((g."typed_name")::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex') else encode(extensions.digest(g."request_id"::text || ':' || v_req_hash || ':' || g."signer"::text || ':' || g."method" || ':' || coalesce(g."typed_name", '') || ':' || coalesce(g."image_attachment_id"::text, '') || ':' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'sha256'), 'hex') end) order by g."signed_at"), '[]'::jsonb)
    into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  select coalesce(bool_and((i ->> 'valid')::boolean), true) into v_signed from jsonb_array_elements(v_items) i;
  return jsonb_build_object(
    'valid', v_current is not distinct from v_req_hash and v_signed,
    'contentMatches', v_current is not distinct from v_req_hash,
    'changedSince', v_latest_hash is distinct from v_req_hash,
    'latestVersionId', v_latest,
    'signatures', v_items
  );
end;
$$;
revoke execute on function "better_supabase"."signature_verification"(uuid) from public, anon, authenticated;

-- @bsb-human-only
create or replace function "better_supabase"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_at timestamptz := clock_timestamp();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signatures"%rowtype;
  v_typed text := nullif(trim(sign_signature.typed_name), '');
  v_current text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_count integer;
  v_aal text := nullif(auth.jwt() ->> 'aal', '');
  v_amr text[] := case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then array(
    select coalesce(m.value ->> 'method', m.value #>> '{}') from jsonb_array_elements(auth.jwt() -> 'amr') as m (value)
  ) end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to sign' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if sign_signature.method not in ('drawn', 'typed', 'click') then
    raise exception 'method must be drawn, typed or click' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'typed' and v_typed is null then
    raise exception 'a typed signature needs the typed name' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'drawn' and sign_signature.image_attachment_id is null then
    raise exception 'a drawn signature needs its image attachment' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = sign_signature.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id" and g."signer" = v_me) then
    raise exception 'you already signed this request' using errcode = '23505', hint = 'SIGNATURE_ALREADY_SIGNED';
  end if;
  select count(*) into v_count from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  if v_req."sign_order" = 'sequential' and array_position(v_req."signers", v_me) <> v_count + 1 then
    raise exception 'an earlier signer hasn''t signed yet' using errcode = '55000', hint = 'SIGNATURE_OUT_OF_ORDER';
  end if;
  if sign_signature.method = 'drawn' then
    raise exception 'a drawn signature needs the attachments module for its image' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  if v_current is distinct from v_req."content_hash" then
    raise exception 'the version to sign changed after the request was made' using errcode = '55000', hint = 'SIGNATURE_CONTENT_CHANGED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_sign"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using v_req."id", v_me, sign_signature.method;
    end if;
  end;
  insert into "better_supabase"."signatures" ("request_id", "tenant_id", "signer", "method", "typed_name", "image_attachment_id", "signed_hash", "hash_alg", "aal", "amr", "ip", "user_agent", "signed_at")
  values (v_req."id", v_req."tenant_id", v_me, sign_signature.method, v_typed, sign_signature.image_attachment_id,
    encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((v_aal)::text)::text, 'null') || ',' || '"amr":' || case when v_amr is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(v_amr) with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req."content_hash")::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((sign_signature.image_attachment_id)::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((sign_signature.method)::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((v_req."id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(v_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((v_me)::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((v_typed)::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex'),
    'sha-256-jcs', v_aal, v_amr,
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512),
    v_at)
  returning * into v_row;
  null;
  if v_count + 1 >= cardinality(v_req."signers") then
    if coalesce(cardinality(v_req."verification"), 0) > 0 then
      update "better_supabase"."signature_requests" x set "status" = 'awaiting_verification',
        "verify_until" = v_at + make_interval(secs => coalesce(v_req."verification_ttl", 86400))
        where x."id" = v_req."id"
        returning * into v_req;
      null;
      perform "better_supabase"."complete_signature_request"(v_req."id");
      select * into v_req from "better_supabase"."signature_requests" x where x."id" = v_req."id";
    else
      update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = v_at
      where x."id" = v_req."id"
      returning * into v_req;
    null;
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_sign"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_row."id", v_req."status";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at") || jsonb_build_object('requestStatus', v_req."status");
end;
$$;
revoke execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

-- Stores the seal and RFC 3161 timestamp token an app's SignatureSealer made
-- over the signature's hash, once: the signer or the service role, and only
-- while the signature has none.
-- @bsb-human-only
create or replace function "better_supabase"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."signatures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if seal_signature.seal is null and seal_signature.timestamp_token is null then
    raise exception 'pass a seal, a timestamp token or both' using errcode = '22023', hint = 'SIGNATURE_SEAL_EMPTY';
  end if;
  update "better_supabase"."signatures" g set
    "seal" = seal_signature.seal,
    "timestamp_token" = seal_signature.timestamp_token,
    "sealed_at" = clock_timestamp()
  where g."id" = seal_signature.signature_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or g."signer" = auth.uid())
    and g."seal" is null and g."timestamp_token" is null
  returning * into v_row;
  if not found then
    raise exception 'no unsealed signature of yours has this id' using errcode = 'P0002', hint = 'SIGNATURE_SEAL_REFUSED';
  end if;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at");
end;
$$;
revoke execute on function "better_supabase"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seal_signature"(uuid, text, text) to authenticated, service_role;

-- A signer refuses; the request closes for everyone.
-- @bsb-human-only
create or replace function "better_supabase"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = decline_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'declined', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "better_supabase"."decline_signature_request"(uuid, text) to authenticated, service_role;

-- The requester, or a holder of the manage permission, withdraws a request that
-- waits for a signature or for a proof of consent.
create or replace function "better_supabase"."cancel_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = cancel_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to cancel this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'cancelled', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_signature_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_items jsonb;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = get_signature_request.request_id;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'requestId', g."request_id", 'signer', g."signer", 'method', g."method", 'typedName', g."typed_name", 'imageAttachmentId', g."image_attachment_id", 'signedHash', g."signed_hash", 'hashAlg', g."hash_alg", 'aal', g."aal", 'amr', to_jsonb(g."amr"), 'seal', g."seal", 'timestampToken', g."timestamp_token", 'sealedAt', g."sealed_at", 'ip', g."ip", 'userAgent', g."user_agent", 'signedAt', g."signed_at") order by g."signed_at"), '[]'::jsonb) into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at") || jsonb_build_object('signatures', v_items, 'verification', "better_supabase"."signature_verification"(v_req."id"));
end;
$$;
revoke execute on function "better_supabase"."get_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_signature_request"(uuid) to authenticated, service_role;

-- A record's requests, or with mine the requests the caller is asked to sign,
-- newest first. before and before_id (the last request's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_signature_requests.mine or coalesce(better_supabase.can('tenant', list_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'versionId', q."version_id", 'contentHash', q."content_hash", 'signers', to_jsonb(q."signers"), 'order', q."sign_order", 'status', q."status", 'approvalRequestId', q."approval_request_id", 'message', q."message", 'meaning', q."meaning", 'requiredProofs', to_jsonb(q."verification"), 'verifyBy', q."verify_until", 'requestedBy', q."requested_by", 'createdAt', q."created_at", 'completedAt', q."completed_at") order by q."created_at" desc, q."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."signature_requests" x
    where x."tenant_id" = list_signature_requests.tenant
      and (list_signature_requests.subject_type is null or x."subject_type" = list_signature_requests.subject_type)
      and (list_signature_requests.subject_id is null or x."subject_id" = list_signature_requests.subject_id)
      and (list_signature_requests.status is null or x."status" = list_signature_requests.status)
      and (list_signature_requests.before is null or (x."created_at", x."id") < (list_signature_requests.before, coalesce(list_signature_requests.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (not list_signature_requests.mine or auth.uid() = any (x."signers"))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_signature_requests.page_size, 50), 1), 200)
  ) q;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

-- A keyset page of signature requests, newest first (ADR 1077). filters is
-- { status, subjectType, subjectId (each a value or a list), mine, search,
-- sort (createdAt, completedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. A caller sees the requests they are asked to sign
-- and the ones they can read.
create or replace function "better_supabase"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_signature_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or coalesce(better_supabase.can('tenant', page_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'SIGNATURE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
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
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'completedAt') then
    raise exception 'sort is one of createdAt, completedAt' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (coalesce(x."completed_at", timestamptz '-infinity'), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."completed_at", timestamptz '-infinity') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          coalesce(x."completed_at", timestamptz '-infinity') <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."completed_at", timestamptz '-infinity') < (v_after ->> 0)::timestamptz)
            or (coalesce(x."completed_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."completed_at", timestamptz '-infinity') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function "better_supabase"."signature_proofs_met"(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from "better_supabase"."signature_requests" x
    cross join unnest(x."signers") as s (signer)
    cross join unnest(coalesce(x."verification", array[]::text[])) as k (kind)
    where x."id" = signature_proofs_met.request_id
      and not exists (
        select 1 from "better_supabase"."signature_proofs" q
        where q."request_id" = x."id" and q."signer" = s.signer
          and q."kind" = k.kind and q."status" = 'verified'
      )
  );
$$;
revoke execute on function "better_supabase"."signature_proofs_met"(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function "better_supabase"."complete_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;

begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = complete_signature_request.request_id for update;
  if not found or v_req."status" <> 'awaiting_verification' then
    return null;
  end if;
  if v_req."verify_until" is not null and v_req."verify_until" < clock_timestamp() then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  if not "better_supabase"."signature_proofs_met"(v_req."id") then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = clock_timestamp()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."complete_signature_request"(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function "better_supabase"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = require_signature_verification.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to ask for proofs on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' or exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id") then
    raise exception 'proofs can be asked only of a pending request nobody signed yet' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array['code', 'idin', 'voicelog']::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    raise exception 'kinds is a list of different values from code, idin, voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    raise exception 'ttl_seconds is between 60 and 2592000' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_requests" x set "verification" = require_signature_verification.kinds, "verification_ttl" = require_signature_verification.ttl_seconds
    where x."id" = v_req."id"
    returning * into v_req;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function "better_supabase"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role issues codes' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = issue_signature_code.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('code' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no one-time code' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (issue_signature_code.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    raise exception 'channel is email or sms' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    raise exception 'pass the SHA-256 hex hash of the code and the address it went to' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    raise exception 'ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'superseded'
    where q."request_id" = v_req."id" and q."signer" = issue_signature_code.signer
      and q."kind" = 'code' and q."status" = 'pending';
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "channel", "destination_hash", "code_hash", "expires_at", "max_attempts")
  values (v_req."id", v_req."tenant_id", issue_signature_code.signer, 'code', issue_signature_code.channel,
    encode(extensions.digest(convert_to(lower(trim(issue_signature_code.destination)), 'UTF8'), 'sha256'), 'hex'),
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function "better_supabase"."signature_code_hash"(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(signature_code_hash.request_id::text || ':' || signature_code_hash.code, 'UTF8')), 'hex') $$;
revoke execute on function "better_supabase"."signature_code_hash"(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function "better_supabase"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to verify a code' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = verify_signature_code.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer open' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  select * into v_row from "better_supabase"."signature_proofs" q
    where q."request_id" = v_req."id" and q."signer" = v_me and q."kind" = 'code' and q."status" = 'pending'
    order by q."created_at" desc limit 1
    for update;
  if not found then
    return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."expires_at" < clock_timestamp() then
    update "better_supabase"."signature_proofs" q set "status" = 'expired' where q."id" = v_row."id";
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."code_hash" is distinct from encode(sha256(convert_to(v_req."id"::text || ':' || verify_signature_code.code, 'UTF8')), 'hex') then
    update "better_supabase"."signature_proofs" q set "attempts" = q."attempts" + 1,
      "status" = case when q."attempts" + 1 >= q."max_attempts" then 'failed' else q."status" end
      where q."id" = v_row."id"
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row."status" = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row."max_attempts" - v_row."attempts", 0), 'requestStatus', v_req."status");
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'verified', "verified_at" = clock_timestamp(), "attempts" = q."attempts" + 1,
    "ip" = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    "user_agent" = left(v_headers ->> 'user-agent', 512)
    where q."id" = v_row."id";
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "better_supabase"."verify_signature_code"(uuid, text) to authenticated, service_role;

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function "better_supabase"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records an iDIN result' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    raise exception 'result is an object with status success or failed' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = record_signature_idin.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('idin' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no iDIN result' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (record_signature_idin.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "result", "verified_at")
  values (v_req."id", v_req."tenant_id", record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function "better_supabase"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = attach_signature_voicelog.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if attach_signature_voicelog.signer is not null and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role attaches a voicelog for another signer' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('voicelog' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    raise exception 'path is the storage path of the recording, not a URL' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "path", "ip", "user_agent", "verified_at")
  values (v_req."id", v_req."tenant_id", v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function "better_supabase"."expire_signature_requests"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_count integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role expires requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  for v_req in
    select * from "better_supabase"."signature_requests" x
    where x."status" = 'awaiting_verification' and x."verify_until" < clock_timestamp()
    order by x."verify_until"
    for update skip locked
  loop
    update "better_supabase"."signature_requests" x set "status" = 'expired', "completed_at" = clock_timestamp()
      where x."id" = v_req."id"
      returning * into v_req;
    update "better_supabase"."signature_proofs" q set "status" = 'expired'
      where q."request_id" = v_req."id" and q."status" = 'pending';
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_signature_requests"() to service_role;

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function "better_supabase"."list_signature_proofs"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = list_signature_proofs.request_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q."id", 'requestId', q."request_id", 'signer', q."signer", 'kind', q."kind", 'status', q."status", 'channel', q."channel", 'expiresAt', q."expires_at", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'result', q."result", 'path', q."path", 'ip', q."ip", 'verifiedAt', q."verified_at", 'createdAt', q."created_at") order by q."created_at") from "better_supabase"."signature_proofs" q where q."request_id" = v_req."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_proofs"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."signature_requests" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_requests" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_requests" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_requests" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signatures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signatures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signatures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signatures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signature_proofs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_proofs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_proofs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_proofs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "signatures_tenant_idx" on "better_supabase"."signatures" ("tenant_id");

-- blocks.signatures.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_signature_request"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "api"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

create or replace function "api"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."sign_signature"($1, $2, $3, $4) $$;
revoke execute on function "api"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "api"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

create or replace function "api"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."seal_signature"($1, $2, $3) $$;
revoke execute on function "api"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "api"."seal_signature"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."decline_signature_request"($1, $2) $$;
revoke execute on function "api"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "api"."decline_signature_request"(uuid, text) to authenticated, service_role;

create or replace function "api"."cancel_signature_request"(request_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_signature_request"($1) $$;
revoke execute on function "api"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "api"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "api"."get_signature_request"(request_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_signature_request"($1) $$;
revoke execute on function "api"."get_signature_request"(uuid) from public, anon;
grant execute on function "api"."get_signature_request"(uuid) to authenticated, service_role;

create or replace function "api"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_signature_requests"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "api"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

create or replace function "api"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_signature_requests"($1, $2) $$;
revoke execute on function "api"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."require_signature_verification"($1, $2, $3) $$;
revoke execute on function "api"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "api"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

create or replace function "api"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."issue_signature_code"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "api"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

create or replace function "api"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."verify_signature_code"($1, $2) $$;
revoke execute on function "api"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "api"."verify_signature_code"(uuid, text) to authenticated, service_role;

create or replace function "api"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_signature_idin"($1, $2, $3) $$;
revoke execute on function "api"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

create or replace function "api"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."attach_signature_voicelog"($1, $2, $3) $$;
revoke execute on function "api"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "api"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

create or replace function "api"."expire_signature_requests"()
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."expire_signature_requests"() $$;
revoke execute on function "api"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "api"."expire_signature_requests"() to service_role;

create or replace function "api"."list_signature_proofs"(request_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_signature_proofs"($1) $$;
revoke execute on function "api"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "api"."list_signature_proofs"(uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block-data signatures
-- @bsb-hash sha256:cf342804420302d9273649d75906a117aeb5df8eeaf49354e997fd5f9785958f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block signatures@2 managed
-- @bsb-hash sha256:aaa9fd54428eab78e593725a2ac4c430902c380d2f825aa4eb4d76f3b3f2bd6f
-- Simple electronic signatures on a frozen version of a record: drawn, typed or click signatures in parallel or in order, a hash that detects edits after signing, and an approval step a signer can decide.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- better_supabase.signature_requests is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."signature_requests" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."signature_requests" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."signature_requests" add column if not exists "subject_type" text;
alter table "better_supabase"."signature_requests" add column if not exists "subject_id" text;
alter table "better_supabase"."signature_requests" add column if not exists "version_id" uuid references "better_supabase"."versions" ("id") on delete restrict;
alter table "better_supabase"."signature_requests" add column if not exists "content_hash" text;
alter table "better_supabase"."signature_requests" add column if not exists "signers" uuid[] constraint bsb_signature_requests_signers_check check (cardinality("signers") >= 1 and cardinality("signers") <= 20 and array_position("signers", null) is null);
alter table "better_supabase"."signature_requests" add column if not exists "sign_order" text not null default 'parallel' constraint bsb_signature_requests_sign_order_check check ("sign_order" in ('parallel', 'sequential'));
alter table "better_supabase"."signature_requests" add column if not exists "status" text not null default 'pending';
alter table "better_supabase"."signature_requests" add column if not exists "approval_request_id" uuid;
alter table "better_supabase"."signature_requests" add column if not exists "message" text constraint bsb_signature_requests_message_check check ("message" is null or length("message") <= 2000);
alter table "better_supabase"."signature_requests" add column if not exists "meaning" text;
alter table "better_supabase"."signature_requests" add column if not exists "requested_by" uuid;
alter table "better_supabase"."signature_requests" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."signature_requests" add column if not exists "completed_at" timestamptz;
create index if not exists "signature_requests_id_idx" on "better_supabase"."signature_requests" ("id");
-- What signing means (blocks.signatures.options.meanings), such as approved.
alter table "better_supabase"."signature_requests" add column if not exists "meaning" text;
-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table "better_supabase"."signature_requests" add column if not exists "verification" text[];
alter table "better_supabase"."signature_requests" add column if not exists "verification_ttl" integer;
alter table "better_supabase"."signature_requests" add column if not exists "verify_until" timestamptz;
create index if not exists "signature_requests_subject_idx" on "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id");
create index if not exists "signature_requests_version_idx" on "better_supabase"."signature_requests" ("version_id");
create index if not exists "signature_requests_created_idx" on "better_supabase"."signature_requests" ("tenant_id", "created_at" desc, "id" desc);
create index if not exists "signature_requests_signers_idx" on "better_supabase"."signature_requests" using gin ("signers");
alter table "better_supabase"."signature_requests" enable row level security;
grant select on "better_supabase"."signature_requests" to authenticated;
grant all on "better_supabase"."signature_requests" to service_role;
create policy bsb_signature_requests_select on "better_supabase"."signature_requests"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"));

-- better_supabase.signatures is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."signatures" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."signatures" add column if not exists "request_id" uuid references "better_supabase"."signature_requests" ("id") on delete cascade;
alter table "better_supabase"."signatures" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."signatures" add column if not exists "signer" uuid;
alter table "better_supabase"."signatures" add column if not exists "method" text constraint bsb_signatures_method_check check ("method" in ('drawn', 'typed', 'click'));
alter table "better_supabase"."signatures" add column if not exists "typed_name" text constraint bsb_signatures_typed_name_check check ("typed_name" is null or length("typed_name") >= 1 and length("typed_name") <= 200);
alter table "better_supabase"."signatures" add column if not exists "image_attachment_id" uuid;
alter table "better_supabase"."signatures" add column if not exists "signed_hash" text;
alter table "better_supabase"."signatures" add column if not exists "ip" text constraint bsb_signatures_ip_check check ("ip" is null or length("ip") <= 64);
alter table "better_supabase"."signatures" add column if not exists "user_agent" text constraint bsb_signatures_user_agent_check check ("user_agent" is null or length("user_agent") <= 512);
alter table "better_supabase"."signatures" add column if not exists "signed_at" timestamptz;
create index if not exists "signatures_id_idx" on "better_supabase"."signatures" ("id");
create index if not exists "signatures_request_id_idx" on "better_supabase"."signatures" ("request_id");
-- How signed_hash was computed (sha-256-jcs: over the RFC 8785 evidence),
-- the session's assurance level and methods when the signer signed, and the
-- seal and RFC 3161 timestamp token an app's SignatureSealer adds.
alter table "better_supabase"."signatures" add column if not exists "hash_alg" text;
alter table "better_supabase"."signatures" add column if not exists "aal" text constraint bsb_signatures_aal_check check ("aal" in ('aal1', 'aal2', 'aal3'));
alter table "better_supabase"."signatures" add column if not exists "amr" text[];
alter table "better_supabase"."signatures" add column if not exists "seal" text constraint bsb_signatures_seal_check check (length("seal") <= 65536);
alter table "better_supabase"."signatures" add column if not exists "timestamp_token" text constraint bsb_signatures_timestamp_token_check check (length("timestamp_token") <= 65536);
alter table "better_supabase"."signatures" add column if not exists "sealed_at" timestamptz;
alter table "better_supabase"."signatures" enable row level security;
grant select on "better_supabase"."signatures" to authenticated;
grant all on "better_supabase"."signatures" to service_role;
create policy bsb_signatures_select on "better_supabase"."signatures"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));
-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
-- better_supabase.signature_proofs is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."signature_proofs" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."signature_proofs" add column if not exists "request_id" uuid references "better_supabase"."signature_requests" ("id") on delete cascade;
alter table "better_supabase"."signature_proofs" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."signature_proofs" add column if not exists "signer" uuid;
alter table "better_supabase"."signature_proofs" add column if not exists "kind" text constraint bsb_signature_proofs_kind_check check ("kind" in ('code', 'idin', 'voicelog'));
alter table "better_supabase"."signature_proofs" add column if not exists "status" text not null default 'pending' constraint bsb_signature_proofs_status_check check ("status" in ('pending', 'verified', 'failed', 'expired', 'superseded'));
alter table "better_supabase"."signature_proofs" add column if not exists "channel" text constraint bsb_signature_proofs_channel_check check ("channel" in ('email', 'sms'));
alter table "better_supabase"."signature_proofs" add column if not exists "destination_hash" text;
alter table "better_supabase"."signature_proofs" add column if not exists "code_hash" text;
alter table "better_supabase"."signature_proofs" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."signature_proofs" add column if not exists "attempts" integer not null default 0 constraint bsb_signature_proofs_attempts_check check ("attempts" >= 0);
alter table "better_supabase"."signature_proofs" add column if not exists "max_attempts" integer not null default 5 constraint bsb_signature_proofs_max_attempts_check check ("max_attempts" >= 1 and "max_attempts" <= 20);
alter table "better_supabase"."signature_proofs" add column if not exists "result" jsonb;
alter table "better_supabase"."signature_proofs" add column if not exists "path" text constraint bsb_signature_proofs_path_check check ("path" is null or (length("path") <= 1024 and "path" !~ '^[a-z][a-z0-9+.-]*:'));
alter table "better_supabase"."signature_proofs" add column if not exists "ip" text constraint bsb_signature_proofs_ip_check check ("ip" is null or length("ip") <= 64);
alter table "better_supabase"."signature_proofs" add column if not exists "user_agent" text constraint bsb_signature_proofs_user_agent_check check ("user_agent" is null or length("user_agent") <= 512);
alter table "better_supabase"."signature_proofs" add column if not exists "verified_at" timestamptz;
alter table "better_supabase"."signature_proofs" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "signature_proofs_id_idx" on "better_supabase"."signature_proofs" ("id");
create index if not exists "signature_proofs_request_idx" on "better_supabase"."signature_proofs" ("request_id", "kind", "created_at" desc);
create index if not exists "signature_proofs_tenant_idx" on "better_supabase"."signature_proofs" ("tenant_id", "created_at" desc);
alter table "better_supabase"."signature_proofs" enable row level security;
grant select on "better_supabase"."signature_proofs" to authenticated;
grant all on "better_supabase"."signature_proofs" to service_role;
create policy bsb_signature_proofs_select on "better_supabase"."signature_proofs"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));


-- Asks members to sign one version of a record. The version is frozen, so
-- retention and delete_version keep it; without one, the record's columns
-- are snapshotted first. meaning says what signing means, one of
-- blocks.signatures.options.meanings. fields: the extra columns
-- (columns your schema files add) to set.

create or replace function "better_supabase"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_version uuid := create_signature_request.version_id;
  v_hash text;
  v_row "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', create_signature_request.tenant, 'signatures.request'), false) and true)) then
    raise exception 'not allowed to request signatures on this record' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if create_signature_request.meaning is not null and create_signature_request.meaning not in ('authored', 'reviewed', 'approved', 'released', 'acknowledged', 'agreed') then
    raise exception 'meaning must be one of authored, reviewed, approved, released, acknowledged, agreed' using errcode = '22023', hint = 'SIGNATURE_REQUEST_MEANING_UNKNOWN';
  end if;
  if create_signature_request.sign_order not in ('parallel', 'sequential') then
    raise exception 'sign_order must be parallel or sequential' using errcode = '22023', hint = 'SIGNATURE_ORDER_INVALID';
  end if;
  if coalesce(cardinality(create_signature_request.signers), 0) not between 1 and 20
    or array_position(create_signature_request.signers, null) is not null
    or (select count(distinct x) from unnest(create_signature_request.signers) x) <> cardinality(create_signature_request.signers) then
    raise exception 'name between 1 and 20 different signers' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if exists (
    select 1 from unnest(create_signature_request.signers) x
    where not exists (
      select 1 from "better_supabase"."memberships" m
      where m."organization_id" = create_signature_request.tenant and m."user_id" = x
    )
  ) then
    raise exception 'every signer must be a member of the organization' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if create_signature_request.approval_request_id is not null then
    raise exception 'linking an approval request needs the approvals module' using errcode = '22023', hint = 'SIGNATURE_APPROVAL_UNSUPPORTED';
  end if;
  if v_version is null then
    v_version := ("better_supabase"."snapshot_version"(create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id) ->> 'id')::uuid;
  end if;
  select x."content_hash" into v_hash
    from "better_supabase"."versions" x
    where x."id" = v_version
      and x."tenant_id" = create_signature_request.tenant
      and x."subject_type" = create_signature_request.subject_type
      and x."subject_id" = create_signature_request.subject_id;
  if v_hash is null then
    raise exception 'the version isn''t a version of this record' using errcode = '22023', hint = 'SIGNATURE_VERSION_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_request"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version;
    end if;
  end;
  update "better_supabase"."versions" x set "frozen" = true where x."id" = v_version and not x."frozen";
  insert into "better_supabase"."signature_requests" ("tenant_id", "subject_type", "subject_id", "version_id", "content_hash", "signers", "sign_order", "approval_request_id", "message", "meaning", "requested_by")
  values (create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version, v_hash, create_signature_request.signers, create_signature_request.sign_order, create_signature_request.approval_request_id, nullif(trim(create_signature_request.message), ''), create_signature_request.meaning, auth.uid())
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_request"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'versionId', v_row."version_id", 'contentHash', v_row."content_hash", 'signers', to_jsonb(v_row."signers"), 'order', v_row."sign_order", 'status', v_row."status", 'approvalRequestId', v_row."approval_request_id", 'message', v_row."message", 'meaning', v_row."meaning", 'requiredProofs', to_jsonb(v_row."verification"), 'verifyBy', v_row."verify_until", 'requestedBy', v_row."requested_by", 'createdAt', v_row."created_at", 'completedAt', v_row."completed_at");
end;
$$;
revoke execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

-- Recomputes the signed version's hash from its content and each signature's
-- hash, and reports whether the record has a newer version since.
create or replace function "better_supabase"."signature_verification"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_req_hash text;
  v_current text;
  v_latest uuid;
  v_latest_hash text;
  v_items jsonb;
  v_signed boolean;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = signature_verification.request_id;
  if not found then
    return null;
  end if;
  v_req_hash := v_req."content_hash";
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  select x."id", x."content_hash" into v_latest, v_latest_hash
    from "better_supabase"."versions" x
    where x."subject_type" = v_req."subject_type" and x."subject_id" = v_req."subject_id"
    order by x."number" desc
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'signer', g."signer", 'valid', g."signed_hash" = case when g."hash_alg" = 'sha-256-jcs' then encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((g."aal")::text)::text, 'null') || ',' || '"amr":' || case when g."amr" is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(g."amr") with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req_hash)::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((g."image_attachment_id")::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((g."method")::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((g."request_id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((g."signer")::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((g."typed_name")::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex') else encode(extensions.digest(g."request_id"::text || ':' || v_req_hash || ':' || g."signer"::text || ':' || g."method" || ':' || coalesce(g."typed_name", '') || ':' || coalesce(g."image_attachment_id"::text, '') || ':' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'sha256'), 'hex') end) order by g."signed_at"), '[]'::jsonb)
    into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  select coalesce(bool_and((i ->> 'valid')::boolean), true) into v_signed from jsonb_array_elements(v_items) i;
  return jsonb_build_object(
    'valid', v_current is not distinct from v_req_hash and v_signed,
    'contentMatches', v_current is not distinct from v_req_hash,
    'changedSince', v_latest_hash is distinct from v_req_hash,
    'latestVersionId', v_latest,
    'signatures', v_items
  );
end;
$$;
revoke execute on function "better_supabase"."signature_verification"(uuid) from public, anon, authenticated;

-- @bsb-human-only
create or replace function "better_supabase"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_at timestamptz := clock_timestamp();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signatures"%rowtype;
  v_typed text := nullif(trim(sign_signature.typed_name), '');
  v_current text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_count integer;
  v_aal text := nullif(auth.jwt() ->> 'aal', '');
  v_amr text[] := case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then array(
    select coalesce(m.value ->> 'method', m.value #>> '{}') from jsonb_array_elements(auth.jwt() -> 'amr') as m (value)
  ) end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to sign' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if sign_signature.method not in ('drawn', 'typed', 'click') then
    raise exception 'method must be drawn, typed or click' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'typed' and v_typed is null then
    raise exception 'a typed signature needs the typed name' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'drawn' and sign_signature.image_attachment_id is null then
    raise exception 'a drawn signature needs its image attachment' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = sign_signature.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id" and g."signer" = v_me) then
    raise exception 'you already signed this request' using errcode = '23505', hint = 'SIGNATURE_ALREADY_SIGNED';
  end if;
  select count(*) into v_count from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  if v_req."sign_order" = 'sequential' and array_position(v_req."signers", v_me) <> v_count + 1 then
    raise exception 'an earlier signer hasn''t signed yet' using errcode = '55000', hint = 'SIGNATURE_OUT_OF_ORDER';
  end if;
  if sign_signature.method = 'drawn' then
    raise exception 'a drawn signature needs the attachments module for its image' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  if v_current is distinct from v_req."content_hash" then
    raise exception 'the version to sign changed after the request was made' using errcode = '55000', hint = 'SIGNATURE_CONTENT_CHANGED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_sign"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using v_req."id", v_me, sign_signature.method;
    end if;
  end;
  insert into "better_supabase"."signatures" ("request_id", "tenant_id", "signer", "method", "typed_name", "image_attachment_id", "signed_hash", "hash_alg", "aal", "amr", "ip", "user_agent", "signed_at")
  values (v_req."id", v_req."tenant_id", v_me, sign_signature.method, v_typed, sign_signature.image_attachment_id,
    encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((v_aal)::text)::text, 'null') || ',' || '"amr":' || case when v_amr is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(v_amr) with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req."content_hash")::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((sign_signature.image_attachment_id)::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((sign_signature.method)::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((v_req."id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(v_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((v_me)::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((v_typed)::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex'),
    'sha-256-jcs', v_aal, v_amr,
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512),
    v_at)
  returning * into v_row;
  null;
  if v_count + 1 >= cardinality(v_req."signers") then
    if coalesce(cardinality(v_req."verification"), 0) > 0 then
      update "better_supabase"."signature_requests" x set "status" = 'awaiting_verification',
        "verify_until" = v_at + make_interval(secs => coalesce(v_req."verification_ttl", 86400))
        where x."id" = v_req."id"
        returning * into v_req;
      null;
      perform "better_supabase"."complete_signature_request"(v_req."id");
      select * into v_req from "better_supabase"."signature_requests" x where x."id" = v_req."id";
    else
      update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = v_at
      where x."id" = v_req."id"
      returning * into v_req;
    null;
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_sign"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_row."id", v_req."status";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at") || jsonb_build_object('requestStatus', v_req."status");
end;
$$;
revoke execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

-- Stores the seal and RFC 3161 timestamp token an app's SignatureSealer made
-- over the signature's hash, once: the signer or the service role, and only
-- while the signature has none.
-- @bsb-human-only
create or replace function "better_supabase"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."signatures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if seal_signature.seal is null and seal_signature.timestamp_token is null then
    raise exception 'pass a seal, a timestamp token or both' using errcode = '22023', hint = 'SIGNATURE_SEAL_EMPTY';
  end if;
  update "better_supabase"."signatures" g set
    "seal" = seal_signature.seal,
    "timestamp_token" = seal_signature.timestamp_token,
    "sealed_at" = clock_timestamp()
  where g."id" = seal_signature.signature_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or g."signer" = auth.uid())
    and g."seal" is null and g."timestamp_token" is null
  returning * into v_row;
  if not found then
    raise exception 'no unsealed signature of yours has this id' using errcode = 'P0002', hint = 'SIGNATURE_SEAL_REFUSED';
  end if;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at");
end;
$$;
revoke execute on function "better_supabase"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seal_signature"(uuid, text, text) to authenticated, service_role;

-- A signer refuses; the request closes for everyone.
-- @bsb-human-only
create or replace function "better_supabase"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = decline_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'declined', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "better_supabase"."decline_signature_request"(uuid, text) to authenticated, service_role;

-- The requester, or a holder of the manage permission, withdraws a request that
-- waits for a signature or for a proof of consent.
create or replace function "better_supabase"."cancel_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = cancel_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to cancel this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'cancelled', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_signature_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_items jsonb;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = get_signature_request.request_id;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'requestId', g."request_id", 'signer', g."signer", 'method', g."method", 'typedName', g."typed_name", 'imageAttachmentId', g."image_attachment_id", 'signedHash', g."signed_hash", 'hashAlg', g."hash_alg", 'aal', g."aal", 'amr', to_jsonb(g."amr"), 'seal', g."seal", 'timestampToken', g."timestamp_token", 'sealedAt', g."sealed_at", 'ip', g."ip", 'userAgent', g."user_agent", 'signedAt', g."signed_at") order by g."signed_at"), '[]'::jsonb) into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at") || jsonb_build_object('signatures', v_items, 'verification', "better_supabase"."signature_verification"(v_req."id"));
end;
$$;
revoke execute on function "better_supabase"."get_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_signature_request"(uuid) to authenticated, service_role;

-- A record's requests, or with mine the requests the caller is asked to sign,
-- newest first. before and before_id (the last request's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_signature_requests.mine or coalesce(better_supabase.can('tenant', list_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'versionId', q."version_id", 'contentHash', q."content_hash", 'signers', to_jsonb(q."signers"), 'order', q."sign_order", 'status', q."status", 'approvalRequestId', q."approval_request_id", 'message', q."message", 'meaning', q."meaning", 'requiredProofs', to_jsonb(q."verification"), 'verifyBy', q."verify_until", 'requestedBy', q."requested_by", 'createdAt', q."created_at", 'completedAt', q."completed_at") order by q."created_at" desc, q."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."signature_requests" x
    where x."tenant_id" = list_signature_requests.tenant
      and (list_signature_requests.subject_type is null or x."subject_type" = list_signature_requests.subject_type)
      and (list_signature_requests.subject_id is null or x."subject_id" = list_signature_requests.subject_id)
      and (list_signature_requests.status is null or x."status" = list_signature_requests.status)
      and (list_signature_requests.before is null or (x."created_at", x."id") < (list_signature_requests.before, coalesce(list_signature_requests.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (not list_signature_requests.mine or auth.uid() = any (x."signers"))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_signature_requests.page_size, 50), 1), 200)
  ) q;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

-- A keyset page of signature requests, newest first (ADR 1077). filters is
-- { status, subjectType, subjectId (each a value or a list), mine, search,
-- sort (createdAt, completedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. A caller sees the requests they are asked to sign
-- and the ones they can read.
create or replace function "better_supabase"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_signature_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or coalesce(better_supabase.can('tenant', page_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'SIGNATURE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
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
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'completedAt') then
    raise exception 'sort is one of createdAt, completedAt' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (coalesce(x."completed_at", timestamptz '-infinity'), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."completed_at", timestamptz '-infinity') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          coalesce(x."completed_at", timestamptz '-infinity') <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."completed_at", timestamptz '-infinity') < (v_after ->> 0)::timestamptz)
            or (coalesce(x."completed_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."completed_at", timestamptz '-infinity') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."signature_requests" x
      where x."tenant_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."tenant_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function "better_supabase"."signature_proofs_met"(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from "better_supabase"."signature_requests" x
    cross join unnest(x."signers") as s (signer)
    cross join unnest(coalesce(x."verification", array[]::text[])) as k (kind)
    where x."id" = signature_proofs_met.request_id
      and not exists (
        select 1 from "better_supabase"."signature_proofs" q
        where q."request_id" = x."id" and q."signer" = s.signer
          and q."kind" = k.kind and q."status" = 'verified'
      )
  );
$$;
revoke execute on function "better_supabase"."signature_proofs_met"(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function "better_supabase"."complete_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;

begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = complete_signature_request.request_id for update;
  if not found or v_req."status" <> 'awaiting_verification' then
    return null;
  end if;
  if v_req."verify_until" is not null and v_req."verify_until" < clock_timestamp() then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  if not "better_supabase"."signature_proofs_met"(v_req."id") then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = clock_timestamp()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."complete_signature_request"(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function "better_supabase"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = require_signature_verification.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to ask for proofs on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' or exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id") then
    raise exception 'proofs can be asked only of a pending request nobody signed yet' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array['code', 'idin', 'voicelog']::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    raise exception 'kinds is a list of different values from code, idin, voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    raise exception 'ttl_seconds is between 60 and 2592000' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_requests" x set "verification" = require_signature_verification.kinds, "verification_ttl" = require_signature_verification.ttl_seconds
    where x."id" = v_req."id"
    returning * into v_req;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."tenant_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function "better_supabase"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role issues codes' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = issue_signature_code.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('code' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no one-time code' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (issue_signature_code.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    raise exception 'channel is email or sms' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    raise exception 'pass the SHA-256 hex hash of the code and the address it went to' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    raise exception 'ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'superseded'
    where q."request_id" = v_req."id" and q."signer" = issue_signature_code.signer
      and q."kind" = 'code' and q."status" = 'pending';
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "channel", "destination_hash", "code_hash", "expires_at", "max_attempts")
  values (v_req."id", v_req."tenant_id", issue_signature_code.signer, 'code', issue_signature_code.channel,
    encode(extensions.digest(convert_to(lower(trim(issue_signature_code.destination)), 'UTF8'), 'sha256'), 'hex'),
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function "better_supabase"."signature_code_hash"(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(signature_code_hash.request_id::text || ':' || signature_code_hash.code, 'UTF8')), 'hex') $$;
revoke execute on function "better_supabase"."signature_code_hash"(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function "better_supabase"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to verify a code' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = verify_signature_code.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer open' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  select * into v_row from "better_supabase"."signature_proofs" q
    where q."request_id" = v_req."id" and q."signer" = v_me and q."kind" = 'code' and q."status" = 'pending'
    order by q."created_at" desc limit 1
    for update;
  if not found then
    return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."expires_at" < clock_timestamp() then
    update "better_supabase"."signature_proofs" q set "status" = 'expired' where q."id" = v_row."id";
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."code_hash" is distinct from encode(sha256(convert_to(v_req."id"::text || ':' || verify_signature_code.code, 'UTF8')), 'hex') then
    update "better_supabase"."signature_proofs" q set "attempts" = q."attempts" + 1,
      "status" = case when q."attempts" + 1 >= q."max_attempts" then 'failed' else q."status" end
      where q."id" = v_row."id"
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row."status" = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row."max_attempts" - v_row."attempts", 0), 'requestStatus', v_req."status");
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'verified', "verified_at" = clock_timestamp(), "attempts" = q."attempts" + 1,
    "ip" = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    "user_agent" = left(v_headers ->> 'user-agent', 512)
    where q."id" = v_row."id";
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "better_supabase"."verify_signature_code"(uuid, text) to authenticated, service_role;

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function "better_supabase"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records an iDIN result' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    raise exception 'result is an object with status success or failed' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = record_signature_idin.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('idin' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no iDIN result' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (record_signature_idin.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "result", "verified_at")
  values (v_req."id", v_req."tenant_id", record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function "better_supabase"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = attach_signature_voicelog.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if attach_signature_voicelog.signer is not null and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role attaches a voicelog for another signer' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('voicelog' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    raise exception 'path is the storage path of the recording, not a URL' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "tenant_id", "signer", "kind", "status", "path", "ip", "user_agent", "verified_at")
  values (v_req."id", v_req."tenant_id", v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function "better_supabase"."expire_signature_requests"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_count integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role expires requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  for v_req in
    select * from "better_supabase"."signature_requests" x
    where x."status" = 'awaiting_verification' and x."verify_until" < clock_timestamp()
    order by x."verify_until"
    for update skip locked
  loop
    update "better_supabase"."signature_requests" x set "status" = 'expired', "completed_at" = clock_timestamp()
      where x."id" = v_req."id"
      returning * into v_req;
    update "better_supabase"."signature_proofs" q set "status" = 'expired'
      where q."request_id" = v_req."id" and q."status" = 'pending';
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_signature_requests"() to service_role;

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function "better_supabase"."list_signature_proofs"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = list_signature_proofs.request_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."tenant_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q."id", 'requestId', q."request_id", 'signer', q."signer", 'kind', q."kind", 'status', q."status", 'channel', q."channel", 'expiresAt', q."expires_at", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'result', q."result", 'path', q."path", 'ip', q."ip", 'verifiedAt', q."verified_at", 'createdAt', q."created_at") order by q."created_at") from "better_supabase"."signature_proofs" q where q."request_id" = v_req."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_proofs"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."signature_requests" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_requests" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_requests" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_requests" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signatures" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signatures" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signatures" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signatures" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signature_proofs" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_proofs" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_proofs" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_proofs" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "signatures_tenant_idx" on "better_supabase"."signatures" ("tenant_id");

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block-data signatures
-- @bsb-hash sha256:cf342804420302d9273649d75906a117aeb5df8eeaf49354e997fd5f9785958f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block signatures@2 managed
-- @bsb-hash sha256:4a716d71ebec66deca555ce403718636d6a12de418093db6d2463e88c807f21d
-- Simple electronic signatures on a frozen version of a record: drawn, typed or click signatures in parallel or in order, a hash that detects edits after signing, and an approval step a signer can decide.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."signature_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "subject_type" text not null,
  "subject_id" text not null,
  "version_id" uuid not null references "better_supabase"."versions" ("id") on delete restrict,
  "content_hash" text not null,
  "signers" uuid[] not null constraint bsb_signature_requests_signers_check check (cardinality("signers") >= 1 and cardinality("signers") <= 20 and array_position("signers", null) is null),
  "sign_order" text not null default 'parallel' constraint bsb_signature_requests_sign_order_check check ("sign_order" in ('parallel', 'sequential')),
  "status" text not null default 'pending',
  "approval_request_id" uuid,
  "message" text constraint bsb_signature_requests_message_check check ("message" is null or length("message") <= 2000),
  "meaning" text,
  "requested_by" uuid,
  "created_at" timestamptz not null default now(),
  "completed_at" timestamptz
);
-- What signing means (blocks.signatures.options.meanings), such as approved.

-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table "better_supabase"."signature_requests" add column "verification" text[];
alter table "better_supabase"."signature_requests" add column "verification_ttl" integer;
alter table "better_supabase"."signature_requests" add column "verify_until" timestamptz;
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_status"
  check ("status" in ('pending', 'awaiting_verification', 'completed', 'declined', 'cancelled', 'expired'));
alter table "better_supabase"."signature_requests" add constraint "bsb_signatures_verification"
  check ("verification" is null or "verification" <@ array['code', 'idin', 'voicelog']::text[]);
create index "signature_requests_subject_idx" on "better_supabase"."signature_requests" ("org_id", "subject_type", "subject_id");
create index "signature_requests_version_idx" on "better_supabase"."signature_requests" ("version_id");
create index "signature_requests_created_idx" on "better_supabase"."signature_requests" ("org_id", "created_at" desc, "id" desc);
create index "signature_requests_signers_idx" on "better_supabase"."signature_requests" using gin ("signers");
alter table "better_supabase"."signature_requests" enable row level security;
revoke all on "better_supabase"."signature_requests" from public, anon, authenticated;
grant select on "better_supabase"."signature_requests" to authenticated;
grant all on "better_supabase"."signature_requests" to service_role;
create policy bsb_signature_requests_read on "better_supabase"."signature_requests"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"));

create table "better_supabase"."signatures" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "org_id" uuid not null,
  "signer" uuid not null,
  "method" text not null constraint bsb_signatures_method_check check ("method" in ('drawn', 'typed', 'click')),
  "typed_name" text constraint bsb_signatures_typed_name_check check ("typed_name" is null or length("typed_name") >= 1 and length("typed_name") <= 200),
  "image_attachment_id" uuid,
  "signed_hash" text not null,
  "ip" text constraint bsb_signatures_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signatures_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "signed_at" timestamptz not null,
  constraint bsb_signatures_check check ("method" <> 'typed' or "typed_name" is not null),
  constraint bsb_signatures_check1 check ("method" <> 'drawn' or "image_attachment_id" is not null),
  unique ("request_id", "signer")
);
-- How signed_hash was computed (sha-256-jcs: over the RFC 8785 evidence),
-- the session's assurance level and methods when the signer signed, and the
-- seal and RFC 3161 timestamp token an app's SignatureSealer adds.
alter table "better_supabase"."signatures" add column "hash_alg" text;
alter table "better_supabase"."signatures" alter column "hash_alg" set not null;
alter table "better_supabase"."signatures" add constraint "bsb_signatures_hash_alg"
  check ("hash_alg" in ('sha-256-jcs', 'sha-256-concat'));
alter table "better_supabase"."signatures" add column "aal" text constraint bsb_signatures_aal_check check ("aal" in ('aal1', 'aal2', 'aal3'));
alter table "better_supabase"."signatures" add column "amr" text[];
alter table "better_supabase"."signatures" add column "seal" text constraint bsb_signatures_seal_check check (length("seal") <= 65536);
alter table "better_supabase"."signatures" add column "timestamp_token" text constraint bsb_signatures_timestamp_token_check check (length("timestamp_token") <= 65536);
alter table "better_supabase"."signatures" add column "sealed_at" timestamptz;
alter table "better_supabase"."signatures" enable row level security;
revoke all on "better_supabase"."signatures" from public, anon, authenticated;
grant select on "better_supabase"."signatures" to authenticated;
grant all on "better_supabase"."signatures" to service_role;
create policy bsb_signatures_read on "better_supabase"."signatures"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));
-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
create table "better_supabase"."signature_proofs" (
  "id" uuid primary key default gen_random_uuid(),
  "request_id" uuid not null references "better_supabase"."signature_requests" ("id") on delete cascade,
  "org_id" uuid not null,
  "signer" uuid not null,
  "kind" text not null constraint bsb_signature_proofs_kind_check check ("kind" in ('code', 'idin', 'voicelog')),
  "status" text not null default 'pending' constraint bsb_signature_proofs_status_check check ("status" in ('pending', 'verified', 'failed', 'expired', 'superseded')),
  "channel" text constraint bsb_signature_proofs_channel_check check ("channel" in ('email', 'sms')),
  "destination_hash" text,
  "code_hash" text,
  "expires_at" timestamptz,
  "attempts" integer not null default 0 constraint bsb_signature_proofs_attempts_check check ("attempts" >= 0),
  "max_attempts" integer not null default 5 constraint bsb_signature_proofs_max_attempts_check check ("max_attempts" >= 1 and "max_attempts" <= 20),
  "result" jsonb,
  "path" text constraint bsb_signature_proofs_path_check check ("path" is null or (length("path") <= 1024 and "path" !~ '^[a-z][a-z0-9+.-]*:')),
  "ip" text constraint bsb_signature_proofs_ip_check check ("ip" is null or length("ip") <= 64),
  "user_agent" text constraint bsb_signature_proofs_user_agent_check check ("user_agent" is null or length("user_agent") <= 512),
  "verified_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_signature_proofs_check check ("kind" <> 'code' or ("channel" is not null and "code_hash" is not null and "expires_at" is not null)),
  constraint bsb_signature_proofs_check1 check ("kind" <> 'voicelog' or "path" is not null)
);
create index "signature_proofs_request_idx" on "better_supabase"."signature_proofs" ("request_id", "kind", "created_at" desc);
create index "signature_proofs_tenant_idx" on "better_supabase"."signature_proofs" ("org_id", "created_at" desc);
alter table "better_supabase"."signature_proofs" enable row level security;
revoke all on "better_supabase"."signature_proofs" from public, anon, authenticated;
grant select on "better_supabase"."signature_proofs" to authenticated;
grant all on "better_supabase"."signature_proofs" to service_role;
create policy bsb_signature_proofs_read on "better_supabase"."signature_proofs"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()));


-- Asks members to sign one version of a record. The version is frozen, so
-- retention and delete_version keep it; without one, the record's columns
-- are snapshotted first. meaning says what signing means, one of
-- blocks.signatures.options.meanings. fields: the extra columns
-- (columns your schema files add) to set.

create or replace function "better_supabase"."create_signature_request"(tenant uuid, subject_type text, subject_id text, signers uuid[], version_id uuid default null, sign_order text default 'parallel', approval_request_id uuid default null, message text default null, meaning text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_version uuid := create_signature_request.version_id;
  v_hash text;
  v_row "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', create_signature_request.tenant, 'signatures.request'), false) and true)) then
    raise exception 'not allowed to request signatures on this record' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if create_signature_request.meaning is not null and create_signature_request.meaning not in ('authored', 'reviewed', 'approved', 'released', 'acknowledged', 'agreed') then
    raise exception 'meaning must be one of authored, reviewed, approved, released, acknowledged, agreed' using errcode = '22023', hint = 'SIGNATURE_REQUEST_MEANING_UNKNOWN';
  end if;
  if create_signature_request.sign_order not in ('parallel', 'sequential') then
    raise exception 'sign_order must be parallel or sequential' using errcode = '22023', hint = 'SIGNATURE_ORDER_INVALID';
  end if;
  if coalesce(cardinality(create_signature_request.signers), 0) not between 1 and 20
    or array_position(create_signature_request.signers, null) is not null
    or (select count(distinct x) from unnest(create_signature_request.signers) x) <> cardinality(create_signature_request.signers) then
    raise exception 'name between 1 and 20 different signers' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if exists (
    select 1 from unnest(create_signature_request.signers) x
    where not exists (
      select 1 from "better_supabase"."memberships" m
      where m."org_id" = create_signature_request.tenant and m."user_id" = x
    )
  ) then
    raise exception 'every signer must be a member of the organization' using errcode = '22023', hint = 'SIGNATURE_SIGNERS_INVALID';
  end if;
  if create_signature_request.approval_request_id is not null then
    raise exception 'linking an approval request needs the approvals module' using errcode = '22023', hint = 'SIGNATURE_APPROVAL_UNSUPPORTED';
  end if;
  if v_version is null then
    v_version := ("better_supabase"."snapshot_version"(create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id) ->> 'id')::uuid;
  end if;
  select x."content_hash" into v_hash
    from "better_supabase"."versions" x
    where x."id" = v_version
      and x."org_id" = create_signature_request.tenant
      and x."subject_type" = create_signature_request.subject_type
      and x."subject_id" = create_signature_request.subject_id;
  if v_hash is null then
    raise exception 'the version isn''t a version of this record' using errcode = '22023', hint = 'SIGNATURE_VERSION_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_request"(uuid, text, text, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::uuid)', v_hook::oid::regproc)
        using create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version;
    end if;
  end;
  update "better_supabase"."versions" x set "frozen" = true where x."id" = v_version and not x."frozen";
  insert into "better_supabase"."signature_requests" ("org_id", "subject_type", "subject_id", "version_id", "content_hash", "signers", "sign_order", "approval_request_id", "message", "meaning", "requested_by")
  values (create_signature_request.tenant, create_signature_request.subject_type, create_signature_request.subject_id, v_version, v_hash, create_signature_request.signers, create_signature_request.sign_order, create_signature_request.approval_request_id, nullif(trim(create_signature_request.message), ''), create_signature_request.meaning, auth.uid())
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_request"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'versionId', v_row."version_id", 'contentHash', v_row."content_hash", 'signers', to_jsonb(v_row."signers"), 'order', v_row."sign_order", 'status', v_row."status", 'approvalRequestId', v_row."approval_request_id", 'message', v_row."message", 'meaning', v_row."meaning", 'requiredProofs', to_jsonb(v_row."verification"), 'verifyBy', v_row."verify_until", 'requestedBy', v_row."requested_by", 'createdAt', v_row."created_at", 'completedAt', v_row."completed_at");
end;
$$;
revoke execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) from public, anon;
grant execute on function "better_supabase"."create_signature_request"(uuid, text, text, uuid[], uuid, text, uuid, text, text) to authenticated, service_role;

-- Recomputes the signed version's hash from its content and each signature's
-- hash, and reports whether the record has a newer version since.
create or replace function "better_supabase"."signature_verification"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_req_hash text;
  v_current text;
  v_latest uuid;
  v_latest_hash text;
  v_items jsonb;
  v_signed boolean;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = signature_verification.request_id;
  if not found then
    return null;
  end if;
  v_req_hash := v_req."content_hash";
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  select x."id", x."content_hash" into v_latest, v_latest_hash
    from "better_supabase"."versions" x
    where x."subject_type" = v_req."subject_type" and x."subject_id" = v_req."subject_id"
    order by x."number" desc
    limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'signer', g."signer", 'valid', g."signed_hash" = case when g."hash_alg" = 'sha-256-jcs' then encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((g."aal")::text)::text, 'null') || ',' || '"amr":' || case when g."amr" is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(g."amr") with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req_hash)::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((g."image_attachment_id")::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((g."method")::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((g."request_id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((g."signer")::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((g."typed_name")::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex') else encode(extensions.digest(g."request_id"::text || ':' || v_req_hash || ':' || g."signer"::text || ':' || g."method" || ':' || coalesce(g."typed_name", '') || ':' || coalesce(g."image_attachment_id"::text, '') || ':' || to_char(g."signed_at" at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'), 'sha256'), 'hex') end) order by g."signed_at"), '[]'::jsonb)
    into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  select coalesce(bool_and((i ->> 'valid')::boolean), true) into v_signed from jsonb_array_elements(v_items) i;
  return jsonb_build_object(
    'valid', v_current is not distinct from v_req_hash and v_signed,
    'contentMatches', v_current is not distinct from v_req_hash,
    'changedSince', v_latest_hash is distinct from v_req_hash,
    'latestVersionId', v_latest,
    'signatures', v_items
  );
end;
$$;
revoke execute on function "better_supabase"."signature_verification"(uuid) from public, anon, authenticated;

-- @bsb-human-only
create or replace function "better_supabase"."sign_signature"(request_id uuid, method text, typed_name text default null, image_attachment_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := auth.uid();
  v_at timestamptz := clock_timestamp();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signatures"%rowtype;
  v_typed text := nullif(trim(sign_signature.typed_name), '');
  v_current text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_count integer;
  v_aal text := nullif(auth.jwt() ->> 'aal', '');
  v_amr text[] := case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then array(
    select coalesce(m.value ->> 'method', m.value #>> '{}') from jsonb_array_elements(auth.jwt() -> 'amr') as m (value)
  ) end;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to sign' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if sign_signature.method not in ('drawn', 'typed', 'click') then
    raise exception 'method must be drawn, typed or click' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'typed' and v_typed is null then
    raise exception 'a typed signature needs the typed name' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  if sign_signature.method = 'drawn' and sign_signature.image_attachment_id is null then
    raise exception 'a drawn signature needs its image attachment' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = sign_signature.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id" and g."signer" = v_me) then
    raise exception 'you already signed this request' using errcode = '23505', hint = 'SIGNATURE_ALREADY_SIGNED';
  end if;
  select count(*) into v_count from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  if v_req."sign_order" = 'sequential' and array_position(v_req."signers", v_me) <> v_count + 1 then
    raise exception 'an earlier signer hasn''t signed yet' using errcode = '55000', hint = 'SIGNATURE_OUT_OF_ORDER';
  end if;
  if sign_signature.method = 'drawn' then
    raise exception 'a drawn signature needs the attachments module for its image' using errcode = '22023', hint = 'SIGNATURE_METHOD_INVALID';
  end if;
  select case when x."hash_version" = 3 then encode(extensions.digest(coalesce("better_supabase"."canonical_json"(nullif(x."content", 'null'::jsonb)), '') || coalesce(x."file_hash", x."storage_path", ''), 'sha256'), 'hex') when x."file_hash" is null then encode(extensions.digest(coalesce(x."content"::text, '') || coalesce(x."storage_path", ''), 'sha256'), 'hex') else encode(extensions.digest(coalesce(x."content"::text, '') || x."file_hash", 'sha256'), 'hex') end into v_current
    from "better_supabase"."versions" x where x."id" = v_req."version_id";
  if v_current is distinct from v_req."content_hash" then
    raise exception 'the version to sign changed after the request was made' using errcode = '55000', hint = 'SIGNATURE_CONTENT_CHANGED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_signature_sign"(uuid, uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid, $3::text)', v_hook::oid::regproc)
        using v_req."id", v_me, sign_signature.method;
    end if;
  end;
  insert into "better_supabase"."signatures" ("request_id", "org_id", "signer", "method", "typed_name", "image_attachment_id", "signed_hash", "hash_alg", "aal", "amr", "ip", "user_agent", "signed_at")
  values (v_req."id", v_req."org_id", v_me, sign_signature.method, v_typed, sign_signature.image_attachment_id,
    encode(extensions.digest(convert_to('{' || '"aal":' || coalesce(to_jsonb((v_aal)::text)::text, 'null') || ',' || '"amr":' || case when v_amr is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(v_amr) with ordinality as e (item, position)), '[]') end || ',' || '"contentHash":' || coalesce(to_jsonb((v_req."content_hash")::text)::text, 'null') || ',' || '"imageAttachmentId":' || coalesce(to_jsonb((sign_signature.image_attachment_id)::text)::text, 'null') || ',' || '"method":' || coalesce(to_jsonb((sign_signature.method)::text)::text, 'null') || ',' || '"requestId":' || coalesce(to_jsonb((v_req."id")::text)::text, 'null') || ',' || '"signedAt":' || '"' || to_char(v_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') || '"' || ',' || '"signer":' || coalesce(to_jsonb((v_me)::text)::text, 'null') || ',' || '"typedName":' || coalesce(to_jsonb((v_typed)::text)::text, 'null') || '}', 'UTF8'), 'sha256'), 'hex'),
    'sha-256-jcs', v_aal, v_amr,
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512),
    v_at)
  returning * into v_row;
  null;
  if v_count + 1 >= cardinality(v_req."signers") then
    if coalesce(cardinality(v_req."verification"), 0) > 0 then
      update "better_supabase"."signature_requests" x set "status" = 'awaiting_verification',
        "verify_until" = v_at + make_interval(secs => coalesce(v_req."verification_ttl", 86400))
        where x."id" = v_req."id"
        returning * into v_req;
      null;
      perform "better_supabase"."complete_signature_request"(v_req."id");
      select * into v_req from "better_supabase"."signature_requests" x where x."id" = v_req."id";
    else
      update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = v_at
      where x."id" = v_req."id"
      returning * into v_req;
    null;
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_signature_sign"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using v_row."id", v_req."status";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at") || jsonb_build_object('requestStatus', v_req."status");
end;
$$;
revoke execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) from public, anon;
grant execute on function "better_supabase"."sign_signature"(uuid, text, text, uuid) to authenticated, service_role;

-- Stores the seal and RFC 3161 timestamp token an app's SignatureSealer made
-- over the signature's hash, once: the signer or the service role, and only
-- while the signature has none.
-- @bsb-human-only
create or replace function "better_supabase"."seal_signature"(signature_id uuid, seal text default null, timestamp_token text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."signatures"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if seal_signature.seal is null and seal_signature.timestamp_token is null then
    raise exception 'pass a seal, a timestamp token or both' using errcode = '22023', hint = 'SIGNATURE_SEAL_EMPTY';
  end if;
  update "better_supabase"."signatures" g set
    "seal" = seal_signature.seal,
    "timestamp_token" = seal_signature.timestamp_token,
    "sealed_at" = clock_timestamp()
  where g."id" = seal_signature.signature_id
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or g."signer" = auth.uid())
    and g."seal" is null and g."timestamp_token" is null
  returning * into v_row;
  if not found then
    raise exception 'no unsealed signature of yours has this id' using errcode = 'P0002', hint = 'SIGNATURE_SEAL_REFUSED';
  end if;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'method', v_row."method", 'typedName', v_row."typed_name", 'imageAttachmentId', v_row."image_attachment_id", 'signedHash', v_row."signed_hash", 'hashAlg', v_row."hash_alg", 'aal', v_row."aal", 'amr', to_jsonb(v_row."amr"), 'seal', v_row."seal", 'timestampToken', v_row."timestamp_token", 'sealedAt', v_row."sealed_at", 'ip', v_row."ip", 'userAgent', v_row."user_agent", 'signedAt', v_row."signed_at");
end;
$$;
revoke execute on function "better_supabase"."seal_signature"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."seal_signature"(uuid, text, text) to authenticated, service_role;

-- A signer refuses; the request closes for everyone.
-- @bsb-human-only
create or replace function "better_supabase"."decline_signature_request"(request_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = decline_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'declined', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."decline_signature_request"(uuid, text) from public, anon;
grant execute on function "better_supabase"."decline_signature_request"(uuid, text) to authenticated, service_role;

-- The requester, or a holder of the manage permission, withdraws a request that
-- waits for a signature or for a proof of consent.
create or replace function "better_supabase"."cancel_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = cancel_signature_request.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to cancel this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer pending' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'cancelled', "completed_at" = now()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_signature_request"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_signature_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_items jsonb;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = get_signature_request.request_id;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', g."id", 'requestId', g."request_id", 'signer', g."signer", 'method', g."method", 'typedName', g."typed_name", 'imageAttachmentId', g."image_attachment_id", 'signedHash', g."signed_hash", 'hashAlg', g."hash_alg", 'aal', g."aal", 'amr', to_jsonb(g."amr"), 'seal', g."seal", 'timestampToken', g."timestamp_token", 'sealedAt', g."sealed_at", 'ip', g."ip", 'userAgent', g."user_agent", 'signedAt', g."signed_at") order by g."signed_at"), '[]'::jsonb) into v_items
    from "better_supabase"."signatures" g where g."request_id" = v_req."id";
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at") || jsonb_build_object('signatures', v_items, 'verification', "better_supabase"."signature_verification"(v_req."id"));
end;
$$;
revoke execute on function "better_supabase"."get_signature_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_signature_request"(uuid) to authenticated, service_role;

-- A record's requests, or with mine the requests the caller is asked to sign,
-- newest first. before and before_id (the last request's createdAt and id)
-- page back.

create or replace function "better_supabase"."list_signature_requests"(tenant uuid, subject_type text default null, subject_id text default null, status text default null, mine boolean default false, page_size integer default 50, before timestamptz default null, before_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or list_signature_requests.mine or coalesce(better_supabase.can('tenant', list_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."org_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'versionId', q."version_id", 'contentHash', q."content_hash", 'signers', to_jsonb(q."signers"), 'order', q."sign_order", 'status', q."status", 'approvalRequestId', q."approval_request_id", 'message', q."message", 'meaning', q."meaning", 'requiredProofs', to_jsonb(q."verification"), 'verifyBy', q."verify_until", 'requestedBy', q."requested_by", 'createdAt', q."created_at", 'completedAt', q."completed_at") order by q."created_at" desc, q."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."signature_requests" x
    where x."org_id" = list_signature_requests.tenant
      and (list_signature_requests.subject_type is null or x."subject_type" = list_signature_requests.subject_type)
      and (list_signature_requests.subject_id is null or x."subject_id" = list_signature_requests.subject_id)
      and (list_signature_requests.status is null or x."status" = list_signature_requests.status)
      and (list_signature_requests.before is null or (x."created_at", x."id") < (list_signature_requests.before, coalesce(list_signature_requests.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (not list_signature_requests.mine or auth.uid() = any (x."signers"))
      and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_signature_requests.page_size, 50), 1), 200)
  ) q;
  return v_rows;
end;
$$;
revoke execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_requests"(uuid, text, text, text, boolean, integer, timestamptz, uuid) to authenticated, service_role;

-- A keyset page of signature requests, newest first (ADR 1077). filters is
-- { status, subjectType, subjectId (each a value or a list), mine, search,
-- sort (createdAt, completedAt), direction, facet, count, limit, after,
-- paged, total, totalCap }. A caller sees the requests they are asked to sign
-- and the ones they can read.
create or replace function "better_supabase"."page_signature_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_signature_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or coalesce(better_supabase.can('tenant', page_signature_requests.tenant, 'signatures.read'), false)) then
    raise exception 'not allowed to list signature requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'SIGNATURE_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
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
      select 1 from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'completedAt') then
    raise exception 'sort is one of createdAt, completedAt' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
        and (v_after is null or (coalesce(x."completed_at", timestamptz '-infinity'), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."completed_at", timestamptz '-infinity') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'completedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'SIGNATURE_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'versionId', x."version_id", 'contentHash', x."content_hash", 'signers', to_jsonb(x."signers"), 'order', x."sign_order", 'status', x."status", 'approvalRequestId', x."approval_request_id", 'message', x."message", 'meaning', x."meaning", 'requiredProofs', to_jsonb(x."verification"), 'verifyBy', x."verify_until", 'requestedBy', x."requested_by", 'createdAt', x."created_at", 'completedAt', x."completed_at") as j, jsonb_build_array((coalesce(x."completed_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
        and (v_after is null or (
          coalesce(x."completed_at", timestamptz '-infinity') <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."completed_at", timestamptz '-infinity') < (v_after ->> 0)::timestamptz)
            or (coalesce(x."completed_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."completed_at", timestamptz '-infinity') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."signature_requests" x
      where x."org_id" = page_signature_requests.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectType' is not null
        and jsonb_typeof(v_filters -> 'subjectType') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectType') = 'array'
          and jsonb_array_length(v_filters -> 'subjectType') = 0
        )
      )
      or (x."subject_type")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectType') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectType'))
        else array[v_filters ->> 'subjectType']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'subjectId' is not null
        and jsonb_typeof(v_filters -> 'subjectId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'subjectId') = 'array'
          and jsonb_array_length(v_filters -> 'subjectId') = 0
        )
      )
      or (x."subject_id")::text = any((case
        when jsonb_typeof(v_filters -> 'subjectId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'subjectId'))
        else array[v_filters ->> 'subjectId']
      end)::text[])
    )
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'mine') = 'array' then v_filters #>> '{mine,0}' else v_filters ->> 'mine' end, '') = 'true', false) or auth.uid() = any (x."signers"))
        and (v_search is null or x."subject_id" ilike v_search or x."message" ilike v_search)
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() = any (x."signers") or (coalesce(better_supabase.can('tenant', x."org_id", 'signatures.read'), false) and true))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_signature_requests"(uuid, jsonb) to authenticated, service_role;

-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function "better_supabase"."signature_proofs_met"(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from "better_supabase"."signature_requests" x
    cross join unnest(x."signers") as s (signer)
    cross join unnest(coalesce(x."verification", array[]::text[])) as k (kind)
    where x."id" = signature_proofs_met.request_id
      and not exists (
        select 1 from "better_supabase"."signature_proofs" q
        where q."request_id" = x."id" and q."signer" = s.signer
          and q."kind" = k.kind and q."status" = 'verified'
      )
  );
$$;
revoke execute on function "better_supabase"."signature_proofs_met"(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function "better_supabase"."complete_signature_request"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;

begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = complete_signature_request.request_id for update;
  if not found or v_req."status" <> 'awaiting_verification' then
    return null;
  end if;
  if v_req."verify_until" is not null and v_req."verify_until" < clock_timestamp() then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  if not "better_supabase"."signature_proofs_met"(v_req."id") then
    return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
  end if;
  update "better_supabase"."signature_requests" x set "status" = 'completed', "completed_at" = clock_timestamp()
    where x."id" = v_req."id"
    returning * into v_req;
  null;
  null;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."complete_signature_request"(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function "better_supabase"."require_signature_verification"(request_id uuid, kinds text[], ttl_seconds integer default 86400)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = require_signature_verification.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_req."requested_by" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.manage'), false)) then
    raise exception 'not allowed to ask for proofs on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" <> 'pending' or exists (select 1 from "better_supabase"."signatures" g where g."request_id" = v_req."id") then
    raise exception 'proofs can be asked only of a pending request nobody signed yet' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array['code', 'idin', 'voicelog']::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    raise exception 'kinds is a list of different values from code, idin, voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    raise exception 'ttl_seconds is between 60 and 2592000' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_requests" x set "verification" = require_signature_verification.kinds, "verification_ttl" = require_signature_verification.ttl_seconds
    where x."id" = v_req."id"
    returning * into v_req;
  return jsonb_build_object('id', v_req."id", 'organizationId', v_req."org_id", 'subjectType', v_req."subject_type", 'subjectId', v_req."subject_id", 'versionId', v_req."version_id", 'contentHash', v_req."content_hash", 'signers', to_jsonb(v_req."signers"), 'order', v_req."sign_order", 'status', v_req."status", 'approvalRequestId', v_req."approval_request_id", 'message', v_req."message", 'meaning', v_req."meaning", 'requiredProofs', to_jsonb(v_req."verification"), 'verifyBy', v_req."verify_until", 'requestedBy', v_req."requested_by", 'createdAt', v_req."created_at", 'completedAt', v_req."completed_at");
end;
$$;
revoke execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."require_signature_verification"(uuid, text[], integer) to authenticated, service_role;

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function "better_supabase"."issue_signature_code"(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default 600, max_attempts integer default 5)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role issues codes' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = issue_signature_code.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('code' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no one-time code' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (issue_signature_code.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    raise exception 'channel is email or sms' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    raise exception 'pass the SHA-256 hex hash of the code and the address it went to' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    raise exception 'ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'superseded'
    where q."request_id" = v_req."id" and q."signer" = issue_signature_code.signer
      and q."kind" = 'code' and q."status" = 'pending';
  insert into "better_supabase"."signature_proofs" ("request_id", "org_id", "signer", "kind", "channel", "destination_hash", "code_hash", "expires_at", "max_attempts")
  values (v_req."id", v_req."org_id", issue_signature_code.signer, 'code', issue_signature_code.channel,
    encode(extensions.digest(convert_to(lower(trim(issue_signature_code.destination)), 'UTF8'), 'sha256'), 'hex'),
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."issue_signature_code"(uuid, uuid, text, text, text, integer, integer) to service_role;

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function "better_supabase"."signature_code_hash"(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select encode(sha256(convert_to(signature_code_hash.request_id::text || ':' || signature_code_hash.code, 'UTF8')), 'hex') $$;
revoke execute on function "better_supabase"."signature_code_hash"(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function "better_supabase"."verify_signature_code"(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_me is null then
    raise exception 'sign in to verify a code' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = verify_signature_code.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') then
    raise exception 'this request is no longer open' using errcode = '22023', hint = 'SIGNATURE_REQUEST_CLOSED';
  end if;
  select * into v_row from "better_supabase"."signature_proofs" q
    where q."request_id" = v_req."id" and q."signer" = v_me and q."kind" = 'code' and q."status" = 'pending'
    order by q."created_at" desc limit 1
    for update;
  if not found then
    return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."expires_at" < clock_timestamp() then
    update "better_supabase"."signature_proofs" q set "status" = 'expired' where q."id" = v_row."id";
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req."status");
  end if;
  if v_row."code_hash" is distinct from encode(sha256(convert_to(v_req."id"::text || ':' || verify_signature_code.code, 'UTF8')), 'hex') then
    update "better_supabase"."signature_proofs" q set "attempts" = q."attempts" + 1,
      "status" = case when q."attempts" + 1 >= q."max_attempts" then 'failed' else q."status" end
      where q."id" = v_row."id"
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row."status" = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row."max_attempts" - v_row."attempts", 0), 'requestStatus', v_req."status");
  end if;
  update "better_supabase"."signature_proofs" q set "status" = 'verified', "verified_at" = clock_timestamp(), "attempts" = q."attempts" + 1,
    "ip" = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    "user_agent" = left(v_headers ->> 'user-agent', 512)
    where q."id" = v_row."id";
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."verify_signature_code"(uuid, text) from public, anon;
grant execute on function "better_supabase"."verify_signature_code"(uuid, text) to authenticated, service_role;

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function "better_supabase"."record_signature_idin"(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role records an iDIN result' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    raise exception 'result is an object with status success or failed' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = record_signature_idin.request_id for update;
  if not found then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('idin' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no iDIN result' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if not (record_signature_idin.signer = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "org_id", "signer", "kind", "status", "result", "verified_at")
  values (v_req."id", v_req."org_id", record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."record_signature_idin"(uuid, uuid, jsonb) to service_role;

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function "better_supabase"."attach_signature_voicelog"(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req "better_supabase"."signature_requests"%rowtype;
  v_row "better_supabase"."signature_proofs"%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = attach_signature_voicelog.request_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  if attach_signature_voicelog.signer is not null and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role attaches a voicelog for another signer' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_me is null or not (v_me = any (v_req."signers")) then
    raise exception 'not a signer on this request' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  if v_req."status" not in ('pending', 'awaiting_verification') or not ('voicelog' = any (coalesce(v_req."verification", array[]::text[]))) then
    raise exception 'this request is closed or asks for no voicelog' using errcode = '22023', hint = 'SIGNATURE_PROOF_NOT_ASKED';
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    raise exception 'path is the storage path of the recording, not a URL' using errcode = '22023', hint = 'SIGNATURE_PROOF_INVALID';
  end if;
  insert into "better_supabase"."signature_proofs" ("request_id", "org_id", "signer", "kind", "status", "path", "ip", "user_agent", "verified_at")
  values (v_req."id", v_req."org_id", v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := "better_supabase"."complete_signature_request"(v_req."id");
  return jsonb_build_object('id', v_row."id", 'requestId', v_row."request_id", 'signer', v_row."signer", 'kind', v_row."kind", 'status', v_row."status", 'channel', v_row."channel", 'expiresAt', v_row."expires_at", 'attempts', v_row."attempts", 'maxAttempts', v_row."max_attempts", 'result', v_row."result", 'path', v_row."path", 'ip', v_row."ip", 'verifiedAt', v_row."verified_at", 'createdAt', v_row."created_at") || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req."status"));
end;
$$;
revoke execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) from public, anon;
grant execute on function "better_supabase"."attach_signature_voicelog"(uuid, text, uuid) to authenticated, service_role;

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function "better_supabase"."expire_signature_requests"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
  v_count integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'only the service role expires requests' using errcode = '42501', hint = 'SIGNATURE_FORBIDDEN';
  end if;
  for v_req in
    select * from "better_supabase"."signature_requests" x
    where x."status" = 'awaiting_verification' and x."verify_until" < clock_timestamp()
    order by x."verify_until"
    for update skip locked
  loop
    update "better_supabase"."signature_requests" x set "status" = 'expired', "completed_at" = clock_timestamp()
      where x."id" = v_req."id"
      returning * into v_req;
    update "better_supabase"."signature_proofs" q set "status" = 'expired'
      where q."request_id" = v_req."id" and q."status" = 'pending';
    null;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_signature_requests"() from public, anon, authenticated;
grant execute on function "better_supabase"."expire_signature_requests"() to service_role;

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function "better_supabase"."list_signature_proofs"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req "better_supabase"."signature_requests"%rowtype;
begin
  select * into v_req from "better_supabase"."signature_requests" x where x."id" = list_signature_proofs.request_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(auth.uid() = any (v_req."signers"), false) or coalesce(v_req."requested_by" = auth.uid(), false) or (coalesce(better_supabase.can('tenant', v_req."org_id", 'signatures.read'), false) and true)) then
    raise exception 'signature request not found' using errcode = 'P0002', hint = 'SIGNATURE_REQUEST_NOT_FOUND';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q."id", 'requestId', q."request_id", 'signer', q."signer", 'kind', q."kind", 'status', q."status", 'channel', q."channel", 'expiresAt', q."expires_at", 'attempts', q."attempts", 'maxAttempts', q."max_attempts", 'result', q."result", 'path', q."path", 'ip', q."ip", 'verifiedAt', q."verified_at", 'createdAt', q."created_at") order by q."created_at") from "better_supabase"."signature_proofs" q where q."request_id" = v_req."id"), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_signature_proofs"(uuid) from public, anon;
grant execute on function "better_supabase"."list_signature_proofs"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."signature_requests" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or (select auth.uid()) = any ("signers"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_requests" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_requests" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_requests" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signatures" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signatures" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signatures" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signatures" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."signature_proofs" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('signatures.read'))) or "signer" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."signature_proofs" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."signature_proofs" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."signature_proofs" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "signatures_tenant_idx" on "better_supabase"."signatures" ("org_id");

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_087_signatures.sql
-- better-supabase module: signatures
-- @bsb-block-data signatures
-- @bsb-hash sha256:cf342804420302d9273649d75906a117aeb5df8eeaf49354e997fd5f9785958f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
