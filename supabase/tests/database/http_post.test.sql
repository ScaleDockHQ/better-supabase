-- better_supabase.http_post, the pg_net helper every generated caller uses
-- (ADR 1309). It refuses what would crash or stall the pg_net worker before
-- anything reaches net.http_request_queue, signs on request, paces to
-- pg_net.batch_size and deletes its own response rows. The transaction rolls
-- back, so the pg_net worker never sees a row.
begin;
select plan(42);

drop extension if exists pg_net;

-- Without pg_net

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{}', 1000) $$,
  '55000',
  'pg_net is not installed: create extension pg_net',
  'without pg_net it raises'
);

select is(
  better_supabase.http_post('https://example.com/hook', '{}', '{}', 1000, skip_on_reject := true),
  null,
  'without pg_net skip_on_reject returns null'
);

select is(
  better_supabase.http_capacity(1),
  200,
  'without pg_net the whole batch is free'
);

create extension pg_net;

-- Headers: a non-object value crash-loops the pg_net 0.20.4 worker

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '[1, 2]', 1000) $$,
  '22023',
  'headers must be a JSON object, not array',
  'an array of headers is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '"x"', 1000) $$,
  '22023',
  'headers must be a JSON object, not string',
  'a string of headers is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', null, 1000) $$,
  '22023',
  'headers must be a JSON object, not null',
  'null headers are refused'
);

-- A run-time value, as a caller reads it from a Vault secret or a setting.
select set_config('bsb_test.headers', '[{"x": "y"}]', true);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', current_setting('bsb_test.headers')::jsonb, 1000) $$,
  '22023',
  'headers must be a JSON object, not array',
  'a non-object read at run time is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{"x-a": null}', 1000) $$,
  '22023',
  'each header needs a token name and a string value without line breaks',
  'a null header value is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{"x-a": 1}', 1000) $$,
  '22023',
  'each header needs a token name and a string value without line breaks',
  'a number header value is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', jsonb_build_object('x-a', E'v\r\nx-b: w'), 1000) $$,
  '22023',
  'each header needs a token name and a string value without line breaks',
  'a header value with a line break is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{"x a": "v"}', 1000) $$,
  '22023',
  'each header needs a token name and a string value without line breaks',
  'a header name that is not a token is refused'
);

select is(
  better_supabase.http_post('https://example.com/hook', '{}', '[1]', 1000, skip_on_reject := true),
  null,
  'skip_on_reject returns null for bad headers'
);

select is(
  (select count(*)::int from net.http_request_queue),
  0,
  'no refused request reached net.http_request_queue'
);

-- Timeout

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{}') $$,
  '42883',
  null,
  'a call without a timeout does not resolve'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{}', 0) $$,
  '22023',
  'timeout_ms must be from 1 to 60000, not 0',
  'a zero timeout is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{}', 60001) $$,
  '22023',
  'timeout_ms must be from 1 to 60000, not 60001',
  'a timeout above a minute is refused'
);

-- URL policy: publicUrl({ resolve: false })

select throws_ok(
  $$ select better_supabase.http_post('http://example.com/hook', '{}', '{}', 1000) $$,
  '22023',
  'the URL is refused: it is not https',
  'http is refused'
);

select throws_ok(
  $$ select better_supabase.http_post('https://169.254.169.254/latest', '{}', '{}', 1000) $$,
  '22023',
  'the URL is refused: its host is a private address',
  'a link-local address is refused'
);

select is(
  better_supabase.http_url_problem('https://user:pw@example.com/'),
  'it has credentials',
  'credentials are refused'
);

select is(
  better_supabase.http_url_problem('https://127.1/'),
  'its host ends in a number but is not a dotted decimal IPv4 address',
  'a shortened IPv4 address is refused'
);

select is(
  better_supabase.http_url_problem('https://api.internal/'),
  'its host is a local name',
  'a local name is refused'
);

select is(
  better_supabase.http_url_problem('https://[::ffff:10.0.0.1]/'),
  'its host is a private address',
  'an IPv4-mapped private address is refused'
);

select is(
  better_supabase.http_url_problem('https://[2002:808:808::1]/'),
  null,
  'a 6to4 address of a public IPv4 address passes'
);

select is(
  better_supabase.http_url_problem('http://127.0.0.1:54321/hook'),
  'it is not https',
  'a local listener is refused until it is allowed'
);

select vault.create_secret('127.0.0.1, localhost', 'bsb_http_allow_hosts');

select is(
  better_supabase.http_url_problem('http://127.0.0.1:54321/hook'),
  null,
  'a host in bsb_http_allow_hosts skips the policy, as allowHosts does'
);

-- A request that passes

select isnt(
  better_supabase.http_post(
    'https://example.com/hook', '{"a": 1}', '{"content-type": "application/json"}', 2500, 'pgtap'
  ),
  null,
  'a valid request returns its pg_net id'
);

select results_eq(
  $$ select url, headers, timeout_milliseconds from net.http_request_queue $$,
  $$ values ('https://example.com/hook'::text, '{"content-type": "application/json"}'::jsonb, 2500) $$,
  'it queues the URL, the object headers and the timeout'
);

select is(
  (select source from better_supabase.http_requests r join net.http_request_queue q on q.id = r.id),
  'pgtap',
  'it records its request id with the source'
);

-- Signing

select better_supabase.http_post(
  'https://example.com/signed', '{"b": 2}', '{}', 1000,
  signing_secret := 'shh', signing_id := 'jobs:1:1'
);

select is(
  (
    select q.headers ->> 'x-bsb-signature'
    from net.http_request_queue q where q.url = 'https://example.com/signed'
  ),
  (
    select 't=' || t || ',v1=' || encode(extensions.hmac(t || '.jobs:1:1.' || '{"b": 2}'::jsonb::text, 'shh', 'sha256'), 'hex')
    from (select floor(extract(epoch from now()))::bigint::text as t) s
  ),
  'x-bsb-signature is t=<unix>,v1=hex(hmac_sha256(t.id.body))'
);

-- Pacing: pg_net sends pg_net.batch_size requests a second

insert into net.http_request_queue (method, url, headers, body, timeout_milliseconds)
select 'POST', 'https://example.com/backlog', '{}', null, 1000 from generate_series(1, 198);

select is(better_supabase.http_capacity(1), 0, 'a full batch leaves no room in one second');
select is(better_supabase.http_capacity(2), 200, 'a second second has room for one more batch');

select throws_ok(
  $$ select better_supabase.http_post('https://example.com/hook', '{}', '{}', 1000) $$,
  '55000',
  'pg_net already holds 1 seconds of requests at pg_net.batch_size a second',
  'a request that would wait more than max_wait_seconds is refused'
);

select is(
  better_supabase.http_post('https://example.com/hook', '{}', '{}', 1000, skip_on_reject := true),
  null,
  'skip_on_reject returns null on a backlog'
);

select isnt(
  better_supabase.http_post('https://example.com/hook', '{}', '{}', 1000, max_wait_seconds := 2),
  null,
  'a longer max_wait_seconds accepts it'
);

-- Response rows: its own are deleted once no longer needed, others stay

insert into better_supabase.http_requests (id, source) values (-1, 'pgtap'), (-2, 'pgtap'), (-3, 'pgtap'), (-5, 'pgtap');
insert into net._http_response (id, status_code, content, timed_out, error_msg, created) values
  (-1, 200, 'ok', false, null, now()),
  (-2, 500, 'boom', false, null, now()),
  (-3, 500, 'old', false, null, now() - interval '2 hours'),
  (-4, 200, 'not ours', false, null, now()),
  (-5, 200, 'read me', false, null, now());

select is(
  better_supabase.http_response(-5) ->> 'body',
  'read me',
  'http_response returns a response'
);

select is(
  (select count(*)::int from net._http_response where id = -5),
  0,
  'and deletes it as it reads it'
);

select is(
  better_supabase.http_response(-4),
  null,
  'http_response does not read a request it did not send'
);

select is(better_supabase.http_cleanup(), 2, 'http_cleanup deletes two rows');

select results_eq(
  $$ select id from net._http_response where id < 0 order by id $$,
  $$ values (-4::bigint), (-2::bigint) $$,
  'it keeps the recent failure and the row it did not send, and deletes the success and the old failure'
);

-- Privileges

select ok(
  not has_function_privilege('anon', 'better_supabase.http_post(text, jsonb, jsonb, integer, text, text, text, integer, boolean)', 'execute')
    and not has_function_privilege('authenticated', 'better_supabase.http_post(text, jsonb, jsonb, integer, text, text, text, integer, boolean)', 'execute'),
  'anon and authenticated cannot call http_post'
);

select ok(
  has_function_privilege('service_role', 'better_supabase.http_post(text, jsonb, jsonb, integer, text, text, text, integer, boolean)', 'execute'),
  'the service role can'
);

select ok(
  not has_table_privilege('authenticated', 'better_supabase.http_requests', 'select'),
  'authenticated cannot read the request ids'
);

select * from finish();
rollback;
