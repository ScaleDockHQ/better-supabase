import type { OperationTable } from "../../core/operations.ts";
import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlOperations } from "./permissions-model.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { NOTHING } from "../context.ts";
import {
  activeMembership,
  ensureCheck,
  fail,
  SERVICE_CALLER,
  serviceGrant,
  withExtraFields,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { definitionHidden } from "./workflow-editor-hidden.ts";
import {
  nodeOperationsOf,
  operationKeysOf,
} from "./workflow-editor-operations.ts";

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
