/**
 * `better_supabase.http_post`, the one way generated SQL sends HTTP through
 * pg_net (ADR 1309). The queue tick, the Workflow SDK delivery, the cache
 * notifications and both embedding drains call it instead of `net.http_post`.
 *
 * It refuses, before anything reaches `net.http_request_queue`, headers that
 * are not a JSON object of string values (the pg_net 0.20.4 worker restarts
 * once a second on such a row until it is deleted), a timeout above
 * {@link HTTP_MAX_TIMEOUT_MS}, a URL the `publicUrl({ resolve: false })` policy
 * refuses, and a request that would wait longer than `max_wait_seconds` behind
 * the queue, which pg_net sends at `pg_net.batch_size` requests a second. It
 * signs with HMAC on request, records its request ids and deletes their
 * response rows once they are no longer needed, and looks `net.http_post` up by
 * name so the SQL installs without pg_net.
 */
import { sqlString } from "../core/template.ts";

/** The schema-qualified helper every caller uses. */
export const HTTP_POST_FUNCTION = "better_supabase.http_post";

/**
 * The Vault secret with the hosts `http_post` sends to without the URL policy,
 * comma or space separated: `publicUrl()`'s `allowHosts`, for example
 * `127.0.0.1` for a listener on a local stack.
 */
export const HTTP_ALLOW_HOSTS_SECRET = "bsb_http_allow_hosts";

/**
 * The longest timeout `http_post` accepts. pg_net sends a batch and waits for
 * all of it, so one slow request delays every request queued behind it by up to
 * its timeout. The queue tick needs 55 seconds (see `HTTP_TICK`).
 */
export const HTTP_MAX_TIMEOUT_MS = 60_000;

/** Pg_net's own default timeout, which three callers relied on before 0.102. */
export const PG_NET_DEFAULT_TIMEOUT_MS = 5000;

/** Failed responses stay this long for doctor BS242 to read. */
const FAILED_RESPONSE_RETENTION = "1 hour";

/**
 * The IPv4 ranges `publicUrl()` refuses, as CIDR blocks: the same list as
 * `PRIVATE_V4` in `blocks/webhooks/url-policy.ts`, which a test compares.
 */
export const PRIVATE_V4_CIDRS: readonly string[] = [
  "0.0.0.0/8",
  "10.0.0.0/8",
  "100.64.0.0/10",
  "127.0.0.0/8",
  "169.254.0.0/16",
  "172.16.0.0/12",
  "192.0.0.0/24",
  "192.0.2.0/24",
  "192.168.0.0/16",
  "198.18.0.0/15",
  "198.51.100.0/24",
  "203.0.113.0/24",
  "224.0.0.0/4",
  "240.0.0.0/4",
];

/**
 * IPv6 ranges `publicUrl()` refuses outright. The IPv4-mapped, NAT64 and 6to4
 * ranges are checked through the IPv4 address they carry instead.
 */
export const PRIVATE_V6_CIDRS: readonly string[] = [
  "::/96",
  "64:ff9b:1::/48",
  "2001::/32",
  "fc00::/7",
  "fe80::/10",
  "fec0::/10",
  "ff00::/8",
  "2001:db8::/32",
  "100::/64",
];

/** The functions this file defines, for the prelude's list. */
export const HTTP_FUNCTIONS: readonly string[] = [
  "http_public_address",
  "http_url_problem",
  "http_capacity",
  "http_cleanup",
  "http_response",
  "http_post",
];

const cidrs = (list: readonly string[]): string =>
  `array[${list.map(sqlString).join(", ")}]::inet[]`;

// The address bytes of inet_send start at offset 4 (family, bits, is_cidr,
// length come first).
const v4At = (offset: number): string =>
  `(${[0, 1, 2, 3]
    .map((n) => `pg_catalog.get_byte(v_bytes, ${String(offset + 4 + n)})`)
    .join(" || '.' || ")})::inet`;

const PUBLIC_ADDRESS = `-- Whether an address is reachable on the public internet, as isPublicAddress
-- in better-supabase/blocks/webhooks decides it.
create or replace function better_supabase.http_public_address(addr inet)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_bytes bytea;
begin
  if addr is null then
    return false;
  end if;
  if pg_catalog.family(addr) = 4 then
    return not (addr <<= any (${cidrs(PRIVATE_V4_CIDRS)}));
  end if;
  v_bytes := pg_catalog.inet_send(pg_catalog.set_masklen(addr, 128));
  -- IPv4-mapped and NAT64 addresses carry an IPv4 address in their last 32
  -- bits, 6to4 in the 32 bits after 2002.
  if addr <<= '::ffff:0:0/96'::inet or addr <<= '64:ff9b::/96'::inet then
    return better_supabase.http_public_address(${v4At(12)});
  end if;
  if addr <<= '2002::/16'::inet then
    return better_supabase.http_public_address(${v4At(2)});
  end if;
  return not (addr <<= any (${cidrs(PRIVATE_V6_CIDRS)}));
end;
$$;`;

const URL_PROBLEM = `-- Why http_post refuses a URL, or null when it may send to it. The policy of
-- publicUrl({ resolve: false }): HTTPS, no credentials, no local host name, no
-- private address literal, unless the host is listed in the Vault secret
-- ${HTTP_ALLOW_HOSTS_SECRET}. A host whose last label is a number must be a
-- dotted decimal IPv4 address, because curl reads 127.1 or 0x7f.1 as one.
-- There is no DNS lookup and pg_net follows redirects, so a public name that
-- resolves or redirects to a private address still passes.
create or replace function better_supabase.http_url_problem(url text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_parts text[];
  v_authority text;
  v_host text;
  v_allow text;
  v_addr inet;
begin
  if url is null or url !~ '^[A-Za-z][A-Za-z0-9+.-]*://' then
    return 'it is not an absolute URL';
  end if;
  if url ~ '[[:space:][:cntrl:]\\\\]' then
    return 'it contains a space, a control character or a backslash';
  end if;
  v_parts := pg_catalog.regexp_match(url, '^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)');
  v_authority := v_parts[2];
  if pg_catalog.strpos(v_authority, '@') > 0 then
    return 'it has credentials';
  end if;
  if v_authority like '[%' then
    v_host := pg_catalog.lower((pg_catalog.regexp_match(v_authority, '^\\[([0-9A-Fa-f:.]+)\\](?::[0-9]{1,5})?$'))[1]);
  else
    v_host := pg_catalog.regexp_replace(
      pg_catalog.lower((pg_catalog.regexp_match(v_authority, '^([^:]+)(?::[0-9]{1,5})?$'))[1]),
      '\\.$',
      ''
    );
    if v_host !~ '^[a-z0-9_-]+(\\.[a-z0-9_-]+)*$' then
      v_host := null;
    end if;
  end if;
  if v_host is null then
    return 'its host is not valid';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is not null then
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
      into v_allow using ${sqlString(HTTP_ALLOW_HOSTS_SECRET)};
  end if;
  if v_allow is not null and v_host = any (
    pg_catalog.regexp_split_to_array(pg_catalog.lower(pg_catalog.regexp_replace(v_allow, '[][]', '', 'g')), '[\\s,]+')
  ) then
    return null;
  end if;
  if pg_catalog.lower(v_parts[1]) <> 'https' then
    return 'it is not https';
  end if;
  if v_authority like '[%' then
    if v_host !~ ':' then
      return 'its host is not valid';
    end if;
    begin
      v_addr := v_host::inet;
    exception when others then
      return 'its host is not valid';
    end;
  elsif v_host ~ '(^|\\.)(0x[0-9a-f]*|[0-9]+)$' then
    if v_host !~ '^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$' then
      return 'its host ends in a number but is not a dotted decimal IPv4 address';
    end if;
    v_addr := v_host::inet;
  elsif v_host ~ '(^|\\.)(localhost|local|internal|home\\.arpa)$' or pg_catalog.strpos(v_host, '.') = 0 then
    return 'its host is a local name';
  else
    return null;
  end if;
  if not better_supabase.http_public_address(v_addr) then
    return 'its host is a private address';
  end if;
  return null;
end;
$$;`;

const CAPACITY = `-- How many more requests pg_net can take so that the last one waits at most
-- max_wait_seconds: pg_net sends pg_net.batch_size requests, then sleeps a
-- second, so a backlog of n waits n / batch_size seconds. Without pg_net
-- there is no backlog to measure.
create or replace function better_supabase.http_capacity(max_wait_seconds integer default 1)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_room integer := greatest(
    coalesce(nullif(pg_catalog.current_setting('pg_net.batch_size', true), '')::integer, 200), 1
  ) * greatest(coalesce(max_wait_seconds, 1), 1);
  v_backlog integer;
begin
  if pg_catalog.to_regclass('net.http_request_queue') is null then
    return v_room;
  end if;
  -- format() keeps plpgsql_check from resolving pg_net's tables when pg_net is absent.
  execute format('select count(*)::integer from (select 1 from %I.http_request_queue limit $1) q', 'net')
    into v_backlog using v_room;
  return greatest(v_room - v_backlog, 0);
end;
$$;`;

const CLEANUP = `-- Deletes up to batch response rows of http_post's own requests: successful
-- ones at once, failed ones after ${FAILED_RESPONSE_RETENTION} (doctor BS242 reads them), and forgets
-- requests a day old whose response pg_net's TTL removed. pg_net deletes
-- expired rows only while its worker is awake. Returns the responses deleted.
create or replace function better_supabase.http_cleanup(batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
begin
  if pg_catalog.to_regclass('net._http_response') is not null then
    execute format($sql$
      with done as (
        select r.id
        from %I._http_response r
        join better_supabase.http_requests q on q.id = r.id
        where (r.error_msg is null and r.timed_out is not true and r.status_code < 400)
          or r.created < now() - interval '${FAILED_RESPONSE_RETENTION}'
        limit $1
      ), gone as (
        delete from %I._http_response r using done where r.id = done.id returning r.id
      )
      delete from better_supabase.http_requests q using gone where q.id = gone.id
    $sql$, 'net', 'net') using greatest(coalesce(batch, 1000), 1);
    get diagnostics v_count = row_count;
  end if;
  delete from better_supabase.http_requests q
  where q.id in (
    select o.id from better_supabase.http_requests o
    where o.sent_at < now() - interval '1 day'
    order by o.id
    limit greatest(coalesce(batch, 1000), 1)
  );
  return v_count;
end;
$$;`;

const RESPONSE = `-- The response to one of http_post's requests, deleted as it is read: null
-- while pg_net has not answered, and for a request http_post did not send.
create or replace function better_supabase.http_response(request_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_response jsonb;
begin
  if pg_catalog.to_regclass('net._http_response') is null
    or not exists (select 1 from better_supabase.http_requests q where q.id = request_id) then
    return null;
  end if;
  execute format('delete from %I._http_response r where r.id = $1
    returning jsonb_build_object(''status'', r.status_code, ''content_type'', r.content_type,
      ''headers'', r.headers, ''body'', r.content, ''timed_out'', r.timed_out, ''error'', r.error_msg)', 'net')
    into v_response using request_id;
  if v_response is not null then
    delete from better_supabase.http_requests q where q.id = request_id;
  end if;
  return v_response;
end;
$$;`;

const POST = `-- Queues a POST with pg_net and returns its request id. timeout_ms has no
-- default: pg_net sends a batch at a time, so a slow request holds back every
-- request behind it. With signing_secret it adds x-bsb-signature:
-- t=<unix seconds>,v1=hex(hmac_sha256(t.[signing_id.]body)). With
-- skip_on_reject a refused request returns null with a warning (for a trigger
-- that must not fail the write); otherwise it raises with a hint
-- HTTP_POST_TIMEOUT, HTTP_POST_HEADERS, HTTP_POST_URL, HTTP_POST_NO_PG_NET or
-- HTTP_POST_BACKLOG.
create or replace function better_supabase.http_post(
  url text,
  body jsonb,
  headers jsonb,
  timeout_ms integer,
  source text default 'better_supabase',
  signing_secret text default null,
  signing_id text default null,
  max_wait_seconds integer default 1,
  skip_on_reject boolean default false
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_body jsonb := coalesce(body, '{}'::jsonb);
  v_headers jsonb := headers;
  v_problem text;
  v_hint text;
  v_t text;
  v_id bigint;
begin
  if timeout_ms is null or timeout_ms < 1 or timeout_ms > ${String(HTTP_MAX_TIMEOUT_MS)} then
    v_problem := 'timeout_ms must be from 1 to ${String(HTTP_MAX_TIMEOUT_MS)}, not ' || coalesce(timeout_ms::text, 'null');
    v_hint := 'HTTP_POST_TIMEOUT';
  -- pg_net 0.20.4 crash-loops on a queued non-object (supabase/pg_net#350):
  -- keep this check until every supported pg_net validates headers itself.
  elsif v_headers is null or pg_catalog.jsonb_typeof(v_headers) <> 'object' then
    v_problem := 'headers must be a JSON object, not ' || coalesce(pg_catalog.jsonb_typeof(v_headers), 'null');
    v_hint := 'HTTP_POST_HEADERS';
  elsif exists (
    select 1 from pg_catalog.jsonb_each(v_headers) h
    where h.key !~ '^[!#$%&''*+.^_\`|~0-9A-Za-z-]+$'
      or pg_catalog.jsonb_typeof(h.value) <> 'string'
      or (h.value #>> '{}') ~ '[\\r\\n]'
  ) then
    v_problem := 'each header needs a token name and a string value without line breaks';
    v_hint := 'HTTP_POST_HEADERS';
  else
    v_problem := better_supabase.http_url_problem(url);
    if v_problem is not null then
      v_problem := 'the URL is refused: ' || v_problem;
      v_hint := 'HTTP_POST_URL';
    elsif not exists (
      select 1 from pg_catalog.pg_proc p
      where p.proname = 'http_post' and p.pronamespace = pg_catalog.to_regnamespace('net')
    ) then
      v_problem := 'pg_net is not installed: create extension pg_net';
      v_hint := 'HTTP_POST_NO_PG_NET';
    elsif better_supabase.http_capacity(max_wait_seconds) < 1 then
      v_problem := 'pg_net already holds ' || greatest(coalesce(max_wait_seconds, 1), 1)
        || ' seconds of requests at pg_net.batch_size a second';
      v_hint := 'HTTP_POST_BACKLOG';
    end if;
  end if;
  if v_problem is not null then
    if skip_on_reject then
      raise warning '% skipped a request: %', coalesce(source, 'http_post'), v_problem using hint = v_hint;
      return null;
    end if;
    case v_hint
      when 'HTTP_POST_TIMEOUT' then
        raise exception '%', v_problem using errcode = '22023', hint = 'HTTP_POST_TIMEOUT';
      when 'HTTP_POST_HEADERS' then
        raise exception '%', v_problem using errcode = '22023', hint = 'HTTP_POST_HEADERS';
      when 'HTTP_POST_URL' then
        raise exception '%', v_problem using errcode = '22023', hint = 'HTTP_POST_URL';
      when 'HTTP_POST_NO_PG_NET' then
        raise exception '%', v_problem using errcode = '55000', hint = 'HTTP_POST_NO_PG_NET';
      else
        raise exception '%', v_problem using errcode = '55000', hint = 'HTTP_POST_BACKLOG';
    end case;
  end if;
  if signing_secret is not null then
    v_t := pg_catalog.floor(extract(epoch from now()))::bigint::text;
    v_headers := v_headers || pg_catalog.jsonb_build_object(
      'x-bsb-signature',
      't=' || v_t || ',v1=' || pg_catalog.encode(
        extensions.hmac(v_t || '.' || coalesce(signing_id || '.', '') || v_body::text, signing_secret, 'sha256'),
        'hex'
      )
    );
  end if;
  -- Named arguments, so the call survives pg_net 0.21.0 dropping the
  -- positional signature (supabase/pg_net#303); recheck the names then. format() keeps
  -- plpgsql_check from resolving net.http_post where pg_net is not installed.
  execute format('select %I.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := $4)', 'net')
    into v_id using url, v_body, v_headers, timeout_ms;
  if v_id is not null then
    insert into better_supabase.http_requests (id, source) values (v_id, coalesce(source, 'better_supabase'))
    on conflict (id) do update set source = excluded.source, sent_at = now();
  end if;
  perform better_supabase.http_cleanup(100);
  return v_id;
end;
$$;`;

const SIGNATURES = [
  "http_public_address(inet)",
  "http_url_problem(text)",
  "http_capacity(integer)",
  "http_cleanup(integer)",
  "http_response(bigint)",
  "http_post(text, jsonb, jsonb, integer, text, text, text, integer, boolean)",
];

export interface HttpHelperSqlOptions {
  /**
   * `create table if not exists`, for SQL that runs as a migration and may meet
   * a table an earlier run created. A declarative schema file leaves it out.
   */
  readonly rerunnable: boolean;
}

/** The helper, its request table and its grants, all service-only. */
export function httpHelperSql(options: HttpHelperSqlOptions): string {
  const create = options.rerunnable
    ? "create table if not exists"
    : "create table";

  return `-- The pg_net requests better_supabase.http_post sent, so it deletes only its
-- own response rows.
${create} better_supabase.http_requests (
  id bigint primary key,
  source text not null,
  sent_at timestamptz not null default now()
);
alter table better_supabase.http_requests enable row level security;
revoke all on better_supabase.http_requests from public, anon, authenticated;
grant select on better_supabase.http_requests to service_role;

${PUBLIC_ADDRESS}

${URL_PROBLEM}

${CAPACITY}

${CLEANUP}

${RESPONSE}

${POST}

${SIGNATURES.map(
  (
    signature,
  ) => `revoke execute on function better_supabase.${signature} from public, anon, authenticated;
grant execute on function better_supabase.${signature} to service_role;`,
).join("\n")}`;
}

export interface HttpPostCall {
  /** SQL expressions for the URL, the jsonb body and the jsonb headers. */
  readonly url: string;
  readonly body: string;
  readonly headers: string;
  /** Required: from 1 to {@link HTTP_MAX_TIMEOUT_MS}. */
  readonly timeoutMs: number;
  /** Who sends it, recorded with the request id and named in warnings. */
  readonly source: string;
  /** SQL expressions for the HMAC secret and the signed id. */
  readonly signingSecret?: string;
  readonly signingId?: string;
  readonly maxWaitSeconds?: number;
  readonly skipOnReject?: boolean;
}

/** A call of `better_supabase.http_post` with named arguments. */
export function httpPostCall(call: HttpPostCall): string {
  if (
    !Number.isInteger(call.timeoutMs) ||
    call.timeoutMs < 1 ||
    call.timeoutMs > HTTP_MAX_TIMEOUT_MS
  ) {
    throw new RangeError(
      `http_post timeouts are whole milliseconds from 1 to ${String(HTTP_MAX_TIMEOUT_MS)}, not ${String(call.timeoutMs)}`,
    );
  }

  const args = [
    `url := ${call.url}`,
    `body := ${call.body}`,
    `headers := ${call.headers}`,
    `timeout_ms := ${String(call.timeoutMs)}`,
    `source := ${sqlString(call.source)}`,
    ...(call.signingSecret === undefined
      ? []
      : [`signing_secret := ${call.signingSecret}`]),
    ...(call.signingId === undefined
      ? []
      : [`signing_id := ${call.signingId}`]),
    ...(call.maxWaitSeconds === undefined
      ? []
      : [`max_wait_seconds := ${String(call.maxWaitSeconds)}`]),
    ...(call.skipOnReject === true ? ["skip_on_reject := true"] : []),
  ];

  return `${HTTP_POST_FUNCTION}(\n    ${args.join(",\n    ")}\n  )`;
}
