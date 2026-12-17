import type { ExtraFields, FieldsOf } from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { AuthorizationHooks } from "../../core/contracts/authorization-hooks.ts";
import type { EntityList, TenantOption } from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  CredentialProvider,
  CredentialRef,
  CredentialToken,
} from "../../credentials/provider.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type {
  Workflows,
  WorkflowRunMode,
  WorkflowSchedule,
  WorkflowStarter,
  WorkflowSubject,
} from "../workflows/workflows.ts";
import type { WorkflowGraph, WorkflowGraphDiff } from "./graph.ts";
import type {
  WorkflowNodeKindDefinition,
  WorkflowNodeKindRow,
} from "./node-kinds.ts";
import type { StarterWorkflow, WorkflowStarters } from "./starters.ts";

export type WorkflowVersionStatus = "draft" | "published" | "archived";

export type WorkflowVersionOwner = "user" | "organization";

export type WorkflowTriggerKind =
  | "manual"
  | "webhook"
  | "schedule"
  | "form"
  | "chat"
  | "event";

/**
 * `tenant`: belongs to one organization. `system`: the app's, with no tenant;
 * every organization can run it, fork it or opt out of it.
 */
export type WorkflowDefinitionScope = "tenant" | "system";

/**
 * What a definition is for: `lifecycle` owns a record's status path, one per
 * record; `automation` reacts to events.
 */
export type WorkflowPurpose = "automation" | "lifecycle";

/** Who a definition grant is for: a user id, a team id or an organization role. */
export type WorkflowGrantPrincipal = "user" | "team" | "role";

/** `edit` implies `run`. */
export type WorkflowGrantAction = "run" | "edit";

export type WorkflowNodeRunStatus =
  | "running"
  | "waiting"
  | "completed"
  | "failed"
  | "skipped";

/** A definition. `F` types the extra columns the `fields` schema describes. */
export interface WorkflowDefinition<F extends object = Record<never, never>> {
  readonly id: string;
  readonly tenant: string | undefined;
  readonly slug: string;
  readonly name: string;
  readonly description: string | undefined;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /**
   * The record types a run can belong to (`run({ subject })`); empty means runs
   * don't take a subject.
   */
  readonly subjectTypes: readonly string[];
  readonly scope: WorkflowDefinitionScope;
  /** The definition it was forked from, while that one exists. */
  readonly forkedFrom: string | undefined;
  /** The source's published version number when it was forked. */
  readonly forkedFromVersion: number | undefined;
  /**
   * Only admins and grant holders may run or edit it; everyone who can read
   * workflows still sees it.
   */
  readonly restricted: boolean;
  readonly purpose: WorkflowPurpose;
  /**
   * The tenant's default lifecycle for its subject types; a system default
   * applies to every tenant that didn't opt out.
   */
  readonly isDefault: boolean;
  /** The published version's number (lists only). */
  readonly published?: number | undefined;
  /** Whether a draft is open (lists only). */
  readonly draft?: boolean;
  /** A fork's source's published version number (lists and `fork`). */
  readonly upstreamVersion?: number | undefined;
  /**
   * Whether the source published a newer version since the fork (lists and
   * `fork`).
   */
  readonly behind?: boolean;
  /** Whether the listed tenant opted out of it (lists with a tenant only). */
  readonly optedOut?: boolean;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

/**
 * The default definition `definitions.resolve` picked, with its published
 * version.
 */
export interface WorkflowResolved<F extends object = Record<never, never>> {
  readonly definition: WorkflowDefinition<F>;
  readonly version: WorkflowVersion;
}

export interface WorkflowDefinitionGrant {
  readonly id: string;
  readonly definition: string;
  readonly principalKind: WorkflowGrantPrincipal;
  readonly principalId: string;
  readonly action: WorkflowGrantAction;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
}

export interface WorkflowVersion {
  readonly id: string;
  readonly definition: string;
  readonly version: number;
  readonly status: WorkflowVersionStatus;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly publishedAt: Temporal.Instant | undefined;
  /**
   * The user who published it; `undefined` for an organization-owned version or
   * one not published.
   */
  readonly publishedBy: string | undefined;
  /**
   * `user` when a user published it (its steps run as that user),
   * `organization` when the service role did (its steps run as the app's
   * service principal); `undefined` until it is published.
   */
  readonly owner: WorkflowVersionOwner | undefined;
  /** The permissions its step nodes need, stored when it was published. */
  readonly permissions: readonly string[];
  /** Set by `get`, `upsert` and `publish`; lists leave it out. */
  readonly graph?: WorkflowGraph;
  /** What the engine's `compile` returned on publish. */
  readonly compiled?: unknown;
  /**
   * The JSON Schema of the input a run takes, as `versions.upsert` stored it;
   * set by `get`, `upsert` and `publish` when the version has one.
   */
  readonly inputSchema?: Readonly<Record<string, unknown>>;
}

export interface WorkflowTrigger {
  readonly id: string;
  readonly definition: string;
  readonly kind: WorkflowTriggerKind;
  /**
   * `schedule`: `{ cron, timezone?, input? }`; `event`: `{ type }`; `form`: `{
   * schema }`; the others are the app's.
   */
  readonly config: Readonly<Record<string, unknown>>;
  readonly enabled: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/**
 * A credential a tenant's steps use, by reference: the row never holds the
 * secret.
 */
export interface WorkflowCredential {
  readonly id: string;
  readonly tenant: string | undefined;
  /** What it is for, matched against a step's `credentialKind`. */
  readonly kind: string;
  readonly name: string;
  readonly ref: CredentialRef;
  readonly scopes: readonly string[];
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
}

/** A step the deployment provides, as the builder's palette shows it. */
export interface WorkflowStepInfo {
  readonly name: string;
  readonly title: string;
  readonly description?: string | undefined;
  /** JSON Schema of the node's config. */
  readonly inputSchema?: Readonly<Record<string, unknown>>;
  readonly outputSchema?: Readonly<Record<string, unknown>>;
  /** The credential kind the step resolves, when it needs one. */
  readonly credentialKind?: string | undefined;
  /**
   * The operation a node of this step checks at publish, in place of
   * `workflow_editor.run`: the provider's entry for it, else the name itself as
   * the permission key. The provider's `workflow.node.<step>` entry still takes
   * precedence.
   */
  readonly operation?: string | undefined;
}

export interface WorkflowNodeRun {
  readonly run: string;
  readonly node: string;
  readonly status: WorkflowNodeRunStatus;
  readonly attempts: number;
  /** The step's input; `undefined` for a run recorded before it was kept. */
  readonly input: unknown;
  readonly output: unknown;
  readonly error: string | undefined;
  readonly startedAt: Temporal.Instant | undefined;
  readonly endedAt: Temporal.Instant | undefined;
}

export interface WorkflowAlert {
  readonly id: string;
  readonly definition: string;
  readonly onEvent: "failed" | "slow";
  /** Seconds a run may stay unfinished (slow alerts). */
  readonly threshold: number | undefined;
  /**
   * Where the app sends it, e.g. `{ type: "email", to }`; the module only
   * stores it.
   */
  readonly channel: Readonly<Record<string, unknown>>;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
}

/** What `start` gets to start a run of a published version, or a test run. */
export interface BuilderStartCall {
  readonly definition: WorkflowDefinition;
  /**
   * The published version (a test run's may be the draft), with its graph and
   * compiled form.
   */
  readonly version: WorkflowVersion;
  readonly input: unknown;
  /** The tenant the run belongs to; for a system definition, the one it runs in. */
  readonly tenant: string | undefined;
  readonly actor: string | undefined;
  /** Pass to the engine so a repeated start returns the same run. */
  readonly idempotencyKey: string;
  /** The trigger that started it, when one did. */
  readonly trigger?: WorkflowTrigger;
  /** The record the run belongs to. */
  readonly subject?: WorkflowSubject;
  /**
   * `test` for `test()`: steps return their stubs and don't run. Default
   * `live`.
   */
  readonly mode?: WorkflowRunMode;
  /** The trigger node the run starts at, in a graph with several. */
  readonly triggerNode?: string;
  /** A test run's step outputs, by node id. */
  readonly stubs?: Readonly<Record<string, unknown>>;
}

/** Starts a run with the engine and returns the engine's run id. */
export type BuilderStarter = ((call: BuilderStartCall) => Promise<string>) & {
  /** The starter contract version. Omitted means 1. */
  readonly apiVersion?: 1;
};

/** The engine's compiled form of a graph, stored with the version on publish. */
export type GraphCompiler = ((graph: WorkflowGraph) => unknown) & {
  /** The compiler contract version. Omitted means 1. */
  readonly apiVersion?: 1;
};

export interface BuilderOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  /**
   * A Standard Schema for the definition's extra columns (the columns your
   * schema files add), keyed by database name. It types and parses them on the
   * `definitions` reads, and validates them on `definitions.upsert`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around `run`, `test` and the methods of each group. */
  readonly hooks?: NoInfer<WorkflowBuilderHooks<FieldsOf<S>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /** The caller's transport: RLS and the module's permissions apply. */
  readonly transport: BlockTransport;
  /**
   * A service-role transport for the calls only the server makes: webhook and
   * event targets, `credentials.resolve`, `nodeRuns.record`, `steps.sync` and
   * `alerts.check`. Defaults to `transport`.
   */
  readonly service?: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** The steps `steps.sync()` writes to the library. */
  readonly steps?: readonly WorkflowStepInfo[];
  /** The app's own node kinds `nodeKinds.sync()` writes to the registry. */
  readonly nodes?: readonly WorkflowNodeKindDefinition[];
  /**
   * The app's starter workflows, which `starters.list()` returns after the
   * defaults; one with a default's `key` replaces it.
   */
  readonly starters?: readonly StarterWorkflow[];
  /**
   * Whether `starters.list()` includes `DEFAULT_STARTER_WORKFLOWS`. Default
   * `true`.
   */
  readonly defaultStarters?: boolean;
  /**
   * Runs on publish and fails it when it throws; the result is stored through
   * `service`. `better-supabase/workflow-sdk/builder` exports `compileGraph`.
   */
  readonly compile?: GraphCompiler;
  /** Starts runs; `better-supabase/workflow-sdk/builder` exports `graphStarter`. */
  readonly start?: BuilderStarter;
  /** The providers credential rows resolve through, picked by `ref.provider`. */
  readonly credentials?: CredentialProvider | readonly CredentialProvider[];
  /**
   * The provider's runtime hooks, usually `server.authorization`.
   * `automation.mayPublish` can refuse a publish, and `automation.runAs` gives
   * the claims `versions.runAs` returns. Without `runAs`, a step runs as the
   * checked publisher (a user, or the tenant's default service principal for an
   * organization-owned version) capped to the stored permissions.
   */
  readonly authorization?: Pick<AuthorizationHooks, "automation">;
  /**
   * The claim the default `runAs` claims carry the tenant in, the app's
   * `claims.tenant`. Default `tenant_id`.
   */
  readonly tenantClaim?: string;
  /**
   * The `workflows` port: the workflows block, which `schedules.sync` writes a
   * schedule trigger's schedule to. Build it with a transport that may create
   * schedules, usually the service role. `createBlocks` passes it.
   */
  readonly workflows?: Pick<Workflows, "schedules">;
}

export interface PublishOptions {
  /**
   * The publisher's verified claims, for `authorization.automation.mayPublish`.
   * A publish with `mayPublish` set and no claims is refused.
   */
  readonly claims?: Readonly<Record<string, unknown>>;
}

export interface DefinitionInput<F extends object = Record<never, never>> {
  readonly tenant?: string;
  /**
   * Lowercase letters, digits and dashes; saving the same slug again renames
   * it.
   */
  readonly slug: string;
  readonly name: string;
  readonly description?: string;
  /** The record types its runs can belong to. Left out keeps the stored ones. */
  readonly subjectTypes?: readonly string[];
  /**
   * `system` needs the service role and no tenant. Fixed once created; left out
   * keeps the stored one (`tenant` for a new definition).
   */
  readonly scope?: WorkflowDefinitionScope;
  /**
   * Changing it needs `workflow_editor.manage`. Left out keeps the stored
   * value.
   */
  readonly restricted?: boolean;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export interface TriggerInput {
  readonly definition: string;
  readonly kind: WorkflowTriggerKind;
  readonly config?: Readonly<Record<string, unknown>>;
  readonly enabled?: boolean;
  /** Updates this trigger instead of creating one. */
  readonly id?: string;
}

export interface CredentialInput {
  readonly tenant?: string;
  readonly kind: string;
  readonly name: string;
  readonly ref: CredentialRef;
  readonly scopes?: readonly string[];
  /**
   * Stores the secret first, through a provider that can (`vaultCredentials`
   * can).
   */
  readonly secret?: string;
}

export interface AlertInput {
  readonly definition: string;
  readonly onEvent: "failed" | "slow";
  readonly channel?: Readonly<Record<string, unknown>>;
  /** Seconds a run may stay unfinished (slow alerts). */
  readonly threshold?: number;
  readonly id?: string;
}

/** A block event an `event` trigger may start a run for. */
export interface WorkflowEventInput {
  /** The event type, e.g. `contact.created`. */
  readonly type: string;
  readonly data?: unknown;
  /** Narrows the triggers to this tenant's definitions and the system's. */
  readonly tenant?: string;
  readonly subject?: string;
  /** An RFC 3339 timestamp; with `id` it keys the run. */
  readonly time?: string;
  /** The event's own id when it has one; it keys the run. */
  readonly id?: string;
}

export interface NodeRunRecord {
  /** The run's id or its engine's id. */
  readonly run: string;
  readonly node: string;
  readonly status: WorkflowNodeRunStatus;
  readonly attempt?: number;
  /** The step's input, kept so the run detail can show it next to the output. */
  readonly input?: unknown;
  readonly output?: unknown;
  readonly error?: string;
}

export interface RunInput {
  readonly definition: string;
  readonly input?: unknown;
  /** Defaults to a fresh key, so every call starts a run. */
  readonly idempotencyKey?: string;
  readonly actor?: string;
  /**
   * The record the run belongs to: its type must be one of the definition's
   * `subjectTypes`, and the caller must be able to read it when the `subjects`
   * module is installed.
   */
  readonly subject?: WorkflowSubject;
  /**
   * The tenant a system definition runs in; ignored for a tenant's own
   * definition.
   */
  readonly tenant?: string;
}

export interface TestRunInput {
  readonly definition: string;
  /** Defaults to the open draft, else the published version. */
  readonly version?: string;
  /** Defaults to the graph's only trigger node. */
  readonly triggerNode?: string;
  readonly input?: unknown;
  /**
   * What each step node returns, by node id. A step without one returns the
   * example in its `outputSchema` (from the `steps` passed to
   * `createWorkflowEditor`: the first `examples` entry, else `default`), else
   * `{ stubbed: true }`. An approval node's stub is its decision (default
   * approved).
   */
  readonly stubs?: Readonly<Record<string, unknown>>;
  readonly subject?: WorkflowSubject;
}

export interface GrantInput {
  readonly definition: string;
  readonly principalKind: WorkflowGrantPrincipal;
  readonly principalId: string;
  readonly action: WorkflowGrantAction;
}

export interface VersionSaveOptions {
  /**
   * The JSON Schema of the input a run of the version takes. Leave it out to
   * keep the draft's current one; a new draft starts from the previous
   * version's.
   */
  readonly inputSchema?: Readonly<Record<string, unknown>>;
}

/**
 * Hooks for `run` and `test`, and for the methods of each group of
 * `WorkflowEditor`.
 */
export type WorkflowBuilderHooks<F extends object = Record<never, never>> =
  BlockHooks<Pick<WorkflowEditor<F>, "run" | "test">> & {
    readonly definitions?: BlockHooks<WorkflowEditor<F>["definitions"]>;
    readonly versions?: BlockHooks<WorkflowEditor<F>["versions"]>;
    readonly triggers?: BlockHooks<WorkflowEditor<F>["triggers"]>;
    readonly credentials?: BlockHooks<WorkflowEditor<F>["credentials"]>;
    readonly steps?: BlockHooks<WorkflowEditor<F>["steps"]>;
    readonly nodeKinds?: BlockHooks<WorkflowEditor<F>["nodeKinds"]>;
    readonly nodeRuns?: BlockHooks<WorkflowEditor<F>["nodeRuns"]>;
    readonly alerts?: BlockHooks<WorkflowEditor<F>["alerts"]>;
    readonly starters?: BlockHooks<WorkflowEditor<F>["starters"]>;
  };

/** What `definitions.page`, `facets` and `count` take and return. */
export type DefinitionList<F extends object> = EntityList<
  WorkflowDefinition<F>,
  TenantOption
>;

export interface WorkflowEditor<F extends object = Record<never, never>> {
  readonly definitions: {
    upsert(input: DefinitionInput<F>): AsyncResult<WorkflowDefinition<F>>;
    /**
     * The tenant's definitions; with a tenant, the system definitions too,
     * marked `optedOut` when it opted out. `subjectType` keeps the ones that
     * run on that record type.
     *
     * A capped convenience; `page` pages by keyset (ADR 1077).
     */
    list(input?: {
      tenant?: string | undefined;
      limit?: number;
      filter?: { readonly subjectType?: string } | undefined;
    }): AsyncResult<readonly WorkflowDefinition<F>[]>;
    /**
     * Keyset `page`, `facets` and `count` of the definitions (ADR 1077), by
     * name unless `sort` says otherwise. Pass `organizationId` for the tenant's
     * definitions and the system ones.
     */
    readonly page: DefinitionList<F>["page"];
    readonly facets: DefinitionList<F>["facets"];
    readonly count: DefinitionList<F>["count"];
    /** One definition by id, or a `not_found` error. */
    getDefinition(id: string): AsyncResult<WorkflowDefinition<F>>;
    remove(id: string): AsyncResult<boolean>;
    /**
     * Copies a system definition's (or the tenant's own) published graph into a
     * new definition in `tenant` as its draft. The fork doesn't opt the tenant
     * out of the source; call `optOut` for that.
     */
    fork(input: {
      readonly source: string;
      readonly tenant: string;
      readonly slug: string;
    }): AsyncResult<WorkflowDefinition<F>>;
    /**
     * Opts a tenant out of a definition, or back in with `optedOut: false`
     * (`workflow_editor.manage`).
     */
    optOut(input: {
      readonly tenant: string;
      readonly definition: string;
      readonly optedOut?: boolean;
    }): AsyncResult<boolean>;
    /**
     * Sets what the definition is for and whether it is its tenant's default
     * (`workflow_editor.manage`; the service role for a system one). Only a
     * lifecycle definition, which names its subject types, is a default;
     * marking one clears the tenant's other default for those subject types.
     */
    setPurpose(
      input: { id: string; purpose: WorkflowPurpose } & {
        readonly isDefault?: boolean;
      },
    ): AsyncResult<WorkflowDefinition<F>>;
    /**
     * The default definition for `purpose` (default `lifecycle`) in `tenant`,
     * with its published version: the tenant's own first, then a system one it
     * didn't opt out of. `subjectType` picks a default that names it.
     */
    resolve(
      input: { tenant: string } & {
        readonly purpose?: WorkflowPurpose;
        readonly subjectType?: string;
      },
    ): AsyncResult<WorkflowResolved<F> | undefined>;
    readonly grants: {
      /**
       * Grants run or edit on a restricted definition
       * (`workflow_editor.manage`).
       */
      add(input: GrantInput): AsyncResult<boolean>;
      remove(input: GrantInput): AsyncResult<boolean>;
      list(definition: string): AsyncResult<readonly WorkflowDefinitionGrant[]>;
    };
  };
  readonly versions: {
    /** Saves the draft: updates the open one, or opens the next version. */
    upsert(
      input: { definition: string; graph: WorkflowGraph } & VersionSaveOptions,
    ): AsyncResult<WorkflowVersion>;
    /**
     * Compiles the graph with `compile`, then publishes as the caller; the
     * previous version is archived. The caller must hold every permission the
     * step nodes need (`WORKFLOW_PUBLISHER_FORBIDDEN` otherwise), and
     * `authorization.automation.mayPublish` must allow it when set. The
     * compiled form is stored through `service` only, and not at all without
     * it.
     */
    publish(
      input: { version: string } & PublishOptions,
    ): AsyncResult<WorkflowVersion>;
    list(
      definition: string,
      options?: { readonly limit?: number },
    ): AsyncResult<readonly WorkflowVersion[]>;
    get(version: string): AsyncResult<WorkflowVersion | undefined>;
    diff(input: { from: string; to: string }): AsyncResult<WorkflowGraphDiff>;
    /**
     * The claims a step of `version` runs with (through `service`): the
     * publisher's (a user, or the tenant's default service principal), narrowed
     * to the stored permissions, from `authorization.automation.runAs` or
     * capped by `bsb_permission_cap` without it. A publisher who is gone or no
     * longer holds a stored permission, a `runAs` that returns `null`, and an
     * organization-owned version with no service principal and no `runAs` are a
     * `forbidden` error (`WORKFLOW_PUBLISHER_REVOKED`); there is no fallback to
     * the service role. Call it inside every step.
     */
    runAs(input: {
      version: string | undefined;
      tenant?: string | undefined;
    }): AsyncResult<Readonly<Record<string, unknown>>>;
  };
  /**
   * Starts a run of the published version: `workflow_editor.run` in its tenant,
   * a run grant on a restricted definition, and not opted out
   * (`WORKFLOW_OPTED_OUT`).
   */
  run(input: RunInput): AsyncResult<string>;
  /**
   * Starts a test run (`workflow_editor.write`, and an edit grant on a
   * restricted definition): mode `test`, steps return their stubs and never
   * run, sleeps are skipped, and it fires no alerts or outbox events.
   */
  test(input: TestRunInput): AsyncResult<string>;
  readonly triggers: {
    upsert(input: TriggerInput): AsyncResult<WorkflowTrigger>;
    list(
      definition: string,
      options?: { readonly limit?: number },
    ): AsyncResult<readonly WorkflowTrigger[]>;
    remove(id: string): AsyncResult<boolean>;
    /** A new token for a webhook trigger; the old one stops working. Shown once. */
    rotateToken(id: string): AsyncResult<string>;
    /**
     * A route handler for webhook triggers: the token is the last path segment
     * or a `Bearer` header, the JSON body is the input, and an
     * `Idempotency-Key` header keys the start. Answers 202 with `{ runId }`.
     */
    webhook(request: Request): Promise<Response>;
    /**
     * Starts a run for each enabled `event` trigger whose `config.event` is
     * `event.type` (or a `prefix.*` pattern that covers it): the run's input is
     * `{ type, data, tenant, subject, time }` and its key is the trigger plus
     * the event, so a redelivered event starts nothing twice. Uses `service`.
     * Resolves to the started run ids; a trigger that fails to start is skipped
     * and the first error is returned only when no run started. Never throws.
     * `subscribeEventTriggers` calls it for each block event.
     */
    fire(event: WorkflowEventInput): AsyncResult<readonly string[]>;
    /**
     * Creates or updates the `workflows` schedule of a schedule trigger (its
     * `config.cron`), named `builder-trigger:<id>`. Uses `service`.
     */
    syncSchedule(input: {
      trigger: WorkflowTrigger;
      tenant?: string | undefined;
    }): AsyncResult<WorkflowSchedule>;
    /**
     * The `start` for `workflows.schedules.tick`: starts `builder:<definition>`
     * schedules here and passes the others to `fallback`.
     */
    starter(fallback?: WorkflowStarter): WorkflowStarter;
  };
  readonly credentials: {
    list(
      tenant?: string,
      options?: { readonly limit?: number },
    ): AsyncResult<readonly WorkflowCredential[]>;
    create(input: CredentialInput): AsyncResult<WorkflowCredential>;
    /** The URL that connects the account, for providers that authorize. */
    authorize(input: {
      id: string;
      options: { readonly redirectUri: string; readonly state?: string };
    }): AsyncResult<string>;
    /** Deletes the row, then revokes the secret it names. */
    revoke(id: string): AsyncResult<boolean>;
    /**
     * The token for a credential, with the app subject and the row's scopes
     * (service role; call it inside a step).
     */
    resolve(id: string): AsyncResult<CredentialToken>;
  };
  readonly steps: {
    /** Replaces the library with `steps` (service role). */
    sync(steps?: readonly WorkflowStepInfo[]): AsyncResult<number>;
    list(options?: {
      readonly limit?: number;
    }): AsyncResult<readonly WorkflowStepInfo[]>;
  };
  /** The registry of the app's own node kinds (`defineNodeKind`). */
  readonly nodeKinds: {
    /** Replaces the registry with `kinds` (service role). */
    sync(kinds?: readonly WorkflowNodeKindDefinition[]): AsyncResult<number>;
    list(): AsyncResult<readonly WorkflowNodeKindRow[]>;
  };
  readonly nodeRuns: {
    /** Records a node's status and pings `workflow-run:<id>` (service role). */
    record(input: NodeRunRecord): AsyncResult<boolean>;
    list(run: string): AsyncResult<readonly WorkflowNodeRun[]>;
  };
  readonly alerts: {
    upsert(input: AlertInput): AsyncResult<WorkflowAlert>;
    list(definition: string): AsyncResult<readonly WorkflowAlert[]>;
    remove(id: string): AsyncResult<boolean>;
    /**
     * Fires the slow alerts that are due (service role); returns how many
     * fired.
     */
    check(options?: { readonly batch?: number }): AsyncResult<number>;
  };
  /**
   * Ready-made workflows a member starts from: the defaults and the app's
   * `starters`. `create` writes a draft and disabled triggers.
   */
  readonly starters: WorkflowStarters<F>;
}
