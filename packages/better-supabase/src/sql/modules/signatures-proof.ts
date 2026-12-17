import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { isDocumentType, storedType } from "../document-type.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  ensureCheck,
  fail,
  lockTable,
  SERVICE_CALLER,
  serviceGrant,
  sha256HexSql,
  userGrant,
} from "../shared.ts";

/** What a request can ask a signer to prove next to the signature. */
const PROOF_KINDS: readonly string[] = ["code", "idin", "voicelog"];

/** The states of one proof. */
const PROOF_STATUSES: readonly string[] = [
  "pending",
  "verified",
  "failed",
  "expired",
  "superseded",
];

/** The statuses a request has beyond pending, completed, declined, cancelled. */
const REQUEST_STATUSES: readonly string[] = [
  "pending",
  "awaiting_verification",
  "completed",
  "declined",
  "cancelled",
  "expired",
];

/** The statuses, as a SQL list, in which a request isn't settled yet. */
export const OPEN_REQUEST = "('pending', 'awaiting_verification')";

/** How long a one-time code lives, in seconds, unless the caller says. */
const CODE_TTL_SECONDS = 600;

/** How many wrong guesses a one-time code allows, unless the caller says. */
const CODE_ATTEMPTS = 5;

/** How long a request waits for its proofs after the last signature. */
const VERIFY_TTL_SECONDS = 86_400;

/** The values the proof SQL needs from the signatures module's build. */
export interface ProofKit {
  readonly ctx: BlockSqlContext;
  readonly requests: string;
  readonly r: (column: string) => string;
  readonly fn: (name: string) => string;
  readonly requestJson: (row: string) => string;
  readonly requestRecord: (
    type: string,
    row: string,
    extra: string,
    audit: string | false,
  ) => string;
  readonly notFound: string;
  readonly forbidden: (message: string) => string;
  readonly seenRequest: (row: string) => string;
  readonly manage: string;
  readonly meaning: (row: string) => string;
}

/**
 * Whether the request table has the verification columns and the proofs table
 * exists, so proof of consent works. An app's own tables without them keep the
 * plain signature flow.
 */
export function proofsOn(ctx: BlockSqlContext): boolean {
  return (
    ctx.hasTable("proofs") &&
    ctx.has("requests", "verification") &&
    ctx.has("requests", "verificationTtl") &&
    ctx.has("requests", "verifyBy")
  );
}

/** The request columns the proofs add, as `alter table` statements. */
export function proofRequestColumns(ctx: BlockSqlContext): string {
  const requests = ctx.table("requests");
  const r = (column: string): string => ctx.col("requests", column);
  const status = REQUEST_STATUSES.map((value) => sqlString(value)).join(", ");

  return `-- Proof of consent next to the signature: the proofs every signer must give
-- (code, idin, voicelog), how long the request waits for them after the last
-- signature, and when that wait ends.
alter table ${requests} add column if not exists ${r("verification")} text[];
alter table ${requests} add column if not exists ${r("verificationTtl")} integer;
alter table ${requests} add column if not exists ${r("verifyBy")} timestamptz;
alter table ${requests} drop constraint if exists ${sqlIdent(`${ctx.tableName("requests").name}_status_check`)};
${ensureCheck(requests, "bsb_signatures_status", `${r("status")} in (${status})`)}
${ensureCheck(requests, "bsb_signatures_verification", `${r("verification")} is null or ${r("verification")} <@ array[${PROOF_KINDS.map((kind) => sqlString(kind)).join(", ")}]::text[]`)}
`;
}

/** The proofs table with its index and read policy. */
export function proofTable(ctx: BlockSqlContext, readKey: string): string {
  const proofs = ctx.table("proofs");
  const requests = ctx.table("requests");
  const p = (column: string): string => ctx.col("proofs", column);
  const r = (column: string): string => ctx.col("requests", column);

  const list = (values: readonly string[]): string =>
    values.map((value) => sqlString(value)).join(", ");

  const name = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("proofs").name}_${suffix}`);

  return `-- What each signer proved next to the signature. A code is kept only as a
-- salted SHA-256 hash with its expiry and attempt count, an address only as a
-- hash, an iDIN outcome as the result the app's port returned, and a voicelog
-- as the storage path of its recording.
create table if not exists ${proofs} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("request")} uuid not null references ${requests} (${r("id")}) on delete cascade,
  ${p("tenant")} ${ctx.idType} not null,
  ${p("signer")} uuid not null,
  ${p("kind")} text not null check (${p("kind")} in (${list(PROOF_KINDS)})),
  ${p("status")} text not null default 'pending' check (${p("status")} in (${list(PROOF_STATUSES)})),
  ${p("channel")} text check (${p("channel")} in ('email', 'sms')),
  ${p("destinationHash")} text,
  ${p("codeHash")} text,
  ${p("expiresAt")} timestamptz,
  ${p("attempts")} integer not null default 0 check (${p("attempts")} >= 0),
  ${p("maxAttempts")} integer not null default ${String(CODE_ATTEMPTS)} check (${p("maxAttempts")} between 1 and 20),
  ${p("result")} jsonb,
  ${p("path")} text check (${p("path")} is null or (length(${p("path")}) <= 1024 and ${p("path")} !~ '^[a-z][a-z0-9+.-]*:')),
  ${p("ip")} text check (${p("ip")} is null or length(${p("ip")}) <= 64),
  ${p("userAgent")} text check (${p("userAgent")} is null or length(${p("userAgent")}) <= 512),
  ${p("verifiedAt")} timestamptz,
  ${p("createdAt")} timestamptz not null default now(),
  check (${p("kind")} <> 'code' or (${p("channel")} is not null and ${p("codeHash")} is not null and ${p("expiresAt")} is not null)),
  check (${p("kind")} <> 'voicelog' or ${p("path")} is not null)
);
create index if not exists ${name("request_idx")} on ${proofs} (${p("request")}, ${p("kind")}, ${p("createdAt")} desc);
create index if not exists ${name("tenant_idx")} on ${proofs} (${p("tenant")}, ${p("createdAt")} desc);
${lockTable(proofs, { read: true })}
${renderPolicy(makePolicy({ table: proofs, name: ctx.naming.rename("signature_proofs_read"), command: "select", roles: ["authenticated"], using: `${ctx.scope.check(p("tenant"), readKey)} or ${p("signer")} = (select auth.uid())` }), { target: proofs })}
`;
}

/** The JSON a proof reads as: never the code hash or the address hash. */
function proofJson(ctx: BlockSqlContext, row: string): string {
  const p = (column: string): string => ctx.col("proofs", column);

  return `jsonb_build_object('id', ${row}.${p("id")}, 'requestId', ${row}.${p("request")}, 'signer', ${row}.${p("signer")}, 'kind', ${row}.${p("kind")}, 'status', ${row}.${p("status")}, 'channel', ${row}.${p("channel")}, 'expiresAt', ${row}.${p("expiresAt")}, 'attempts', ${row}.${p("attempts")}, 'maxAttempts', ${row}.${p("maxAttempts")}, 'result', ${row}.${p("result")}, 'path', ${row}.${p("path")}, 'ip', ${row}.${p("ip")}, 'verifiedAt', ${row}.${p("verifiedAt")}, 'createdAt', ${row}.${p("createdAt")})`;
}

/**
 * The SQL that moves the deal a request is about to won, with the deals
 * module's `mark_deal_won`: the deal is the subject itself, or the origin of
 * the quote that is. Empty without the deals module.
 */
function dealWon(ctx: BlockSqlContext, row: string): string {
  if (!ctx.installed("deals") || ctx.of("deals").mode === "custom") {
    return "";
  }

  const deals = ctx.of("deals");
  const deal = storedType(deals, "deals", "deal");
  const r = (column: string): string => ctx.col("requests", column);

  const quoteLookup =
    ctx.installed("quotes") &&
    ctx.of("quotes").mode !== "custom" &&
    ctx.of("quotes").has("quotes", "originType")
      ? `
  elsif ${isDocumentType(`${row}.${r("subjectType")}`, storedType(ctx.of("quotes"), "quotes", "quote"))} and ${row}.${r("subjectId")} ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select x.${ctx.of("quotes").col("quotes", "originId")} into v_origin from ${ctx.of("quotes").table("quotes")} x
    where x.${ctx.of("quotes").col("quotes", "id")} = ${row}.${r("subjectId")}::uuid
      and ${isDocumentType(`x.${ctx.of("quotes").col("quotes", "originType")}`, deal)};
    if v_origin ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      v_deal := v_origin::uuid;
    end if;`
      : "";

  return `
  if ${isDocumentType(`${row}.${r("subjectType")}`, deal)} and ${row}.${r("subjectId")} ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_deal := ${row}.${r("subjectId")}::uuid;${quoteLookup}
  end if;
  if v_deal is not null then
    perform ${deals.fn("mark_deal_won")}(v_deal, 'Signed with proof of consent');
  end if;`;
}

/** Whether a won deal needs the declarations in `complete_signature_request`. */
const hasDeals = (ctx: BlockSqlContext): boolean =>
  ctx.installed("deals") && ctx.of("deals").mode !== "custom";

/** The functions that issue, check and expire proofs. */
export function proofFunctions(k: ProofKit): string {
  const { ctx, requests, r, fn, requestJson, requestRecord } = k;
  const proofs = ctx.table("proofs");
  const p = (column: string): string => ctx.col("proofs", column);
  const json = (row: string): string => proofJson(ctx, row);
  const signed = ctx.table("signatures");
  const sg = (column: string): string => ctx.col("signatures", column);

  // The built-in sha256 gives the same hex as pgcrypto's digest, and a
  // language sql body checked at create time needs no extensions schema.
  const hashOf = (request: string, code: string): string =>
    `encode(sha256(convert_to(${request}::text || ':' || ${code}, 'UTF8')), 'hex')`;

  const invalid = (hint: string, message: string): string =>
    fail(hint, message, "22023");

  return `
-- Whether every signer gave every proof the request asks for. A request
-- that asks for none is met.
create or replace function ${fn("signature_proofs_met")}(request_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (
    select 1
    from ${requests} x
    cross join unnest(x.${r("signers")}) as s (signer)
    cross join unnest(coalesce(x.${r("verification")}, array[]::text[])) as k (kind)
    where x.${r("id")} = signature_proofs_met.request_id
      and not exists (
        select 1 from ${proofs} q
        where q.${p("request")} = x.${r("id")} and q.${p("signer")} = s.signer
          and q.${p("kind")} = k.kind and q.${p("status")} = 'verified'
      )
  );
$$;
revoke execute on function ${fn("signature_proofs_met")}(uuid) from public, anon, authenticated;

-- Completes a request that waits for proofs once they are all in and its wait
-- has not ended, records signature_request.verified and signature_request.completed,
-- and moves the deal the request is about to won. Only functions of this
-- schema call it.
create or replace function ${fn("complete_signature_request")}(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
${hasDeals(ctx) ? "  v_deal uuid;\n  v_origin text;" : ""}
begin
  select * into v_req from ${requests} x where x.${r("id")} = complete_signature_request.request_id for update;
  if not found or v_req.${r("status")} <> 'awaiting_verification' then
    return null;
  end if;
  if v_req.${r("verifyBy")} is not null and v_req.${r("verifyBy")} < clock_timestamp() then
    return ${requestJson("v_req")};
  end if;
  if not ${fn("signature_proofs_met")}(v_req.${r("id")}) then
    return ${requestJson("v_req")};
  end if;
  update ${requests} x set ${r("status")} = 'completed', ${r("completedAt")} = clock_timestamp()
    where x.${r("id")} = v_req.${r("id")}
    returning * into v_req;
  ${requestRecord("signature_request.verified", "v_req", `, 'verification', to_jsonb(v_req.${r("verification")})`, `'verified the consent of the signers of ' || v_req.${r("subjectType")} || ' ' || v_req.${r("subjectId")}`)}
  ${requestRecord("signature_request.completed", "v_req", `, 'versionId', v_req.${r("version")}, 'meaning', ${k.meaning("v_req")}`, false)}${dealWon(ctx, "v_req")}
  return ${requestJson("v_req")};
end;
$$;
revoke execute on function ${fn("complete_signature_request")}(uuid) from public, anon, authenticated;

-- Asks every signer of a pending request that has no signature yet for proofs
-- of consent: kinds is a list of code (a one-time code by email or SMS), idin
-- (an iDIN result the app's port recorded) and voicelog (a recording). After
-- the last signature the request is awaiting_verification for ttl_seconds,
-- then it expires. The requester, a manager or the service role may ask.
create or replace function ${fn("require_signature_verification")}(request_id uuid, kinds text[], ttl_seconds integer default ${String(VERIFY_TTL_SECONDS)})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
begin
  select * into v_req from ${requests} x where x.${r("id")} = require_signature_verification.request_id for update;
  if not found or not ${k.seenRequest("v_req")} then
    ${k.notFound}
  end if;
  if not (${SERVICE_CALLER} or coalesce(v_req.${r("requestedBy")} = auth.uid(), false) or ${ctx.can("tenant", `v_req.${r("tenant")}`, k.manage)}) then
    ${k.forbidden("not allowed to ask for proofs on this request")}
  end if;
  if v_req.${r("status")} <> 'pending' or exists (select 1 from ${signed} g where g.${sg("request")} = v_req.${r("id")}) then
    ${fail("SIGNATURE_REQUEST_CLOSED", "proofs can be asked only of a pending request nobody signed yet", "22023")}
  end if;
  if coalesce(cardinality(require_signature_verification.kinds), 0) = 0
    or array_position(require_signature_verification.kinds, null) is not null
    or not (require_signature_verification.kinds <@ array[${PROOF_KINDS.map((kind) => sqlString(kind)).join(", ")}]::text[])
    or (select count(distinct x) from unnest(require_signature_verification.kinds) x) <> cardinality(require_signature_verification.kinds) then
    ${invalid("SIGNATURE_PROOF_INVALID", `kinds is a list of different values from ${PROOF_KINDS.join(", ")}`)}
  end if;
  if require_signature_verification.ttl_seconds is null or require_signature_verification.ttl_seconds not between 60 and 2592000 then
    ${invalid("SIGNATURE_PROOF_INVALID", "ttl_seconds is between 60 and 2592000")}
  end if;
  update ${requests} x set ${r("verification")} = require_signature_verification.kinds, ${r("verificationTtl")} = require_signature_verification.ttl_seconds
    where x.${r("id")} = v_req.${r("id")}
    returning * into v_req;
  return ${requestJson("v_req")};
end;
$$;
${userGrant(`${fn("require_signature_verification")}(uuid, text[], integer)`)}

-- Stores a one-time code the app generated and sent to the signer by email
-- or SMS: code_hash is signature_code_hash(request, code), never the code.
-- An earlier open code of the signer is superseded. The service role only.
create or replace function ${fn("issue_signature_code")}(request_id uuid, signer uuid, channel text, destination text, code_hash text, ttl_seconds integer default ${String(CODE_TTL_SECONDS)}, max_attempts integer default ${String(CODE_ATTEMPTS)})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_row ${proofs}%rowtype;
begin
  if not ${SERVICE_CALLER} then
    ${k.forbidden("only the service role issues codes")}
  end if;
  ${loadRecordUnguarded(`select * into v_req from ${requests} x where x.${r("id")} = issue_signature_code.request_id for update;`, k.notFound, "service caller")}
  if v_req.${r("status")} not in ${OPEN_REQUEST} or not ('code' = any (coalesce(v_req.${r("verification")}, array[]::text[]))) then
    ${fail("SIGNATURE_PROOF_NOT_ASKED", "this request is closed or asks for no one-time code", "22023")}
  end if;
  if not (issue_signature_code.signer = any (v_req.${r("signers")})) then
    ${k.forbidden("not a signer on this request")}
  end if;
  if issue_signature_code.channel not in ('email', 'sms') then
    ${invalid("SIGNATURE_PROOF_INVALID", "channel is email or sms")}
  end if;
  if issue_signature_code.code_hash !~ '^[0-9a-f]{64}$' or nullif(trim(issue_signature_code.destination), '') is null then
    ${invalid("SIGNATURE_PROOF_INVALID", "pass the SHA-256 hex hash of the code and the address it went to")}
  end if;
  if issue_signature_code.ttl_seconds not between 30 and 86400 or issue_signature_code.max_attempts not between 1 and 20 then
    ${invalid("SIGNATURE_PROOF_INVALID", "ttl_seconds is between 30 and 86400 and max_attempts between 1 and 20")}
  end if;
  update ${proofs} q set ${p("status")} = 'superseded'
    where q.${p("request")} = v_req.${r("id")} and q.${p("signer")} = issue_signature_code.signer
      and q.${p("kind")} = 'code' and q.${p("status")} = 'pending';
  insert into ${proofs} (${p("request")}, ${p("tenant")}, ${p("signer")}, ${p("kind")}, ${p("channel")}, ${p("destinationHash")}, ${p("codeHash")}, ${p("expiresAt")}, ${p("maxAttempts")})
  values (v_req.${r("id")}, v_req.${r("tenant")}, issue_signature_code.signer, 'code', issue_signature_code.channel,
    ${sha256HexSql("convert_to(lower(trim(issue_signature_code.destination)), 'UTF8')")},
    issue_signature_code.code_hash, clock_timestamp() + make_interval(secs => issue_signature_code.ttl_seconds), issue_signature_code.max_attempts)
  returning * into v_row;
  return ${json("v_row")};
end;
$$;
${serviceGrant(`${fn("issue_signature_code")}(uuid, uuid, text, text, text, integer, integer)`)}

-- The hash issue_signature_code stores: SHA-256 (hex) of the request id, a
-- colon and the code. The salt makes one code's hash useless for another
-- request.
create or replace function ${fn("signature_code_hash")}(request_id uuid, code text)
returns text
language sql
immutable
set search_path = ''
as $$ select ${hashOf("signature_code_hash.request_id", "signature_code_hash.code")} $$;
revoke execute on function ${fn("signature_code_hash")}(uuid, text) from public, anon, authenticated;

-- A signer enters the code they were sent. A wrong code counts an attempt and
-- the code fails at max_attempts; an expired code is closed. Returns verified,
-- the reason when it is false, the attempts left and the request's status.
-- A wrong or expired code returns false instead of raising, so the count
-- stays.
-- @bsb-human-only
create or replace function ${fn("verify_signature_code")}(request_id uuid, code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
  v_req ${requests}%rowtype;
  v_row ${proofs}%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  if v_me is null then
    ${k.forbidden("sign in to verify a code")}
  end if;
  select * into v_req from ${requests} x where x.${r("id")} = verify_signature_code.request_id for update;
  if not found or not ${k.seenRequest("v_req")} then
    ${k.notFound}
  end if;
  if not (v_me = any (v_req.${r("signers")})) then
    ${k.forbidden("not a signer on this request")}
  end if;
  if v_req.${r("status")} not in ${OPEN_REQUEST} then
    ${fail("SIGNATURE_REQUEST_CLOSED", "this request is no longer open", "22023")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_row from ${proofs} q
    where q.${p("request")} = v_req.${r("id")} and q.${p("signer")} = v_me and q.${p("kind")} = 'code' and q.${p("status")} = 'pending'
    order by q.${p("createdAt")} desc limit 1
    for update;`,
    `return jsonb_build_object('verified', false, 'reason', 'no_code', 'attemptsLeft', 0, 'requestStatus', v_req.${r("status")});`,
    "parent record",
  )}
  if v_row.${p("expiresAt")} < clock_timestamp() then
    update ${proofs} q set ${p("status")} = 'expired' where q.${p("id")} = v_row.${p("id")};
    return jsonb_build_object('verified', false, 'reason', 'expired', 'attemptsLeft', 0, 'requestStatus', v_req.${r("status")});
  end if;
  if v_row.${p("codeHash")} is distinct from ${hashOf(`v_req.${r("id")}`, "verify_signature_code.code")} then
    update ${proofs} q set ${p("attempts")} = q.${p("attempts")} + 1,
      ${p("status")} = case when q.${p("attempts")} + 1 >= q.${p("maxAttempts")} then 'failed' else q.${p("status")} end
      where q.${p("id")} = v_row.${p("id")}
      returning * into v_row;
    return jsonb_build_object('verified', false, 'reason', case when v_row.${p("status")} = 'failed' then 'locked' else 'mismatch' end,
      'attemptsLeft', greatest(v_row.${p("maxAttempts")} - v_row.${p("attempts")}, 0), 'requestStatus', v_req.${r("status")});
  end if;
  update ${proofs} q set ${p("status")} = 'verified', ${p("verifiedAt")} = clock_timestamp(), ${p("attempts")} = q.${p("attempts")} + 1,
    ${p("ip")} = left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    ${p("userAgent")} = left(v_headers ->> 'user-agent', 512)
    where q.${p("id")} = v_row.${p("id")};
  v_done := ${fn("complete_signature_request")}(v_req.${r("id")});
  return jsonb_build_object('verified', true, 'reason', null, 'attemptsLeft', null,
    'requestStatus', coalesce(v_done ->> 'status', v_req.${r("status")}));
end;
$$;
${userGrant(`${fn("verify_signature_code")}(uuid, text)`)}

-- Stores the outcome of an iDIN authentication the app's port ran for the
-- signer: result is the port's answer (status success or failed, the
-- transaction id and what the bank confirmed), kept as given. A success is a
-- verified proof. The service role only.
create or replace function ${fn("record_signature_idin")}(request_id uuid, signer uuid, result jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_row ${proofs}%rowtype;
  v_ok boolean := record_signature_idin.result ->> 'status' = 'success';
  v_done jsonb;
begin
  if not ${SERVICE_CALLER} then
    ${k.forbidden("only the service role records an iDIN result")}
  end if;
  if jsonb_typeof(record_signature_idin.result) is distinct from 'object' or record_signature_idin.result ->> 'status' not in ('success', 'failed') then
    ${invalid("SIGNATURE_PROOF_INVALID", "result is an object with status success or failed")}
  end if;
  ${loadRecordUnguarded(`select * into v_req from ${requests} x where x.${r("id")} = record_signature_idin.request_id for update;`, k.notFound, "service caller")}
  if v_req.${r("status")} not in ${OPEN_REQUEST} or not ('idin' = any (coalesce(v_req.${r("verification")}, array[]::text[]))) then
    ${fail("SIGNATURE_PROOF_NOT_ASKED", "this request is closed or asks for no iDIN result", "22023")}
  end if;
  if not (record_signature_idin.signer = any (v_req.${r("signers")})) then
    ${k.forbidden("not a signer on this request")}
  end if;
  insert into ${proofs} (${p("request")}, ${p("tenant")}, ${p("signer")}, ${p("kind")}, ${p("status")}, ${p("result")}, ${p("verifiedAt")})
  values (v_req.${r("id")}, v_req.${r("tenant")}, record_signature_idin.signer, 'idin', case when v_ok then 'verified' else 'failed' end,
    record_signature_idin.result, case when v_ok then clock_timestamp() end)
  returning * into v_row;
  v_done := ${fn("complete_signature_request")}(v_req.${r("id")});
  return ${json("v_row")} || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req.${r("status")}));
end;
$$;
${serviceGrant(`${fn("record_signature_idin")}(uuid, uuid, jsonb)`)}

-- Attaches the recording of a spoken consent: path is the storage path of the
-- file, never a URL. The signer or the service role may attach it, and it
-- counts as the voicelog proof.
create or replace function ${fn("attach_signature_voicelog")}(request_id uuid, path text, signer uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid := coalesce(attach_signature_voicelog.signer, auth.uid());
  v_req ${requests}%rowtype;
  v_row ${proofs}%rowtype;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_done jsonb;
begin
  select * into v_req from ${requests} x where x.${r("id")} = attach_signature_voicelog.request_id for update;
  if not found or not ${k.seenRequest("v_req")} then
    ${k.notFound}
  end if;
  if attach_signature_voicelog.signer is not null and not ${SERVICE_CALLER} then
    ${k.forbidden("only the service role attaches a voicelog for another signer")}
  end if;
  if v_me is null or not (v_me = any (v_req.${r("signers")})) then
    ${k.forbidden("not a signer on this request")}
  end if;
  if v_req.${r("status")} not in ${OPEN_REQUEST} or not ('voicelog' = any (coalesce(v_req.${r("verification")}, array[]::text[]))) then
    ${fail("SIGNATURE_PROOF_NOT_ASKED", "this request is closed or asks for no voicelog", "22023")}
  end if;
  if nullif(trim(attach_signature_voicelog.path), '') is null or attach_signature_voicelog.path ~ '^[a-z][a-z0-9+.-]*:' then
    ${invalid("SIGNATURE_PROOF_INVALID", "path is the storage path of the recording, not a URL")}
  end if;
  insert into ${proofs} (${p("request")}, ${p("tenant")}, ${p("signer")}, ${p("kind")}, ${p("status")}, ${p("path")}, ${p("ip")}, ${p("userAgent")}, ${p("verifiedAt")})
  values (v_req.${r("id")}, v_req.${r("tenant")}, v_me, 'voicelog', 'verified', trim(attach_signature_voicelog.path),
    left(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 64),
    left(v_headers ->> 'user-agent', 512), clock_timestamp())
  returning * into v_row;
  v_done := ${fn("complete_signature_request")}(v_req.${r("id")});
  return ${json("v_row")} || jsonb_build_object('requestStatus', coalesce(v_done ->> 'status', v_req.${r("status")}));
end;
$$;
${userGrant(`${fn("attach_signature_voicelog")}(uuid, text, uuid)`)}

-- Closes the requests that waited for proofs past their deadline, and their
-- open proofs, and records signature_request.expired for each. Returns how many
-- expired. The service role only, for a scheduled job.
create or replace function ${fn("expire_signature_requests")}()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
  v_count integer := 0;
begin
  if not ${SERVICE_CALLER} then
    ${k.forbidden("only the service role expires requests")}
  end if;
  for v_req in
    select * from ${requests} x
    where x.${r("status")} = 'awaiting_verification' and x.${r("verifyBy")} < clock_timestamp()
    order by x.${r("verifyBy")}
    for update skip locked
  loop
    update ${requests} x set ${r("status")} = 'expired', ${r("completedAt")} = clock_timestamp()
      where x.${r("id")} = v_req.${r("id")}
      returning * into v_req;
    update ${proofs} q set ${p("status")} = 'expired'
      where q.${p("request")} = v_req.${r("id")} and q.${p("status")} = 'pending';
    ${requestRecord("signature_request.expired", "v_req", "", `'ended the wait for proofs of consent'`)}
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
${serviceGrant(`${fn("expire_signature_requests")}()`)}

-- The proofs of a request, oldest first, for the signers and the readers who
-- can see the request. Hashes are never returned.
create or replace function ${fn("list_signature_proofs")}(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_req ${requests}%rowtype;
begin
  select * into v_req from ${requests} x where x.${r("id")} = list_signature_proofs.request_id;
  if not found or not ${k.seenRequest("v_req")} then
    ${k.notFound}
  end if;
  return coalesce((select jsonb_agg(${json("q")} order by q.${p("createdAt")}) from ${proofs} q where q.${p("request")} = v_req.${r("id")}), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_signature_proofs")}(uuid)`)}
`;
}

/**
 * The completion branch of `sign_signature` once the last signer signed: a
 * request that asks for proofs waits in awaiting_verification (and completes
 * through `complete_signature_request` when they are in), any other completes.
 */
export function proofCompletion(
  k: ProofKit,
  completePlain: string,
  at: string,
): string {
  const { r, fn, requests, requestRecord } = k;

  return `if coalesce(cardinality(v_req.${r("verification")}), 0) > 0 then
      update ${requests} x set ${r("status")} = 'awaiting_verification',
        ${r("verifyBy")} = ${at} + make_interval(secs => coalesce(v_req.${r("verificationTtl")}, ${String(VERIFY_TTL_SECONDS)}))
        where x.${r("id")} = v_req.${r("id")}
        returning * into v_req;
      ${requestRecord("signature_request.verification_started", "v_req", `, 'verification', to_jsonb(v_req.${r("verification")})`, false)}
      perform ${fn("complete_signature_request")}(v_req.${r("id")});
      select * into v_req from ${requests} x where x.${r("id")} = v_req.${r("id")};
    else
      ${completePlain}
    end if;`;
}
