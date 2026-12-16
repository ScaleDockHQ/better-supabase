import type { OperationTable } from "../../core/operations.ts";
import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlOperations } from "./permissions-model.ts";

import {
  OPERATION_PREFIXES,
  operationPermission,
} from "../../core/operations.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { NOTHING } from "../context.ts";
import { loadRecord } from "../record-guard.ts";
import {
  activeMembership,
  ensureCheck,
  fail,
  SERVICE_CALLER,
  serviceGrant,
  withExtraFields,
} from "../shared.ts";
import { tenantRefGuard } from "./credentials.ts";
import { moduleOperations } from "./permissions-model.ts";
import { definitionHidden } from "./workflow-editor-hidden.ts";

export type BuilderAction = keyof BlockSqlOperations<"workflow-editor">;

/** The names and SQL fragments the workflow-editor module's functions share. */
export interface BuilderSql {
  readonly id: string;
  readonly fn: (value: string) => string;
  readonly d: string;
  readonly v: string;
  readonly t: string;
  readonly w: string;
  readonly c: string;
  readonly l: string;
  readonly n: string;
  readonly a: string;
  readonly f: string;
  /** The tenants that opted out of a definition. */
  readonly o: string;
  /** Who may run or edit a restricted definition. */
  readonly g: string;
  readonly cd: (value: string) => string;
  readonly cv: (value: string) => string;
  readonly ct: (value: string) => string;
  readonly cw: (value: string) => string;
  readonly cc: (value: string) => string;
  readonly cl: (value: string) => string;
  readonly cn: (value: string) => string;
  readonly ca: (value: string) => string;
  readonly cf: (value: string) => string;
  readonly co: (value: string) => string;
  readonly cg: (value: string) => string;
  readonly r: string;
  readonly cr: (value: string) => string;
  /**
   * Whether definitions have a scope column; without it every one is a
   * tenant's.
   */
  readonly scoped: boolean;
  /** Whether definitions have both fork columns. */
  readonly forked: boolean;
  /** Whether definitions have a subject types column. */
  readonly subjectTyped: boolean;
  /** Whether runs have a mode column; without it every run is live. */
  readonly runModes: boolean;
  /** Whether runs have both subject columns. */
  readonly runSubjects: boolean;
  /** `value`, a text expression, as the type of the node run status column. */
  readonly nodeRunStatus: (value: string) => string;
  readonly permission: (action: BuilderAction) => string;
  /**
   * `{ "<step>": "<permission>" }` as a jsonb literal: the provider's
   * `workflow.node.<step>` operations.
   */
  readonly nodeOperations: string;
  /**
   * `{ "<operation>": "<permission>" }` as a jsonb literal: the provider's
   * operations, for a library step's `operation`.
   */
  readonly operationKeys: string;
  readonly can: (tenant: string, action: BuilderAction) => string;
  /** Whether the caller holds `permission` (a SQL expression) in `tenant`. */
  readonly holds: (tenant: string, permission: string) => string;
  /** Whether `user` holds `permission` (a SQL expression) in `tenant`. */
  readonly userHolds: (
    user: string,
    tenant: string,
    permission: string,
  ) => string;
  /**
   * The tenant's default service principal (a uuid expression), when the
   * service-accounts module is installed.
   */
  readonly principal?: (tenant: string) => string;
  readonly allowed: (tenant: string, action: BuilderAction) => string;
  /**
   * Whether the caller may `action` the definition (a uuid expression) in
   * `tenant`: always when it isn't restricted, else through a grant that names
   * them, one of their teams or their role (an `edit` grant also runs),
   * `workflow_editor.manage` in the tenant, or the service role. Combine it
   * with `allowed`, which checks the tenant permission.
   */
  readonly granted: (
    definition: string,
    tenant: string,
    action: "run" | "edit",
  ) => string;
  /** Whether `tenant` opted out of the definition (a uuid expression). */
  readonly optedOut: (definition: string, tenant: string) => string;
  readonly forbidden: (value: string) => string;
  readonly serviceOnly: (value: string) => string;
  readonly callable: (value: string) => string;
  readonly readable: (value: string) => string;
  readonly definitionReadable: (value: string) => string;
  /** See `definitionHidden`. */
  readonly hidden: ReturnType<typeof definitionHidden>;
  readonly definitionJson: (value: string) => string;
  readonly versionJson: (alias: string, full: boolean) => string;
  /**
   * The status column and its `'draft'` value, each with a leading comma, for a
   * version insert over the app's table, which may not default it.
   */
  readonly draftColumn: string;
  readonly draftValue: string;
  /** `value`, a text expression, as the type of the trigger kind column. */
  readonly triggerKind: (value: string) => string;
  /** `value`, a text expression, as the type of the alert event column. */
  readonly alertEvent: (value: string) => string;
  /** Whether the credentials table is the module's own. */
  readonly ownCredentials: boolean;
  /** Whether the step library has a description column. */
  readonly stepDescribed: boolean;
  /**
   * The legacy event trigger index (only on the module's own table, whose kinds
   * it names) and, over the app's table, the credentials key index.
   */
  readonly tableExtras: {
    readonly triggers: string;
    readonly credentials: string;
  };
  readonly triggerJson: (value: string) => string;
  readonly credentialJson: (value: string) => string;
  readonly stepJson: (value: string) => string;
  readonly nodeRunJson: (value: string) => string;
  readonly alertJson: (value: string) => string;
  readonly alertEmit: string;
  readonly fire: string;
  readonly failedTrigger: string;
  readonly broadcast: BlockSqlContext["broadcast"];
}

/**
 * The steps the provider's `workflow.node.<step>` operations name, with their
 * permission.
 */
function nodeOperationsOf(
  operations: OperationTable | undefined,
): Readonly<Record<string, string>> {
  const steps: Record<string, string> = {};

  for (const name of Object.keys(operations ?? {})) {
    if (!name.startsWith(OPERATION_PREFIXES.workflowNode)) {
      continue;
    }

    const permission = operationPermission(operations, name);
    const step = name.slice(OPERATION_PREFIXES.workflowNode.length);

    if (permission !== undefined && step !== "") {
      steps[step] = permission;
    }
  }

  return steps;
}

/**
 * The permission of each operation the provider names outside the tool and node
 * prefixes.
 */
function operationKeysOf(
  operations: OperationTable | undefined,
): Readonly<Record<string, string>> {
  const prefixes = Object.values(OPERATION_PREFIXES);
  const keys: Record<string, string> = {};

  for (const name of Object.keys(operations ?? {})) {
    if (prefixes.some((prefix) => name.startsWith(prefix))) {
      continue;
    }

    const permission = operationPermission(operations, name);

    if (permission !== undefined) {
      keys[name] = permission;
    }
  }

  return keys;
}

export function builderSql(
  ctx: BlockSqlContext,
  operations?: OperationTable,
): BuilderSql {
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const d = ctx.table("definitions");
  const v = ctx.table("versions");
  const t = ctx.table("triggers");
  const w = ctx.table("webhookTokens");
  const c = ctx.table("credentials");
  const l = ctx.table("steps");
  const n = ctx.table("nodeRuns");
  const a = ctx.table("alerts");
  const f = ctx.table("alertFires");
  const cd = (column: string): string => ctx.col("definitions", column);
  const cv = (column: string): string => ctx.col("versions", column);
  const ct = (column: string): string => ctx.col("triggers", column);
  const cw = (column: string): string => ctx.col("webhookTokens", column);
  const cc = (column: string): string => ctx.col("credentials", column);
  const cl = (column: string): string => ctx.col("steps", column);
  const cn = (column: string): string => ctx.col("nodeRuns", column);
  const ca = (column: string): string => ctx.col("alerts", column);
  const cf = (column: string): string => ctx.col("alertFires", column);
  const optOuts = ctx.hasTable("optOuts");
  const o = optOuts ? ctx.table("optOuts") : "";
  const g = ctx.table("grants");

  const co = (column: string): string =>
    optOuts ? ctx.col("optOuts", column) : "";

  const cg = (column: string): string => ctx.col("grants", column);
  const workflows = ctx.of("workflows");
  const r = workflows.table("runs");
  const cr = (column: string): string => workflows.col("runs", column);
  const permissions = moduleOperations("workflow-editor");
  const scoped = ctx.has("definitions", "scope");

  const forked =
    ctx.has("definitions", "forkedFrom") &&
    ctx.has("definitions", "forkedFromVersion");

  const subjectTyped = ctx.has("definitions", "subjectTypes");

  // A definition column of row, or fallback when the app maps it to null.
  const or = (row: string, logical: string, fallback: string): string =>
    ctx.has("definitions", logical) ? `${row}.${cd(logical)}` : fallback;

  const permission = (action: BuilderAction): string =>
    ctx.permission(action, permissions[action]);

  const nodeOperations = `${sqlString(JSON.stringify(nodeOperationsOf(operations)))}::jsonb`;
  const operationKeys = `${sqlString(JSON.stringify(operationKeysOf(operations)))}::jsonb`;

  const can = (tenant: string, action: BuilderAction): string =>
    ctx.can("tenant", tenant, permission(action));

  const holds = (tenant: string, key: string): string =>
    ctx.can("tenant", tenant, key);

  const userHolds = (user: string, tenant: string, key: string): string =>
    ctx.scope.canUser(user, tenant, key);

  const allowed = (tenant: string, action: BuilderAction): string =>
    `(${SERVICE_CALLER} or (${tenant} is not null and ${can(tenant, action)}))`;

  const forbidden = (message: string): string =>
    fail("WORKFLOW_FORBIDDEN", message);

  const callable = (signature: string): string =>
    `revoke execute on function ${signature} from public, anon;
grant execute on function ${signature} to authenticated, service_role;`;

  const readable = (tenant: string): string =>
    ctx.scope.check(tenant, permission("read"));

  const definitionReadable = (column: string): string =>
    `${column} in (select x.${cd("id")} from ${d} x)`;

  const hidden = definitionHidden(ctx, {
    definitions: d,
    id: cd("id"),
    scope: scoped ? cd("scope") : undefined,
    read: permission("read"),
  });

  const tenant = ctx.of("memberships");
  const m = (column: string): string => tenant.col("memberships", column);

  const teams =
    ctx.installed("teams") && ctx.of("teams").mode !== "custom"
      ? ctx.of("teams")
      : undefined;

  const principalMatch = (grant: string, tenantId: string): string => {
    const team =
      teams === undefined
        ? ""
        : `
        or (${grant}.${cg("principalKind")} = 'team' and exists (select 1 from ${teams.table("members")} tm where tm.${teams.col("members", "team")}::text = ${grant}.${cg("principalId")} and tm.${teams.col("members", "user")} = (select auth.uid())))`;

    return `((${grant}.${cg("principalKind")} = 'user' and ${grant}.${cg("principalId")} = (select auth.uid())::text)${team}
        or (${grant}.${cg("principalKind")} = 'role' and exists (select 1 from ${tenant.table("memberships")} mr where mr.${m("tenant")} = ${tenantId} and mr.${m("user")} = (select auth.uid()) and mr.${m("role")}::text = ${grant}.${cg("principalId")}${activeMembership(ctx, "mr")})))`;
  };

  const granted = (
    definition: string,
    tenantId: string,
    action: "run" | "edit",
  ): string => `(${SERVICE_CALLER}
      or not coalesce((select z.${cd("restricted")} from ${d} z where z.${cd("id")} = ${definition}), false)
      or (${tenantId} is not null and ${can(tenantId, "manage")})
      or exists (
        select 1 from ${g} gr
        where gr.${cg("definition")} = ${definition}
          and gr.${cg("action")} in (${action === "run" ? "'run', 'edit'" : "'edit'"})
          and ${principalMatch("gr", tenantId)}
      ))`;

  // Without the table nobody opts out.
  const optedOut = (definition: string, tenantId: string): string =>
    optOuts
      ? `exists (select 1 from ${o} oo where oo.${co("tenant")} = ${tenantId} and oo.${co("definition")} = ${definition})`
      : "false";

  const definitionJson = (alias: string): string =>
    withExtraFields(
      `jsonb_build_object(
    'id', ${alias}.${cd("id")},
    'tenant', ${alias}.${cd("tenant")},
    'slug', ${alias}.${cd("slug")},
    'name', ${alias}.${cd("name")},
    'description', ${alias}.${cd("description")},
    'subjectTypes', ${subjectTyped ? `to_jsonb(${alias}.${cd("subjectTypes")})` : "'[]'::jsonb"},
    'scope', ${or(alias, "scope", "'tenant'")},
    'forkedFrom', ${or(alias, "forkedFrom", "null")},
    'forkedFromVersion', ${or(alias, "forkedFromVersion", "null")},
    'restricted', ${alias}.${cd("restricted")},
    'purpose', ${or(alias, "purpose", "'automation'")},
    'isDefault', ${or(alias, "isDefault", "false")},
    'createdBy', ${alias}.${cd("createdBy")},
    'createdAt', ${alias}.${cd("createdAt")},
    'updatedAt', ${alias}.${cd("updatedAt")}
  )`,
      alias,
      ctx.extraColumns("definitions", ["fields"]),
    );

  const versionJson = (
    alias: string,
    full: boolean,
  ): string => `jsonb_build_object(
    'id', ${alias}.${cv("id")},
    'definition', ${alias}.${cv("definition")},
    'version', ${alias}.${cv("version")},
    'status', ${alias}.${cv("status")},
    'createdBy', ${alias}.${cv("createdBy")},
    'createdAt', ${alias}.${cv("createdAt")},
    'publishedAt', ${alias}.${cv("publishedAt")},
    'publishedBy', ${alias}.${cv("publishedBy")},
    'owner', ${alias}.${cv("owner")},
    'permissions', to_jsonb(${alias}.${cv("permissions")})${
      full
        ? `,
    'graph', ${alias}.${cv("graph")},
    'compiled', ${alias}.${cv("compiled")},
    'inputSchema', ${alias}.${cv("inputSchema")}`
        : ""
    }
  )`;

  const ownVersions = ctx.owns("versions");
  const stepDescribed = ctx.has("steps", "description");
  const draftColumn = ownVersions ? "" : `, ${cv("status")}`;

  const draftValue = ownVersions
    ? ""
    : `, ${ctx.cast("versions", "status", "'draft'")}`;

  const triggerJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${ct("id")},
    'definition', ${alias}.${ct("definition")},
    'kind', ${alias}.${ct("kind")},
    'config', ${alias}.${ct("config")},
    'enabled', ${alias}.${ct("enabled")},
    'createdAt', ${alias}.${ct("createdAt")},
    'updatedAt', ${alias}.${ct("updatedAt")}
  )`;

  const credentialJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${cc("id")},
    'tenant', ${alias}.${cc("tenant")},
    'kind', ${alias}.${cc("kind")},
    'name', ${alias}.${cc("name")},
    'ref', ${alias}.${cc("ref")},
    'scopes', to_jsonb(${alias}.${cc("scopes")}),
    'createdBy', ${alias}.${cc("createdBy")},
    'createdAt', ${alias}.${cc("createdAt")}
  )`;

  const stepJson = (alias: string): string => `jsonb_build_object(
    'name', ${alias}.${cl("name")},
    'title', ${alias}.${cl("title")},
    'description', ${stepDescribed ? `${alias}.${cl("description")}` : "null::text"},
    'inputSchema', ${alias}.${cl("inputSchema")},
    'outputSchema', ${alias}.${cl("outputSchema")},
    'credentialKind', ${alias}.${cl("credentialKind")},
    'operation', ${alias}.${cl("operation")},
    'updatedAt', ${alias}.${cl("updatedAt")}
  )`;

  const nodeRunJson = (alias: string): string => `jsonb_build_object(
    'run', ${alias}.${cn("run")},
    'node', ${alias}.${cn("node")},
    'status', ${alias}.${cn("status")},
    'attempts', ${alias}.${cn("attempts")},
    'input', ${alias}.${cn("input")},
    'output', ${alias}.${cn("output")},
    'error', ${alias}.${cn("error")},
    'startedAt', ${alias}.${cn("startedAt")},
    'endedAt', ${alias}.${cn("endedAt")}
  )`;

  const alertJson = (alias: string): string => `jsonb_build_object(
    'id', ${alias}.${ca("id")},
    'definition', ${alias}.${ca("definition")},
    'onEvent', ${alias}.${ca("onEvent")},
    'threshold', extract(epoch from ${alias}.${ca("threshold")}),
    'channel', ${alias}.${ca("channel")},
    'createdBy', ${alias}.${ca("createdBy")},
    'createdAt', ${alias}.${ca("createdAt")}
  )`;

  const alertEmit = ctx.record({
    type: "workflow_alert.triggered",
    payload: `jsonb_build_object('alertId', v_alert.${ca("id")}, 'organizationId', v_run.${cr("tenant")}::text, 'definition', v_alert.${ca("definition")}, 'onEvent', v_alert.${ca("onEvent")}, 'channel', v_alert.${ca("channel")}, 'runId', v_run.${cr("id")}, 'status', v_run.${cr("status")}, 'error', v_run.${cr("error")})`,
    subject: `'workflow-runs/' || v_run.${cr("id")}`,
    tenant: `v_run.${cr("tenant")}`,
    key: `'workflow_alert.triggered:' || v_alert.${ca("id")} || ':' || v_run.${cr("id")}`,
    audit: false,
  });

  const fire = `insert into ${f} (${cf("alert")}, ${cf("run")}) values (v_alert.${ca("id")}, v_run.${cr("id")})
      on conflict do nothing;
      if found then
        v_fired := v_fired + 1;${alertEmit === NOTHING ? "" : `\n        ${alertEmit}`}
      end if;`;

  const failedTrigger = ctx.trigger("workflow_runs_alert");

  return {
    id,
    fn,
    d,
    v,
    t,
    w,
    c,
    l,
    n,
    a,
    f,
    o,
    g,
    cd,
    cv,
    ct,
    cw,
    cc,
    cl,
    cn,
    ca,
    cf,
    co,
    cg,
    r,
    cr,
    scoped,
    forked,
    subjectTyped,
    runModes: workflows.has("runs", "mode"),
    runSubjects:
      workflows.has("runs", "subjectType") &&
      workflows.has("runs", "subjectId"),
    nodeRunStatus: (value) => ctx.cast("nodeRuns", "status", value),
    permission,
    nodeOperations,
    operationKeys,
    can,
    holds,
    userHolds,
    ...(ctx.installed("service-accounts")
      ? {
          principal: (tenant: string) =>
            `${ctx.of("service-accounts").fn("default_service_principal")}(${tenant})`,
        }
      : {}),
    allowed,
    granted,
    optedOut,
    forbidden,
    serviceOnly: serviceGrant,
    callable,
    readable,
    definitionReadable,
    hidden,
    definitionJson,
    versionJson,
    draftColumn,
    draftValue,
    triggerKind: (value) => ctx.cast("triggers", "kind", value),
    alertEvent: (value) => ctx.cast("alerts", "onEvent", value),
    ownCredentials: ctx.owns("credentials"),
    stepDescribed,
    tableExtras: {
      triggers: ctx.owns("triggers")
        ? `\ncreate index if not exists workflow_triggers_event_type_idx on ${t} ((${ct("config")} ->> 'type'))
  where ${ct("kind")} = 'event' and ${ct("enabled")};`
        : "",
      credentials: ctx.owns("credentials")
        ? ""
        : `\ncreate unique index if not exists ${sqlIdent(`${ctx.tableName("credentials").name}_${ctx.colName("credentials", "tenant")}_${ctx.colName("credentials", "name")}_key`.slice(0, 63))} on ${c} (${cc("tenant")}, ${cc("name")}) nulls not distinct;`,
    },
    triggerJson,
    credentialJson,
    stepJson,
    nodeRunJson,
    alertJson,
    alertEmit,
    fire,
    failedTrigger,
    broadcast: (topic, event, payload, options) =>
      ctx.broadcast(topic, event, payload, options),
  };
}

/** Triggers, credentials, the step library, node runs and alerts. */
/**
 * The columns a definition gains after its first version, the checks on them
 * and the fork index, for the columns the definitions table has.
 */
export function definitionColumnsSql(
  ctx: BlockSqlContext,
  s: BuilderSql,
): string {
  const { d, cd, scoped } = s;
  const app = ctx.appOwned.includes("definitions");
  const has = (column: string): boolean => ctx.has("definitions", column);

  const add = (column: string, type: string): string =>
    `alter table ${d} add column if not exists ${cd(column)} ${type};`;

  return [
    has("subjectTypes")
      ? add("subjectTypes", "text[] not null default '{}'")
      : undefined,
    scoped
      ? add(
          "scope",
          `text not null default 'tenant'\n  check (${cd("scope")} in ('tenant', 'system'))`,
        )
      : undefined,
    has("forkedFrom")
      ? add(
          "forkedFrom",
          `uuid references ${d} (${cd("id")}) on delete set null`,
        )
      : undefined,
    has("forkedFromVersion")
      ? add(
          "forkedFromVersion",
          `integer check (${cd("forkedFromVersion")} > 0)`,
        )
      : undefined,
    add("restricted", "boolean not null default false"),
    has("purpose")
      ? add(
          "purpose",
          `text not null default 'automation'\n  check (${cd("purpose")} in ('automation', 'lifecycle'))`,
        )
      : undefined,
    has("isDefault")
      ? add("isDefault", "boolean not null default false")
      : undefined,
    scoped && !app
      ? ensureCheck(
          d,
          ctx.naming.rename("workflow_definitions_system_check"),
          `${cd("scope")} = 'tenant' or ${cd("tenant")} is null`,
        )
      : undefined,
    has("subjectTypes") && !app
      ? ensureCheck(
          d,
          ctx.naming.rename("workflow_definitions_subject_types_check"),
          `cardinality(${cd("subjectTypes")}) <= 50 and array_position(${cd("subjectTypes")}, null) is null`,
        )
      : undefined,
    has("forkedFrom")
      ? `create index if not exists ${ctx.naming.rename("workflow_definitions_forked_from_idx")} on ${d} (${cd("forkedFrom")}) where ${cd("forkedFrom")} is not null;`
      : undefined,
  ]
    .filter((line) => line !== undefined)
    .join("\n");
}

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
    update ${t} x set
      ${ct("kind")} = ${triggerKind("kind")},
      ${ct("config")} = coalesce(config, '{}'::jsonb),
      ${ct("enabled")} = coalesce(enabled, true),
      ${ct("updatedAt")} = now()
    where x.${ct("id")} = trigger and x.${ct("definition")} = definition
    returning * into v_row;
    if not found then
      ${fail("WORKFLOW_NOT_FOUND", "No such trigger", "P0002")}
    end if;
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
  select y.${cd("tenant")}, y.${cd("id")}, x.${ct("kind")} into v_tenant, v_definition, v_kind
  from ${t} x join ${d} y on y.${cd("id")} = x.${ct("definition")}
  where x.${ct("id")} = trigger;
  if not found then
    ${fail("WORKFLOW_NOT_FOUND", "No such trigger", "P0002")}
  end if;
  ${hidden("v_definition", "v_tenant", fail("WORKFLOW_NOT_FOUND", "No such trigger", "P0002"))}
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
  delete from ${c} x
  where x.${cc("id")} = credential and ${allowed(`x.${cc("tenant")}`, "manage")}
  returning * into v_row;
  if not found then
    return null;
  end if;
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
  select x.${cr("id")} into v_run from ${r} x
  where x.${cr("id")} = better_supabase.try_column_type(run, (null::${r}).${cr("id")}) or x.${cr("externalId")} = run
  order by x.${cr("id")}::text = run desc
  limit 1;
  if not found then
    return false;
  end if;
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
    update ${a} x set ${ca("onEvent")} = ${alertEvent("on_event")}, ${ca("threshold")} = threshold, ${ca("channel")} = coalesce(channel, '{}'::jsonb)
    where x.${ca("id")} = alert and x.${ca("definition")} = definition
    returning * into v_row;
    if not found then
      ${fail("WORKFLOW_NOT_FOUND", "No such alert", "P0002")}
    end if;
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
