SET local check_function_bodies = off;

CREATE TABLE "better_supabase"."http_requests" (
  "id"      bigint                   NOT NULL,
  "source"  text                     NOT NULL,
  "sent_at" timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "http_requests_pkey" PRIMARY KEY (id)
);

ALTER TABLE "better_supabase"."http_requests"
  ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION better_supabase.dispatch_workflow_deliveries (
  batch integer DEFAULT 20
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_url text;
  v_secret text;
  v_extra jsonb;
  v_job record;
  v_body jsonb;
  v_job_header text;
  v_count integer := 0;
  v_problem text;
  v_room integer;
begin
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.proname = 'http_post' and p.pronamespace = pg_catalog.to_regnamespace('net')
  ) then
    raise exception 'dispatch_workflow_deliveries needs pg_net: create extension pg_net, or deliver with the poll mode';
  end if;
  select ds.decrypted_secret into v_url from vault.decrypted_secrets ds where ds.name = 'workflow_flow_url';
  select ds.decrypted_secret into v_secret from vault.decrypted_secrets ds where ds.name = 'workflow_delivery_secret';
  if v_url is null or v_secret is null then
    raise exception 'Set the Vault secrets workflow_flow_url and workflow_delivery_secret before dispatching' using hint = 'WORKFLOW_DELIVERY_UNCONFIGURED';
  end if;
  -- Extra headers (a deployment protection bypass, for one) as a JSON object.
  select ds.decrypted_secret::jsonb into v_extra from vault.decrypted_secrets ds where ds.name = 'workflow_delivery_headers';
  if v_extra is not null and pg_catalog.jsonb_typeof(v_extra) <> 'object' then
    raise exception 'The Vault secret workflow_delivery_headers must be a JSON object of header names and values' using hint = 'WORKFLOW_DELIVERY_UNCONFIGURED';
  end if;
  -- Checked before claiming, so a refused URL leaves the jobs waiting.
  v_problem := better_supabase.http_url_problem(v_url);
  if v_problem is not null then
    raise exception 'The Vault secret workflow_flow_url is refused: %', v_problem
      using hint = 'WORKFLOW_DELIVERY_UNCONFIGURED',
        detail = 'List a local host in the Vault secret bsb_http_allow_hosts to send to it.';
  end if;
  v_room := least(greatest(coalesce(batch, 20), 1), better_supabase.http_capacity(1));
  if v_room < 1 then
    return 0;
  end if;
  for v_job in select * from "better_supabase"."claim_jobs"('workflow_deliveries', 60, v_room) loop
    v_body := coalesce(v_job.message -> 'payload', '{}'::jsonb);
    v_job_header := 'workflow_deliveries' || ':' || v_job.id::text || ':' || v_job.attempts::text;
    perform better_supabase.http_post(
      url := v_url,
      body := v_body,
      headers := coalesce(v_extra, '{}'::jsonb) || jsonb_build_object(
          'content-type', 'application/json',
          'x-bsb-job', v_job_header
        ),
      timeout_ms := 30000,
      source := 'workflow-sdk.dispatch_workflow_deliveries',
      signing_secret := v_secret,
      signing_id := v_job_header,
      max_wait_seconds := 1
    );
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_capacity (
  max_wait_seconds integer DEFAULT 1
)
  RETURNS integer
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_room integer := greatest(
    coalesce(nullif(pg_catalog.current_setting('pg_net.batch_size', true), '')::integer, 200), 1
  ) * greatest(coalesce(max_wait_seconds, 1), 1);
  v_backlog integer;
  v_queue regclass;
begin
  -- The table comes from a lookup, not a literal, so the function installs and
  -- passes plpgsql_check where pg_net is absent.
  v_queue := pg_catalog.to_regclass('net.http_request_queue');
  if v_queue is null then
    return v_room;
  end if;
  execute format('select count(*)::integer from (select 1 from %s limit $1) q', v_queue)
    into v_backlog using v_room;
  return greatest(v_room - v_backlog, 0);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_cleanup (
  batch integer DEFAULT 1000
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_count integer := 0;
  v_responses regclass;
begin
  v_responses := pg_catalog.to_regclass('net._http_response');
  if v_responses is not null then
    execute format($sql$
      with done as (
        select r.id
        from %1$s r
        join better_supabase.http_requests q on q.id = r.id
        where (r.error_msg is null and r.timed_out is not true and r.status_code < 400)
          or r.created < now() - interval '1 hour'
        limit $1
      ), gone as (
        delete from %1$s r using done where r.id = done.id returning r.id
      )
      delete from better_supabase.http_requests q using gone where q.id = gone.id
    $sql$, v_responses) using greatest(coalesce(batch, 1000), 1);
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_post (
  url              text,
  body             jsonb,
  headers          jsonb,
  timeout_ms       integer,
  source           text    DEFAULT 'better_supabase'::text,
  signing_secret   text    DEFAULT NULL::text,
  signing_id       text    DEFAULT NULL::text,
  max_wait_seconds integer DEFAULT 1,
  skip_on_reject   boolean DEFAULT false
)
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_body jsonb := coalesce(body, '{}'::jsonb);
  v_headers jsonb := headers;
  v_problem text;
  v_hint text;
  v_t text;
  v_id bigint;
  v_post regproc;
begin
  if timeout_ms is null or timeout_ms < 1 or timeout_ms > 60000 then
    v_problem := 'timeout_ms must be from 1 to 60000, not ' || coalesce(timeout_ms::text, 'null');
    v_hint := 'HTTP_POST_TIMEOUT';
  -- pg_net 0.20.4 crash-loops on a queued non-object (supabase/pg_net#350):
  -- keep this check until every supported pg_net validates headers itself.
  elsif v_headers is null or pg_catalog.jsonb_typeof(v_headers) <> 'object' then
    v_problem := 'headers must be a JSON object, not ' || coalesce(pg_catalog.jsonb_typeof(v_headers), 'null');
    v_hint := 'HTTP_POST_HEADERS';
  elsif exists (
    select 1 from pg_catalog.jsonb_each(v_headers) h
    where h.key !~ '^[!#$%&''*+.^_`|~0-9A-Za-z-]+$'
      or pg_catalog.jsonb_typeof(h.value) <> 'string'
      or (h.value #>> '{}') ~ '[\r\n]'
  ) then
    v_problem := 'each header needs a token name and a string value without line breaks';
    v_hint := 'HTTP_POST_HEADERS';
  else
    v_problem := better_supabase.http_url_problem(url);
    if v_problem is not null then
      v_problem := 'the URL is refused: ' || v_problem;
      v_hint := 'HTTP_POST_URL';
    else
      select p.oid::regproc into v_post
      from pg_catalog.pg_proc p
      where p.proname = 'http_post' and p.pronamespace = pg_catalog.to_regnamespace('net')
      limit 1;
      if v_post is null then
        v_problem := 'pg_net is not installed: create extension pg_net';
        v_hint := 'HTTP_POST_NO_PG_NET';
      elsif better_supabase.http_capacity(max_wait_seconds) < 1 then
        v_problem := 'pg_net already holds ' || greatest(coalesce(max_wait_seconds, 1), 1)
          || ' seconds of requests at pg_net.batch_size a second';
        v_hint := 'HTTP_POST_BACKLOG';
      end if;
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
  -- positional signature (supabase/pg_net#303); recheck the names then. The
  -- function comes from the lookup above, not a literal, so plpgsql_check passes
  -- where pg_net is not installed.
  execute format('select %s(url := $1, body := $2, headers := $3, timeout_milliseconds := $4)', v_post)
    into v_id using url, v_body, v_headers, timeout_ms;
  if v_id is not null then
    insert into better_supabase.http_requests (id, source) values (v_id, coalesce(source, 'better_supabase'))
    on conflict (id) do update set source = excluded.source, sent_at = now();
  end if;
  perform better_supabase.http_cleanup(100);
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_public_address (
  addr inet
)
  RETURNS boolean
  LANGUAGE plpgsql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
declare
  v_bytes bytea;
begin
  if addr is null then
    return false;
  end if;
  if pg_catalog.family(addr) = 4 then
    return not (addr <<= any (array['0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12', '192.0.0.0/24', '192.0.2.0/24', '192.168.0.0/16', '198.18.0.0/15', '198.51.100.0/24', '203.0.113.0/24', '224.0.0.0/4', '240.0.0.0/4']::inet[]));
  end if;
  v_bytes := pg_catalog.inet_send(pg_catalog.set_masklen(addr, 128));
  -- IPv4-mapped and NAT64 addresses carry an IPv4 address in their last 32
  -- bits, 6to4 in the 32 bits after 2002.
  if addr <<= '::ffff:0:0/96'::inet or addr <<= '64:ff9b::/96'::inet then
    return better_supabase.http_public_address((pg_catalog.get_byte(v_bytes, 16) || '.' || pg_catalog.get_byte(v_bytes, 17) || '.' || pg_catalog.get_byte(v_bytes, 18) || '.' || pg_catalog.get_byte(v_bytes, 19))::inet);
  end if;
  if addr <<= '2002::/16'::inet then
    return better_supabase.http_public_address((pg_catalog.get_byte(v_bytes, 6) || '.' || pg_catalog.get_byte(v_bytes, 7) || '.' || pg_catalog.get_byte(v_bytes, 8) || '.' || pg_catalog.get_byte(v_bytes, 9))::inet);
  end if;
  return not (addr <<= any (array['::/96', '64:ff9b:1::/48', '2001::/32', 'fc00::/7', 'fe80::/10', 'fec0::/10', 'ff00::/8', '2001:db8::/32', '100::/64']::inet[]));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_response (
  request_id bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_response jsonb;
  v_responses regclass;
begin
  v_responses := pg_catalog.to_regclass('net._http_response');
  if v_responses is null
    or not exists (select 1 from better_supabase.http_requests q where q.id = request_id) then
    return null;
  end if;
  execute format('delete from %s r where r.id = $1
    returning jsonb_build_object(''status'', r.status_code, ''content_type'', r.content_type,
      ''headers'', r.headers, ''body'', r.content, ''timed_out'', r.timed_out, ''error'', r.error_msg)', v_responses)
    into v_response using request_id;
  if v_response is not null then
    delete from better_supabase.http_requests q where q.id = request_id;
  end if;
  return v_response;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_tick()
  RETURNS bigint
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_url text;
  v_token text;
  v_id bigint;
begin
  -- Vault is looked up, not named, so plpgsql_check (supabase db lint) passes
  -- without it; http_post looks pg_net up by name.
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.proname = 'http_post' and p.pronamespace = pg_catalog.to_regnamespace('net')
  ) then
    raise exception 'the queue tick needs pg_net: create extension pg_net'
      using hint = 'QUEUE_TICK_NO_PG_NET';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is null then
    raise exception 'the queue tick reads its URL and token from Vault: create extension supabase_vault'
      using hint = 'QUEUE_TICK_NO_VAULT';
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_url using 'jobs_tick_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using 'jobs_tick_token';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets jobs_tick_url and jobs_tick_token';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := better_supabase.http_post(
    url := v_url,
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    ),
    timeout_ms := 55000,
    source := 'queue.http_tick',
    max_wait_seconds := 30,
    skip_on_reject := true
  );
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.http_url_problem (
  url text
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  if url ~ '[[:space:][:cntrl:]\\]' then
    return 'it contains a space, a control character or a backslash';
  end if;
  v_parts := pg_catalog.regexp_match(url, '^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)');
  v_authority := v_parts[2];
  if pg_catalog.strpos(v_authority, '@') > 0 then
    return 'it has credentials';
  end if;
  if v_authority like '[%' then
    v_host := pg_catalog.lower((pg_catalog.regexp_match(v_authority, '^\[([0-9A-Fa-f:.]+)\](?::[0-9]{1,5})?$'))[1]);
  else
    v_host := pg_catalog.regexp_replace(
      pg_catalog.lower((pg_catalog.regexp_match(v_authority, '^([^:]+)(?::[0-9]{1,5})?$'))[1]),
      '\.$',
      ''
    );
    if v_host !~ '^[a-z0-9_-]+(\.[a-z0-9_-]+)*$' then
      v_host := null;
    end if;
  end if;
  if v_host is null then
    return 'its host is not valid';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is not null then
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
      into v_allow using 'bsb_http_allow_hosts';
  end if;
  if v_allow is not null and v_host = any (
    pg_catalog.regexp_split_to_array(pg_catalog.lower(pg_catalog.regexp_replace(v_allow, '[][]', '', 'g')), '[\s,]+')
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
  elsif v_host ~ '(^|\.)(0x[0-9a-f]*|[0-9]+)$' then
    if v_host !~ '^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$' then
      return 'its host ends in a number but is not a dotted decimal IPv4 address';
    end if;
    v_addr := v_host::inet;
  elsif v_host ~ '(^|\.)(localhost|local|internal|home\.arpa)$' or pg_catalog.strpos(v_host, '.') = 0 then
    return 'its host is a local name';
  else
    return null;
  end if;
  if not better_supabase.http_public_address(v_addr) then
    return 'its host is a private address';
  end if;
  return null;
end;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."http_capacity"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."http_capacity"(integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."http_cleanup"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."http_cleanup"(integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."http_post"(text, jsonb, jsonb, integer, text, text, text, integer, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."http_post"(text, jsonb, jsonb, integer, text, text, text, integer, boolean) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."http_public_address"(inet) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."http_public_address"(inet) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."http_response"(bigint) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."http_response"(bigint) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."http_url_problem"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."http_url_problem"(text) TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."http_requests" TO "service_role";
