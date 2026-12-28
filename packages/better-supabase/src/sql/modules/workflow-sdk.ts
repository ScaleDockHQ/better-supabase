import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import {
  WORKFLOW_PRINCIPAL_KINDS,
  WORKFLOW_SDK_ENGINE,
} from "../../workflow-sdk/engine.ts";
import {
  HTTP_ALLOW_HOSTS_SECRET,
  HTTP_MAX_TIMEOUT_MS,
  httpPostCall,
} from "../http-post-call.ts";
import { requireTouched } from "../record-guard.ts";
import { schemaPreamble } from "../shared.ts";
import {
  EVE_SERVICE_FUNCTIONS,
  eveContract,
  eveProjectionSql,
  eveTablesSql,
  EVE_TABLES,
} from "./eve.ts";
import { OPERATIONS } from "./permissions-model.ts";
import {
  WORLD_POSTGRES_DDL,
  WORLD_POSTGRES_VERSION,
} from "./workflow-sdk-world-ddl.generated.ts";

export const WORKFLOW_DELIVERY_MODES = [
  "poll",
  "pg_net",
  "vercel-queue",
] as const;

export type WorkflowDeliveryMode = (typeof WORKFLOW_DELIVERY_MODES)[number];

/** The Vault secret names the pg_net dispatcher reads. */
export const WORKFLOW_VAULT_SECRETS = {
  flowUrl: "workflow_flow_url",
  deliverySecret: "workflow_delivery_secret",
  deliveryHeaders: "workflow_delivery_headers",
  encryptionKey: "workflow_encryption_key",
  encryptionKeys: "workflow_encryption_keys",
} as const;

export const WORKFLOW_DELIVERY_QUEUE = "workflow_deliveries";

/**
 * The schema whose `add_job` stands in for Graphile Worker's (see
 * `workflow_purge_backstops`).
 */
export const WORKFLOW_GRAPHILE_SCHEMA = "workflow";

function deliveryModeOf(ctx: BlockSqlContext): WorkflowDeliveryMode {
  const mode = ctx.text("delivery", "poll");

  const found = WORKFLOW_DELIVERY_MODES.find((known) => known === mode);

  if (found === undefined) {
    throw new TypeError(
      `blocks["workflow-sdk"].options.delivery must be "poll", "pg_net" or "vercel-queue", got "${mode}"`,
    );
  }

  return found;
}

const IDENT = /^[a-z_][a-z0-9_]{0,40}$/;

function deliveryQueueOf(ctx: BlockSqlContext): string {
  const queue = ctx.text("queue", WORKFLOW_DELIVERY_QUEUE);

  if (!IDENT.test(queue)) {
    throw new TypeError(
      `blocks["workflow-sdk"].options.queue: "${queue}" is not a queue name`,
    );
  }

  return queue;
}

/** The tables the World's DDL and this module create in the `workflow` schema. */
function workflowTables(): string[] {
  const names = new Set<string>([
    "workflow_run_keys",
    "workflow_purge_backstops",
    ...EVE_TABLES,
  ]);

  for (const match of WORLD_POSTGRES_DDL.matchAll(
    /create table (?:if not exists )?workflow\.(\w+)/gu,
  )) {
    names.add(match[1]!);
  }

  return [...names].toSorted();
}

/**
 * The sequences behind the `serial` columns of the World's tables, as
 * `<table>_<column>_seq`, so the service role's grants name each one.
 */
function workflowSequences(): string[] {
  return [
    ...WORLD_POSTGRES_DDL.matchAll(
      /create table (?:if not exists )?workflow\.(\w+) \(([\s\S]*?)\n\);/gu,
    ),
  ]
    .flatMap(([, table = "", body = ""]) =>
      [...body.matchAll(/"(\w+)" (?:big|small)?serial\b/gu)].map(
        ([, column = ""]) => `${table}_${column}_seq`,
      ),
    )
    .toSorted();
}

/** Row level security and the service role's grants, one set per table. */
function workflowTableAccess(): string {
  return workflowTables()
    .map(
      (table) => `alter table workflow.${table} enable row level security;
revoke all on workflow.${table} from public, anon, authenticated;
grant all on workflow.${table} to service_role;`,
    )
    .join("\n");
}

const PRINCIPAL_KINDS = WORKFLOW_PRINCIPAL_KINDS.map((kind) =>
  sqlString(kind),
).join(", ");

/** The key row of a tenant; a start without a tenant uses the `''` slot. */
const RUN_KEY_ROW = "k.tenant_id = coalesce(tenant, '') and k.key = run_key";

/** The functions only the service role calls, with their argument types. */
const SERVICE_FUNCTIONS: readonly (readonly [string, string])[] = [
  ["workflow_claim_run_key", "text, text, interval"],
  ["workflow_set_run_key", "text, text, text"],
  ["workflow_release_run_key", "text, text"],
  ["workflow_purge_runs", "interval, text[], integer, boolean"],
  ["workflow_purge_backstops", "integer"],
  ["workflow_open_hooks", "text, text, integer"],
  ...EVE_SERVICE_FUNCTIONS,
];

// dispatch_workflow_deliveries pushes due messages with pg_net and an HMAC
// signature. Workaround for Supabase discussion #54447: switch to Queues push
// delivery once it posts with a Standard Webhooks signature and retries.
function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);
  const workflows = ctx.of("workflows");
  const record = workflows.fn("record_workflow_run");
  const runKey = workflows.permission("run", OPERATIONS["workflows.run"]);
  const claimJobs = ctx.of("queue").fn("claim_jobs");
  const id = ctx.idType;
  const queue = sqlString(deliveryQueueOf(ctx));
  const batch = Math.max(1, Math.trunc(ctx.number("batch", 20)));

  // pg_net holds back every request queued behind a slow one, so http_post
  // caps the timeout at a minute.
  const timeout = Math.min(
    HTTP_MAX_TIMEOUT_MS,
    Math.max(1000, Math.trunc(ctx.number("timeout", 30_000))),
  );

  const lease = Math.ceil(timeout / 1000) + 30;
  const mirror = ctx.trigger("workflow_sdk_runs_mirror");

  return `${schemaPreamble(ctx)}
-- The Workflow SDK World's tables (@workflow/world-postgres ${WORLD_POSTGRES_VERSION}).
-- Only the service role reads them: the app reads runs from workflow_runs in
-- the workflows module.
${WORLD_POSTGRES_DDL}
-- One row per tenant and start idempotency key: startFor claims the key before
-- it starts a run, so two concurrent starts with one key start one run, and
-- two tenants can use the same key. tenant_id is the bsb.tenant attribute of
-- the run, or '' for a start without a tenant, so those share one slot per
-- key. run_id is null while the start that claimed it is still running.
create table if not exists workflow.workflow_run_keys (
  tenant_id text not null default '',
  key text not null check (length(key) between 1 and 500),
  run_id character varying,
  claimed_at timestamptz not null default now(),
  primary key (tenant_id, key)
);
create index if not exists workflow_run_keys_run_id_idx on workflow.workflow_run_keys (run_id);
-- The purge backstops of zero-retention runs. world-postgres adds one through
-- Graphile Worker's add_job in the transaction that finishes such a run; this
-- World runs no Graphile Worker, so it points GRAPHILE_WORKER_SCHEMA at
-- workflow, where add_job records the run here and workflow_purge_backstops
-- deletes its data once due if the purge after the commit did not.
create table if not exists workflow.workflow_purge_backstops (
  run_id character varying primary key,
  due_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists workflow_purge_backstops_due_at_idx on workflow.workflow_purge_backstops (due_at);
create or replace function workflow.add_job(
  identifier text,
  payload json default null,
  run_at timestamptz default null,
  max_attempts integer default null,
  job_key text default null
)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_run text := payload ->> 'runId';
begin
  if identifier not like '%purge' or v_run is null then
    raise exception 'Only the purge backstops of @workflow/world-postgres go through workflow.add_job'
      using errcode = '0A000', hint = 'WORKFLOW_GRAPHILE_UNSUPPORTED', detail = 'task ' || coalesce(identifier, 'null');
  end if;
  insert into workflow.workflow_purge_backstops (run_id, due_at)
    values (v_run, coalesce(run_at, now()))
    on conflict (run_id) do nothing;
end;
$$;
revoke execute on function workflow.add_job(text, json, timestamptz, integer, text) from public, anon, authenticated;
grant execute on function workflow.add_job(text, json, timestamptz, integer, text) to service_role;
${eveTablesSql()}
revoke all on schema workflow from public, anon, authenticated;
grant usage on schema workflow to service_role;
${workflowTableAccess()}
${workflowSequences()
  .map(
    (name) =>
      `grant usage, select on sequence workflow.${name} to service_role;`,
  )
  .join("\n")}
create index if not exists workflow_runs_attributes_idx on workflow.workflow_runs using gin (attributes jsonb_path_ops);

-- Copies each World run into workflow_runs: its tenant and actor come from
-- the bsb.tenant and bsb.actor attributes that startFor sets. A run with an
-- actor keeps its tenant only when the actor holds workflow.run there; a
-- run without one, or one with bsb.principal_kind (a runAs start, whose
-- actor is the user who triggered it), was started by the server, which is
-- trusted. bsb.subject
-- (type/id), bsb.principal_kind, bsb.principal, bsb.mode and bsb.trigger_node
-- fill the run's subject, principal, mode and trigger node.
create or replace function ${fn("workflow_sdk_mirror_run")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${id};
  v_actor uuid;
  v_subject text;
  v_subject_type text;
  v_subject_id text;
  v_principal_kind text;
  v_mode text;
begin
  begin
    v_tenant := (new.attributes ->> 'bsb.tenant')::${id};
  exception when others then
    v_tenant := null;
  end;
  begin
    v_actor := (new.attributes ->> 'bsb.actor')::uuid;
  exception when others then
    v_actor := null;
  end;
  v_principal_kind := new.attributes ->> 'bsb.principal_kind';
  if v_principal_kind is not null and v_principal_kind not in (${PRINCIPAL_KINDS}) then
    v_principal_kind := null;
  end if;
  if v_tenant is not null and v_actor is not null and v_principal_kind is null
    and not ${ctx.scope.canUser("v_actor", "v_tenant", runKey)} then
    v_tenant := null;
  end if;
  v_subject := new.attributes ->> 'bsb.subject';
  if v_subject is not null and position('/' in v_subject) between 2 and 101
    and length(v_subject) - position('/' in v_subject) between 1 and 200 then
    v_subject_type := left(v_subject, position('/' in v_subject) - 1);
    v_subject_id := substr(v_subject, position('/' in v_subject) + 1);
  end if;
  v_mode := case when new.attributes ->> 'bsb.mode' = 'test' then 'test' else 'live' end;
  perform ${record}(
    ${sqlString(WORKFLOW_SDK_ENGINE)},
    new.id,
    new.name,
    case new.status::text when 'pending' then 'queued' else new.status::text end,
    v_tenant,
    v_actor,
    coalesce(new.attributes, '{}'::jsonb) - 'bsb.tenant' - 'bsb.actor' - 'bsb.subject' - 'bsb.principal_kind' - 'bsb.principal' - 'bsb.mode' - 'bsb.trigger_node',
    case when new.status::text = 'failed' then coalesce(new.error_code, left(new.error, 4000)) end,
    new.started_at,
    new.completed_at,
    v_subject_type,
    v_subject_id,
    v_principal_kind,
    case when v_principal_kind is null then null else nullif(left(new.attributes ->> 'bsb.principal', 200), '') end,
    v_mode,
    nullif(left(new.attributes ->> 'bsb.trigger_node', 100), '')
  );
  return null;
end;
$$;
revoke execute on function ${fn("workflow_sdk_mirror_run")}() from public, anon, authenticated;
drop trigger if exists ${mirror} on workflow.workflow_runs;
create trigger ${mirror} after insert or update of status, attributes, error on workflow.workflow_runs
  for each row execute function ${fn("workflow_sdk_mirror_run")}();

-- pg_net delivery: posts up to batch due messages to the flow route in the
-- Vault secret ${WORKFLOW_VAULT_SECRETS.flowUrl}, signed with ${WORKFLOW_VAULT_SECRETS.deliverySecret}
-- (x-bsb-signature: t=<unix>,v1=hex(hmac_sha256(t.job.body))). The body is
-- the stored message; the route completes or fails the job, so a delivery
-- whose response is lost runs again after the lease. It claims no more than
-- pg_net sends in a second, so a claimed job never waits behind a backlog
-- while its lease runs.
create or replace function ${fn("dispatch_workflow_deliveries")}(batch integer default ${String(batch)})
returns integer
language plpgsql
security definer
set search_path = ''
as $$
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
  select ds.decrypted_secret into v_url from vault.decrypted_secrets ds where ds.name = ${sqlString(WORKFLOW_VAULT_SECRETS.flowUrl)};
  select ds.decrypted_secret into v_secret from vault.decrypted_secrets ds where ds.name = ${sqlString(WORKFLOW_VAULT_SECRETS.deliverySecret)};
  if v_url is null or v_secret is null then
    raise exception 'Set the Vault secrets ${WORKFLOW_VAULT_SECRETS.flowUrl} and ${WORKFLOW_VAULT_SECRETS.deliverySecret} before dispatching' using hint = 'WORKFLOW_DELIVERY_UNCONFIGURED';
  end if;
  -- Extra headers (a deployment protection bypass, for one) as a JSON object.
  select ds.decrypted_secret::jsonb into v_extra from vault.decrypted_secrets ds where ds.name = ${sqlString(WORKFLOW_VAULT_SECRETS.deliveryHeaders)};
  if v_extra is not null and pg_catalog.jsonb_typeof(v_extra) <> 'object' then
    raise exception 'The Vault secret ${WORKFLOW_VAULT_SECRETS.deliveryHeaders} must be a JSON object of header names and values' using hint = 'WORKFLOW_DELIVERY_UNCONFIGURED';
  end if;
  -- Checked before claiming, so a refused URL leaves the jobs waiting.
  v_problem := better_supabase.http_url_problem(v_url);
  if v_problem is not null then
    raise exception 'The Vault secret ${WORKFLOW_VAULT_SECRETS.flowUrl} is refused: %', v_problem
      using hint = 'WORKFLOW_DELIVERY_UNCONFIGURED',
        detail = 'List a local host in the Vault secret ${HTTP_ALLOW_HOSTS_SECRET} to send to it.';
  end if;
  v_room := least(greatest(coalesce(batch, ${String(batch)}), 1), better_supabase.http_capacity(1));
  if v_room < 1 then
    return 0;
  end if;
  for v_job in select * from ${claimJobs}(${queue}, ${String(lease)}, v_room) loop
    v_body := coalesce(v_job.message -> 'payload', '{}'::jsonb);
    v_job_header := ${queue} || ':' || v_job.id::text || ':' || v_job.attempts::text;
    perform ${httpPostCall({
      url: "v_url",
      body: "v_body",
      headers: `coalesce(v_extra, '{}'::jsonb) || jsonb_build_object(
        'content-type', 'application/json',
        'x-bsb-job', v_job_header
      )`,
      timeoutMs: timeout,
      source: "workflow-sdk.dispatch_workflow_deliveries",
      signingSecret: "v_secret",
      signingId: "v_job_header",
      maxWaitSeconds: 1,
    }).replaceAll("\n", "\n  ")};
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function ${fn("dispatch_workflow_deliveries")}(integer) from public, anon, authenticated;
grant execute on function ${fn("dispatch_workflow_deliveries")}(integer) to service_role;

-- Claims a start key for a tenant (null for a start without one): claimed is
-- true when this caller may start the run, either because the key is new or
-- because the start that claimed it left no run for stale_after. Otherwise
-- run_id is the run of the earlier start (null while that start is still
-- running).
create or replace function ${fn("workflow_claim_run_key")}(run_key text, tenant text default null, stale_after interval default '5 minutes')
returns table (claimed boolean, run_id text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  return query
    ${requireTouched(
      `insert into workflow.workflow_run_keys as k (tenant_id, key) values (coalesce(tenant, ''), run_key)
    on conflict (tenant_id, key) do update set claimed_at = now()
      where k.run_id is null and k.claimed_at < now() - coalesce(stale_after, interval '5 minutes')
    returning true, k.run_id::text;`,
      `return query select false, k.run_id::text from workflow.workflow_run_keys k where ${RUN_KEY_ROW};`,
    )}
end;
$$;

-- Records the run a claimed key started.
create or replace function ${fn("workflow_set_run_key")}(run_key text, run text, tenant text default null)
returns void
language sql
security definer
set search_path = ''
as $$
  update workflow.workflow_run_keys k set run_id = run, claimed_at = now() where ${RUN_KEY_ROW};
$$;

-- Frees a key whose start failed before it created a run.
create or replace function ${fn("workflow_release_run_key")}(run_key text, tenant text default null)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from workflow.workflow_run_keys k where ${RUN_KEY_ROW} and k.run_id is null;
$$;

-- Deletes up to batch terminal runs that ended more than older_than ago, with
-- their events, steps, waits, streams, snapshots and invocations; hooks whose
-- token is still reserved (token_retention_until) stay, so a token can't be
-- reused. The copies in workflow_runs follow purge_workflow_runs instead.
-- With skip_unprojected, a run of an eve session stays until the session's
-- copy in the blocks is current (the session was synced after its last change
-- and is no longer open).
drop function if exists ${fn("workflow_purge_runs")}(interval, text[], integer);
create or replace function ${fn("workflow_purge_runs")}(
  older_than interval default '30 days',
  statuses text[] default array['completed', 'failed', 'cancelled'],
  batch integer default 500,
  skip_unprojected boolean default false
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_statuses text[] := coalesce(statuses, array['completed', 'failed', 'cancelled']);
  v_ids text[];
  v_count integer;
begin
  if exists (select 1 from unnest(v_statuses) s where s not in ('completed', 'failed', 'cancelled')) then
    raise exception 'workflow_purge_runs deletes only completed, failed or cancelled runs'
      using errcode = '22023', hint = 'WORKFLOW_PURGE_STATUS';
  end if;
  select coalesce(array_agg(x.id), '{}') into v_ids from (
    select r.id from workflow.workflow_runs r
    where r.status::text = any (v_statuses)
      and coalesce(r.completed_at, r.updated_at) < now() - coalesce(older_than, interval '30 days')
      and not (coalesce(skip_unprojected, false) and exists (
        select 1 from workflow.eve_session_runs sr
        join workflow.eve_sessions es on es.session_id = sr.session_id
        where sr.run_id = r.id
          and (es.status = 'open' or es.synced_at is null or es.dirty_at > es.synced_at)
      ))
    order by coalesce(r.completed_at, r.updated_at)
    limit least(greatest(coalesce(batch, 500), 1), 10000)
    for update skip locked
  ) x;
  if cardinality(v_ids) = 0 then
    return 0;
  end if;
  delete from workflow.workflow_events where run_id = any (v_ids);
  delete from workflow.workflow_event_slots where run_id = any (v_ids);
  delete from workflow.workflow_steps where run_id = any (v_ids);
  delete from workflow.workflow_waits where run_id = any (v_ids);
  delete from workflow.workflow_stream_chunks where run_id = any (v_ids);
  delete from workflow.workflow_snapshots where run_id = any (v_ids);
  delete from workflow.workflow_invocations where run_id = any (v_ids);
  delete from workflow.workflow_hooks
    where run_id = any (v_ids) and (token_retention_until is null or token_retention_until < now());
  delete from workflow.workflow_run_keys where run_id = any (v_ids);
  delete from workflow.workflow_purge_backstops where run_id = any (v_ids);
  delete from workflow.eve_session_runs where run_id = any (v_ids);
  delete from workflow.workflow_runs where id = any (v_ids);
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Runs up to batch due purge backstops: a run that ended with the $retention
-- attribute 0 and still has its data (expired_at is null) gets the purge
-- @workflow/world-postgres runs after the terminal write, in one transaction.
-- The run row is updated first, so late step and stream writes, which lock it
-- to read expired_at, wait for the purge. Returns how many runs it purged.
create or replace function ${fn("workflow_purge_backstops")}(batch integer default 100)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_due text[];
  v_ids text[];
begin
  with due as (
    delete from workflow.workflow_purge_backstops b
    where b.run_id in (
      select d.run_id from workflow.workflow_purge_backstops d
      where d.due_at <= now()
      order by d.due_at
      limit least(greatest(coalesce(batch, 100), 1), 1000)
      for update skip locked
    )
    returning b.run_id
  )
  select coalesce(array_agg(due.run_id), '{}') into v_due from due;
  if cardinality(v_due) = 0 then
    return 0;
  end if;
  select coalesce(array_agg(x.id), '{}') into v_ids from (
    select r.id from workflow.workflow_runs r
    where r.id = any (v_due)
      and r.status::text in ('completed', 'failed', 'cancelled')
      and r.attributes ->> '$retention' = '0'
      and r.expired_at is null
    for update
  ) x;
  if cardinality(v_ids) = 0 then
    return 0;
  end if;
  update workflow.workflow_runs set expired_at = now(),
    input_cbor = null, input = null, output_cbor = null, output = null,
    error_cbor = null, error = null, dynamic_workflow_code_cbor = null
    where id = any (v_ids);
  update workflow.workflow_steps set input_cbor = null, input = null,
    output_cbor = null, output = null, error_cbor = null, error = null
    where run_id = any (v_ids);
  update workflow.workflow_events set payload_cbor = null, payload = null, resume_payload_digest = null
    where run_id = any (v_ids);
  update workflow.workflow_hooks set metadata_cbor = null, metadata = null, resume_context = null
    where run_id = any (v_ids);
  update workflow.workflow_stream_chunks set data = ''::bytea where run_id = any (v_ids);
  update workflow.workflow_invocations set payload = null, result = null, fingerprint = null, expired_at = now()
    where run_id = any (v_ids);
  delete from workflow.workflow_snapshots where run_id = any (v_ids);
  return cardinality(v_ids);
end;
$$;

-- The hooks of pending and running runs, newest first: what a run waits on.
-- The token is left out; the app that created a hook knows it.
create or replace function ${fn("workflow_open_hooks")}(
  tenant text default null,
  workflow_name text default null,
  max integer default 50
)
returns table (
  hook_id text,
  run_id text,
  workflow text,
  tenant_id text,
  actor_id text,
  metadata jsonb,
  metadata_cbor bytea,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select h.hook_id::text, h.run_id::text, r.name::text,
    r.attributes ->> 'bsb.tenant', r.attributes ->> 'bsb.actor',
    h.metadata, h.metadata_cbor, h.created_at
  from workflow.workflow_hooks h
  join workflow.workflow_runs r on r.id = h.run_id
  where r.status::text in ('pending', 'running')
    and not coalesce(h.is_system, false)
    and (workflow_open_hooks.tenant is null or r.attributes ->> 'bsb.tenant' = workflow_open_hooks.tenant)
    and (workflow_open_hooks.workflow_name is null or r.name = workflow_open_hooks.workflow_name)
  order by h.created_at desc
  limit least(greatest(coalesce(workflow_open_hooks.max, 50), 1), 500);
$$;
${eveProjectionSql(ctx)}
${SERVICE_FUNCTIONS.map(
  ([name, args]) =>
    `revoke execute on function ${fn(name)}(${args}) from public, anon, authenticated;
grant execute on function ${fn(name)}(${args}) to service_role;`,
).join("\n")}`;
}

/**
 * The step to version 12: adds `tenant_id` to the run keys, fills it from the
 * `bsb.tenant` attribute of each key's run, and moves the primary key to the
 * tenant and the key. The functions gained a `tenant` argument, so the ones
 * without it go, or a call with the defaults would match both.
 */
function runKeyTenantStep(ctx: BlockSqlContext): string {
  return `alter table workflow.workflow_run_keys add column if not exists tenant_id text not null default '';
update workflow.workflow_run_keys k set tenant_id = coalesce(r.attributes ->> 'bsb.tenant', '')
  from workflow.workflow_runs r
  where r.id = k.run_id and k.tenant_id = '' and coalesce(r.attributes ->> 'bsb.tenant', '') <> '';
alter table workflow.workflow_run_keys add constraint workflow_run_keys_pkey primary key (tenant_id, key);
drop function if exists ${ctx.fn("workflow_claim_run_key")}(text, interval);
drop function if exists ${ctx.fn("workflow_set_run_key")}(text, text);
drop function if exists ${ctx.fn("workflow_release_run_key")}(text);`;
}

const RETENTION = /^\d{1,4} (?:day|days|hour|hours)$/u;

function retentionOf(ctx: BlockSqlContext): string | undefined {
  const retention = ctx.text("retention", "");

  if (retention === "") {
    return undefined;
  }

  if (!RETENTION.test(retention)) {
    throw new TypeError(
      `blocks["workflow-sdk"].options.retention must look like "30 days" or "12 hours", got "${retention}"`,
    );
  }

  return retention;
}

function cronJob(
  name: string,
  schedule: string,
  command: string,
  notice: string,
): string {
  return `do $$
begin
  if pg_catalog.to_regnamespace('cron') is not null then
    perform cron.schedule(${sqlString(name)}, ${sqlString(schedule)}, ${sqlString(command)});
  else
    raise notice ${sqlString(notice)};
  end if;
end;
$$;`;
}

function data(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  // world-postgres 5.1 stores timestamptz; 5.0 tables hold UTC timestamps. A
  // schema diff can't convert the rows, so the data file does.
  const parts: string[] = [
    `do $$
declare
  c record;
begin
  for c in select table_name, column_name from information_schema.columns
    where table_schema = 'workflow' and data_type = 'timestamp without time zone'
  loop
    execute format('alter table workflow.%I alter column %I type timestamptz using %I at time zone ''UTC''', c.table_name, c.column_name, c.column_name);
  end loop;
end
$$;`,
  ];

  const delivery = deliveryModeOf(ctx);

  if (delivery === "pg_net") {
    const schedule = ctx.text("schedule", "1 seconds");
    const dispatch = ctx.fn("dispatch_workflow_deliveries");

    parts.push(
      `-- Delivers workflow messages through pg_net every ${schedule} when pg_cron is installed.
${cronJob(
  "better-supabase-workflow-deliveries",
  schedule,
  `select ${dispatch}()`,
  `pg_cron is not installed: call ${dispatch}() on a schedule to deliver workflow messages`,
)}`,
    );
  }

  // In poll mode the World runs the backstops while it polls; the other modes
  // have no process that polls.
  if (delivery !== "poll") {
    const backstops = ctx.fn("workflow_purge_backstops");

    parts.push(
      `-- Runs the purge backstops of zero-retention runs every minute.
${cronJob(
  "better-supabase-workflow-backstops",
  "* * * * *",
  `select ${backstops}()`,
  `pg_cron is not installed: call ${backstops}() on a schedule to purge zero-retention runs whose purge did not complete`,
)}`,
    );
  }

  const retention = retentionOf(ctx);

  if (retention !== undefined) {
    const purge = ctx.fn("workflow_purge_runs");

    parts.push(
      `-- Deletes the World's runs that ended more than ${retention} ago, every hour.
${cronJob(
  "better-supabase-workflow-purge",
  "17 * * * *",
  `select ${purge}(interval ${sqlString(retention)})`,
  `pg_cron is not installed: run better-supabase workflows prune on a schedule to delete old workflow runs`,
)}`,
    );
  }

  return parts.join("\n\n");
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "dispatch_workflow_deliveries",
      args: ["integer"],
      returns: "integer",
    },
    {
      name: "workflow_claim_run_key",
      args: ["text", "text", "interval"],
      returns: "record",
    },
    {
      name: "workflow_set_run_key",
      args: ["text", "text", "text"],
      returns: "void",
    },
    {
      name: "workflow_release_run_key",
      args: ["text", "text"],
      returns: "void",
    },
    {
      name: "workflow_purge_runs",
      args: ["interval", "text[]", "integer", "boolean"],
      returns: "integer",
    },
    { name: "workflow_purge_backstops", args: ["integer"], returns: "integer" },
    {
      name: "workflow_open_hooks",
      args: ["text", "text", "integer"],
      returns: "record",
    },
    ...eveContract(),
  ];
}

export const WORKFLOW_SDK_WORLD: BlockSqlDefinition = {
  name: "workflow-sdk",
  scopes: ["tenant"],
  title: "Workflow SDK World",
  description: `The tables of the Workflow SDK World (@workflow/world-postgres ${WORLD_POSTGRES_VERSION}) in the workflow schema, closed to the API roles; a trigger that copies each run into workflow_runs, a pg_net dispatcher for the delivery queue on a pg_cron schedule, start idempotency keys, a list of the hooks open runs wait on, a purge of ended runs, the purge backstops of zero-retention runs and the eve projection tables with the jobs that copy eve sessions into the blocks.`,
  requires: ["workflows", "queue", "permissions"],
  providerFunctions: ["idsWithFor"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 12,
  upgrades: [
    {
      from: 11,
      description:
        "Keys workflow_run_keys on the tenant and the key, and drops the run key functions without a tenant",
      sql: runKeyTenantStep,
    },
  ],
  names: {
    tables: {},
    options: ["delivery", "queue", "batch", "timeout", "schedule", "retention"],
  },
  contract,
  build,
  data,
};
