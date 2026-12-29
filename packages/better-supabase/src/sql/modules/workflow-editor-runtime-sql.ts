import type { BuilderSql } from "./workflow-editor-sql.ts";

import {
  loadRecord,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import { fail } from "../shared.ts";
import { tenantRefGuard } from "./credentials.ts";

const TRIGGER_MISSING = fail("WORKFLOW_NOT_FOUND", "No such trigger", "P0002");

export function builderRuntimeSql(s: BuilderSql): string {
  const {
    broadcast,
    id,
    fn,
    d,
    t,
    w,
    c,
    l,
    n,
    a,
    f,
    cd,
    ct,
    cw,
    cc,
    cl,
    cn,
    ca,
    cf,
    r,
    cr,
    allowed,
    granted,
    forbidden,
    hidden,
    serviceOnly: serviceGrant,
    callable,
    triggerJson,
    credentialJson,
    stepJson,
    nodeRunJson,
    alertJson,
    fire,
    failedTrigger,
    runModes,
    nodeRunStatus,
    triggerKind,
    alertEvent,
    ownCredentials,
    stepDescribed,
  } = s;

  // A parameter of upsert_workflow_credential. Over the app's table its upsert
  // names the key columns, which a same-named parameter would shadow.
  const credential = (name: string): string =>
    ownCredentials ? name : `upsert_workflow_credential.${name}`;

  return `-- Creates or updates a trigger: workflow.edit in the definition's tenant.
create or replace function ${fn("upsert_workflow_trigger")}(
  definition uuid,
  kind text,
  config jsonb default '{}'::jsonb,
  enabled boolean default true,
  trigger uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant ${id};
  v_row ${t}%rowtype;
begin
  ${loadRecord(`select x.${cd("tenant")} into v_tenant from ${d} x where x.${cd("id")} = definition;`, fail("WORKFLOW_NOT_FOUND", "No such workflow", "P0002"), hidden("definition", "v_tenant", fail("WORKFLOW_NOT_FOUND", "No such workflow", "P0002")))}
  if not (${allowed("v_tenant", "write")} and ${granted("definition", "v_tenant", "edit")}) then
    ${forbidden("You may not edit this workflow")}
  end if;
  if trigger is null then
    insert into ${t} (${ct("definition")}, ${ct("kind")}, ${ct("config")}, ${ct("enabled")})
    values (definition, ${triggerKind("kind")}, coalesce(config, '{}'::jsonb), coalesce(enabled, true))
    returning * into v_row;
  else
    ${requireTouched(
      `update ${t} x set
      ${ct("kind")} = ${triggerKind("kind")},
      ${ct("config")} = coalesce(config, '{}'::jsonb),
      ${ct("enabled")} = coalesce(enabled, true),
      ${ct("updatedAt")} = now()
    where x.${ct("id")} = trigger and x.${ct("definition")} = definition
    returning * into v_row;`,
      TRIGGER_MISSING,
      4,
    )}
    if kind <> 'webhook' then
      delete from ${w} x where x.${cw("trigger")} = trigger;
    end if;
  end if;
  return ${triggerJson("v_row")};
end;
$$;
${callable(`${fn("upsert_workflow_trigger")}(uuid, text, jsonb, boolean, uuid)`)}

create or replace function ${fn("workflow_triggers_list")}(definition uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${triggerJson("x")} order by x.${ct("createdAt")}), '[]'::jsonb)
  from ${t} x where x.${ct("definition")} = workflow_triggers_list.definition;
$$;
${callable(`${fn("workflow_triggers_list")}(uuid)`)}

create or replace function ${fn("delete_workflow_trigger")}(trigger uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from ${t} x
  using ${d} y
  where x.${ct("id")} = trigger and y.${cd("id")} = x.${ct("definition")}
    and ${allowed(`y.${cd("tenant")}`, "write")}
    and ${granted(`y.${cd("id")}`, `y.${cd("tenant")}`, "edit")};
  return found;
end;
$$;
${callable(`${fn("delete_workflow_trigger")}(uuid)`)}

-- Issues a new token for a webhook trigger and returns it; only its SHA-256
-- is kept, so the old token stops working. workflow.edit in its tenant.
create or replace function ${fn("rotate_workflow_webhook_token")}(trigger uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant ${id};
  v_definition uuid;
  v_kind text;
  v_token text := 'wfh_' || encode(extensions.gen_random_bytes(24), 'hex');
begin
  ${loadRecord(
    `select y.${cd("tenant")}, y.${cd("id")}, x.${ct("kind")} into v_tenant, v_definition, v_kind
  from ${t} x join ${d} y on y.${cd("id")} = x.${ct("definition")}
  where x.${ct("id")} = trigger;`,
    TRIGGER_MISSING,
    hidden("v_definition", "v_tenant", TRIGGER_MISSING),
  )}
  if not (${allowed("v_tenant", "write")} and ${granted("v_definition", "v_tenant", "edit")}) then
    ${forbidden("You may not edit this workflow")}
  end if;
  if v_kind <> 'webhook' then
    ${fail("WORKFLOW_TRIGGER_KIND", "Only webhook triggers have tokens", "22023")}
  end if;
  delete from ${w} x where x.${cw("trigger")} = trigger;
  insert into ${w} (${cw("tokenHash")}, ${cw("trigger")})
  values (extensions.digest(v_token, 'sha256'), trigger);
  return v_token;
end;
$$;
${callable(`${fn("rotate_workflow_webhook_token")}(uuid)`)}

-- The enabled webhook trigger a token belongs to, with its definition and
-- tenant (service role; the webhook route calls it).
create or replace function ${fn("workflow_webhook_target")}(token text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object('trigger', ${triggerJson("x")}, 'tenant', y.${cd("tenant")})
  from ${w} k
  join ${t} x on x.${ct("id")} = k.${cw("trigger")}
  join ${d} y on y.${cd("id")} = x.${ct("definition")}
  where k.${cw("tokenHash")} = extensions.digest(workflow_webhook_target.token, 'sha256')
    and x.${ct("enabled")};
$$;
${serviceGrant(`${fn("workflow_webhook_target")}(text)`)}

-- The enabled event triggers that listen for a block event type: the ones
-- whose config.event is the type, or a prefix.* pattern that covers it. A
-- tenant narrows them to its definitions; system definitions (no tenant)
-- always match. Service role; the event subscriber calls it.
create or replace function ${fn("workflow_event_targets")}(event text, tenant ${id} default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('trigger', ${triggerJson("x")}, 'tenant', y.${cd("tenant")}) order by x.${ct("createdAt")}), '[]'::jsonb)
  from ${t} x
  join ${d} y on y.${cd("id")} = x.${ct("definition")}
  where x.${ct("kind")} = 'event'
    and x.${ct("enabled")}
    and (
      x.${ct("config")} ->> 'event' = workflow_event_targets.event
      or (
        x.${ct("config")} ->> 'event' like '%.*'
        and workflow_event_targets.event like left(x.${ct("config")} ->> 'event', -1) || '%'
      )
    )
    and (workflow_event_targets.tenant is null or y.${cd("tenant")} is null or y.${cd("tenant")} = workflow_event_targets.tenant);
$$;
${serviceGrant(`${fn("workflow_event_targets")}(text, ${id})`)}

-- Creates or replaces a credential reference: workflow.admin in tenant.
create or replace function ${fn("upsert_workflow_credential")}(
  tenant ${id},
  kind text,
  name text,
  ref jsonb,
  scopes text[] default '{}'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict ${ownCredentials ? "use_variable" : "use_column"}
declare
  v_row ${c}%rowtype;
begin
  if not ${allowed(credential("tenant"), "manage")} then
    ${forbidden("You may not manage workflow credentials here")}
  end if;
  ${tenantRefGuard("upsert_workflow_credential.ref", "upsert_workflow_credential.tenant")}
  insert into ${c} as x (${cc("tenant")}, ${cc("kind")}, ${cc("name")}, ${cc("ref")}, ${cc("scopes")}, ${cc("createdBy")})
  values (${["tenant", "kind", "name", "ref"].map(credential).join(", ")}, coalesce(${credential("scopes")}, '{}'), (select auth.uid()))
  on conflict ${ownCredentials ? "on constraint workflow_credentials_tenant_name_key" : `(${cc("tenant")}, ${cc("name")})`} do update set
    ${cc("kind")} = excluded.${cc("kind")},
    ${cc("ref")} = excluded.${cc("ref")},
    ${cc("scopes")} = excluded.${cc("scopes")}
  returning * into v_row;
  return ${credentialJson("v_row")};
end;
$$;
${callable(`${fn("upsert_workflow_credential")}(${id}, text, text, jsonb, text[])`)}

create or replace function ${fn("workflow_credentials_list")}(tenant ${id} default null)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${credentialJson("x")} order by x.${cc("name")}), '[]'::jsonb)
  from ${c} x
  where workflow_credentials_list.tenant is null or x.${cc("tenant")} = workflow_credentials_list.tenant;
$$;
${callable(`${fn("workflow_credentials_list")}(${id})`)}

-- One credential row with its reference (service role; steps resolve it).
create or replace function ${fn("workflow_credential_get")}(credential uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${credentialJson("x")} from ${c} x where x.${cc("id")} = workflow_credential_get.credential;
$$;
${serviceGrant(`${fn("workflow_credential_get")}(uuid)`)}

-- Deletes a credential row and returns it, so the caller can revoke the
-- secret it names: workflow.admin in its tenant.
create or replace function ${fn("delete_workflow_credential")}(credential uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${c}%rowtype;
begin
  ${requireTouched(
    `delete from ${c} x
  where x.${cc("id")} = credential and ${allowed(`x.${cc("tenant")}`, "manage")}
  returning * into v_row;`,
    "return null;",
  )}
  return ${credentialJson("v_row")};
end;
$$;
${callable(`${fn("delete_workflow_credential")}(uuid)`)}

-- Replaces the step library with steps, keyed by name ({ name: { title,
-- description, inputSchema, outputSchema, credentialKind, operation } });
-- returns how
-- many there are.
create or replace function ${fn("sync_workflow_steps")}(steps jsonb)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  v_count integer;
begin
  insert into ${l} (${cl("name")}, ${cl("title")}, ${stepDescribed ? `${cl("description")}, ` : ""}${cl("inputSchema")}, ${cl("outputSchema")}, ${cl("credentialKind")}, ${cl("operation")})
  select e.key, coalesce(e.value ->> 'title', e.key),${stepDescribed ? " e.value ->> 'description'," : ""}
    coalesce(e.value -> 'inputSchema', '{}'::jsonb), coalesce(e.value -> 'outputSchema', '{}'::jsonb), e.value ->> 'credentialKind',
    nullif(e.value ->> 'operation', '')
  from jsonb_each(coalesce(steps, '{}'::jsonb)) e
  on conflict (${cl("name")}) do update set
    ${cl("title")} = excluded.${cl("title")},${
      stepDescribed
        ? `
    ${cl("description")} = excluded.${cl("description")},`
        : ""
    }
    ${cl("inputSchema")} = excluded.${cl("inputSchema")},
    ${cl("outputSchema")} = excluded.${cl("outputSchema")},
    ${cl("credentialKind")} = excluded.${cl("credentialKind")},
    ${cl("operation")} = excluded.${cl("operation")},
    ${cl("updatedAt")} = now();
  delete from ${l} x
  where not exists (
    select 1 from jsonb_each(coalesce(steps, '{}'::jsonb)) e where e.key = x.${cl("name")}
  );
  select count(*) into v_count from ${l};
  return v_count;
end;
$$;
${serviceGrant(`${fn("sync_workflow_steps")}(jsonb)`)}

create or replace function ${fn("workflow_steps_list")}()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${stepJson("x")} order by x.${cl("name")}), '[]'::jsonb) from ${l} x;
$$;
${callable(`${fn("workflow_steps_list")}()`)}

-- Records a node's status for a run (by its id or its engine's id) and
-- pings the run's topic. attempt raises attempts; started_at keeps the
-- first start and ended_at is set by completed, failed and skipped. input
-- is the step's input; a later call without one keeps it.
create or replace function ${fn("record_workflow_node_run")}(
  run text,
  node text,
  status text,
  attempt integer default null,
  output jsonb default null,
  error text default null,
  input jsonb default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_run uuid;
  v_ended boolean := status in ('completed', 'failed', 'skipped');
begin
  ${loadRecordUnguarded(
    `select x.${cr("id")} into v_run from ${r} x
  where x.${cr("id")} = better_supabase.try_column_type(run, (null::${r}).${cr("id")}) or x.${cr("externalId")} = run
  order by x.${cr("id")}::text = run desc
  limit 1;`,
    "return false;",
    "service caller",
  )}
  insert into ${n} as x (${cn("run")}, ${cn("node")}, ${cn("status")}, ${cn("attempts")}, ${cn("input")}, ${cn("output")}, ${cn("error")}, ${cn("startedAt")}, ${cn("endedAt")})
  values (v_run, node, ${nodeRunStatus("status")}, coalesce(attempt, 0), input, output, left(error, 4000), now(), case when v_ended then now() end)
  on conflict (${cn("run")}, ${cn("node")}) do update set
    ${cn("status")} = excluded.${cn("status")},
    ${cn("attempts")} = greatest(x.${cn("attempts")}, excluded.${cn("attempts")}),
    ${cn("input")} = coalesce(excluded.${cn("input")}, x.${cn("input")}),
    ${cn("output")} = coalesce(excluded.${cn("output")}, x.${cn("output")}),
    ${cn("error")} = excluded.${cn("error")},
    ${cn("startedAt")} = coalesce(x.${cn("startedAt")}, excluded.${cn("startedAt")}),
    ${cn("endedAt")} = excluded.${cn("endedAt")};
  ${broadcast("'workflow-run:' || v_run::text", "'node'", "jsonb_build_object('id', v_run, 'node', node, 'status', status)")}
  return true;
end;
$$;
${serviceGrant(`${fn("record_workflow_node_run")}(text, text, text, integer, jsonb, text, jsonb)`)}

-- The node statuses of a run the caller may read.
create or replace function ${fn("workflow_node_runs_list")}(run text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${nodeRunJson("x")} order by x.${cn("startedAt")} nulls last, x.${cn("node")}), '[]'::jsonb)
  from ${n} x
  join ${r} y on y.${cr("id")} = x.${cn("run")}
  where y.${cr("id")}::text = workflow_node_runs_list.run or y.${cr("externalId")} = workflow_node_runs_list.run;
$$;
${callable(`${fn("workflow_node_runs_list")}(text)`)}

-- Creates or updates an alert: workflow.admin in the definition's tenant.
-- threshold (slow alerts) is how long a run may stay unfinished.
create or replace function ${fn("upsert_workflow_alert")}(
  definition uuid,
  on_event text,
  channel jsonb default '{}'::jsonb,
  threshold interval default null,
  alert uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_tenant ${id};
  v_row ${a}%rowtype;
begin
  ${loadRecord(`select x.${cd("tenant")} into v_tenant from ${d} x where x.${cd("id")} = definition;`, fail("WORKFLOW_NOT_FOUND", "No such workflow", "P0002"), hidden("definition", "v_tenant", fail("WORKFLOW_NOT_FOUND", "No such workflow", "P0002")))}
  if not ${allowed("v_tenant", "manage")} then
    ${forbidden("You may not manage alerts for this workflow")}
  end if;
  if alert is null then
    insert into ${a} (${ca("definition")}, ${ca("onEvent")}, ${ca("threshold")}, ${ca("channel")}, ${ca("createdBy")})
    values (definition, ${alertEvent("on_event")}, threshold, coalesce(channel, '{}'::jsonb), (select auth.uid()))
    returning * into v_row;
  else
    ${requireTouched(
      `update ${a} x set ${ca("onEvent")} = ${alertEvent("on_event")}, ${ca("threshold")} = threshold, ${ca("channel")} = coalesce(channel, '{}'::jsonb)
    where x.${ca("id")} = alert and x.${ca("definition")} = definition
    returning * into v_row;`,
      fail("WORKFLOW_NOT_FOUND", "No such alert", "P0002"),
      4,
    )}
  end if;
  return ${alertJson("v_row")};
end;
$$;
${callable(`${fn("upsert_workflow_alert")}(uuid, text, jsonb, interval, uuid)`)}

create or replace function ${fn("workflow_alerts_list")}(definition uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${alertJson("x")} order by x.${ca("createdAt")}), '[]'::jsonb)
  from ${a} x where x.${ca("definition")} = workflow_alerts_list.definition;
$$;
${callable(`${fn("workflow_alerts_list")}(uuid)`)}

create or replace function ${fn("delete_workflow_alert")}(alert uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from ${a} x
  using ${d} y
  where x.${ca("id")} = alert and y.${cd("id")} = x.${ca("definition")}
    and ${allowed(`y.${cd("tenant")}`, "manage")};
  return found;
end;
$$;
${callable(`${fn("delete_workflow_alert")}(uuid)`)}

-- Fires the failed alerts of a run's definition (the bsb.definition
-- attribute) when a live run fails; test runs fire none.
create or replace function ${fn("workflow_runs_alert")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run ${r}%rowtype := new;
  v_alert ${a}%rowtype;
  v_fired integer := 0;
begin
  if ${runModes ? `new.${cr("mode")} = 'test' or ` : ""}new.${cr("status")} <> 'failed' or (tg_op = 'UPDATE' and old.${cr("status")} = 'failed') then
    return null;
  end if;
  for v_alert in
    select * from ${a} x
    where x.${ca("onEvent")} = 'failed' and x.${ca("definition")}::text = new.${cr("attributes")} ->> 'bsb.definition'
  loop
    ${fire}
  end loop;
  return null;
end;
$$;
revoke execute on function ${fn("workflow_runs_alert")}() from public, anon, authenticated;
drop trigger if exists ${failedTrigger} on ${r};
create trigger ${failedTrigger} after insert or update of ${cr("status")} on ${r}
  for each row execute function ${fn("workflow_runs_alert")}();

-- Fires the slow alerts whose runs are still unfinished after their
-- threshold, at most batch per call; returns how many fired. Call it from
-- a cron route or a job.
create or replace function ${fn("check_workflow_alerts")}(batch integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pair record;
  v_alert ${a}%rowtype;
  v_run ${r}%rowtype;
  v_fired integer := 0;
begin
  for v_pair in
    select x.${ca("id")} as alert, y.${cr("id")} as run from ${a} x
    join ${r} y on y.${cr("attributes")} ->> 'bsb.definition' = x.${ca("definition")}::text
    where x.${ca("onEvent")} = 'slow'${runModes ? `\n      and y.${cr("mode")} = 'live'` : ""}
      and y.${cr("status")} in ('queued', 'running', 'waiting')
      and y.${cr("createdAt")} < now() - x.${ca("threshold")}
      and not exists (select 1 from ${f} z where z.${cf("alert")} = x.${ca("id")} and z.${cf("run")} = y.${cr("id")})
    limit greatest(coalesce(batch, 100), 1)
  loop
    select * into v_alert from ${a} x where x.${ca("id")} = v_pair.alert;
    select * into v_run from ${r} x where x.${cr("id")} = v_pair.run;
    ${fire}
  end loop;
  return v_fired;
end;
$$;
${serviceGrant(`${fn("check_workflow_alerts")}(integer)`)}`;
}
