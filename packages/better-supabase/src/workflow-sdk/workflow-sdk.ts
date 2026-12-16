import type { World } from "@workflow/world";
import type { Hook, Run } from "workflow/api";

import { getHookByToken, getRun, start } from "workflow/api";
import { getWorld } from "workflow/runtime";

import type { OutboxEvent, OutboxHandler } from "../blocks/outbox/outbox.ts";
import type {
  Workflows,
  WorkflowPrincipalKind,
  WorkflowStartCall,
  WorkflowStarter,
  WorkflowSubject,
} from "../blocks/workflows/workflows.ts";
import type { Actor, RequestContext } from "../core/plugin.ts";
import type { WorkflowRunMirror } from "./mirror.ts";

import { PERMISSION_CAP_CLAIM } from "../auth/delegation.ts";
import { unwrap, withContext } from "../blocks/queue/envelope.ts";
import { PENDING_RUN_PREFIX } from "../blocks/workflows/pending.ts";
import { subjectAttribute, WORKFLOW_ATTRIBUTES } from "./attributes.ts";
import { mirrorRun, startedRunRecord } from "./mirror.ts";
import { runKeysOf } from "./run-keys.ts";

/** A workflow function (a `"use workflow"` export), typed structurally. */
export type WorkflowFn<
  TArgs extends unknown[] = unknown[],
  TResult = unknown,
> = (...args: TArgs) => Promise<TResult>;

export interface WorkflowContextOptions {
  /** The opaque ticket `bsb.forContext` resolves; wins over `context.ticket`. */
  readonly ticket?: string;
}

/**
 * The actor, tenant and ticket of `context` as plain data, to pass into a
 * workflow as an argument; inside a step, `bsb.forContext(context)` runs as
 * that user with RLS. A delegated token's `client_id`, `scope`,
 * `authorization_details` and `act` chain stay in `claims`, so the step is as
 * narrow as the token; other claims stay out of the run's serialized state.
 * Throws a `TypeError` for an invalid `act` chain or ticket.
 */
export function workflowContext(
  context: RequestContext,
  options: WorkflowContextOptions = {},
): RequestContext {
  return unwrap(withContext(null, context, options)).context;
}

/** The `bsb.tenant`, `bsb.actor` and `bsb.ticket` attributes for `context`. */
export function contextAttributes(
  context: RequestContext,
  options: WorkflowContextOptions = {},
): Record<string, string> {
  const recorded = workflowContext(context, options);
  const ticket = recorded["ticket"];

  return {
    ...(recorded.tenant === undefined
      ? {}
      : { [WORKFLOW_ATTRIBUTES.tenant]: recorded.tenant }),
    ...(recorded.actor?.kind === "user"
      ? { [WORKFLOW_ATTRIBUTES.actor]: recorded.actor.id }
      : {}),
    ...(typeof ticket === "string"
      ? { [WORKFLOW_ATTRIBUTES.ticket]: ticket }
      : {}),
  };
}

export interface StartForOptions {
  /**
   * Starting again with the same key returns the run the first start created,
   * while that run is in the World. Schedules and admission pass
   * `schedule:{id}:{fireAt}` and `admission:{id}`.
   */
  readonly idempotencyKey?: string;
  /**
   * More attributes for the run; `bsb.*` keys are set from the context, and
   * `bsb.principal_kind` and `bsb.principal` only by `runAs` starts.
   */
  readonly attributes?: Readonly<Record<string, string>>;
  /** The record the run belongs to, stored as `bsb.subject`. */
  readonly subject?: WorkflowSubject;
  /** The World to look the key up in. Defaults to the configured one. */
  readonly world?: World;
  /**
   * An opaque ticket, stored as the `bsb.ticket` attribute instead of
   * `context.ticket`. Pass `workflowContext(context, { ticket })` as an
   * argument too, so a step's `bsb.forContext` resolves it.
   */
  readonly ticket?: string;
  /**
   * `0` deletes the run's data as soon as it ends (the SDK's
   * `experimental_retention`). `"default"` leaves the choice to the World.
   */
  readonly retention?: 0 | "default";
  /**
   * The deployment the run executes on, or `"latest"` for the newest one in the
   * environment. Only Worlds with immutable deployments (Vercel) route by it;
   * the Supabase World warns and runs on the current one. The run's argument
   * and result types are `unknown` across deployments.
   */
  readonly deploymentId?: string;
  /**
   * Makes the start idempotent on a hook token, atomically with the run's
   * admission (the SDK's `experimental_hook`). A second start with the same
   * token creates no run and resolves to the run that owns the token. Needs a
   * World with atomic start hooks. Unlike `idempotencyKey`, the token also lets
   * `resumeHook(token)` reach the run at once.
   */
  readonly hook?: StartForHook;
  /**
   * Copies the started run into the `workflows` module's runs, for a World
   * without the Supabase World's trigger (the Vercel World). Pass a
   * service-role `createWorkflows(...).runs`, and `runs` to
   * `registerWorkflowLifecycle` for the end states. Best effort: a failed write
   * is logged and the start still resolves.
   */
  readonly mirror?: WorkflowRunMirror;
}

/** The hook `StartForOptions.hook` creates with the run. */
export interface StartForHook {
  /** The hook token. Non-empty. */
  readonly token: string;
  /**
   * Keeps the token unavailable for at least this many milliseconds after
   * `start()`, also once the run ended. Needs a World with hook retention.
   */
  readonly minRetentionMs?: number;
  /** Data stored with the hook, returned by `getHookByToken`. */
  readonly metadata?: unknown;
}

/**
 * The run a start with idempotency `key` created, while it is in the World.
 * With `tenant`, only a run of that tenant counts, so two tenants can use one
 * key.
 */
export async function runForKey(
  key: string,
  world: World | undefined,
  tenant?: string,
): Promise<string | undefined> {
  const target = world ?? (await getWorld());

  if (target.analytics === undefined) {
    return undefined;
  }

  const page = await target.analytics.runs.list({
    attributes: {
      [WORKFLOW_ATTRIBUTES.key]: key,
      ...(tenant === undefined ? {} : { [WORKFLOW_ATTRIBUTES.tenant]: tenant }),
    },
    pagination: { limit: 1 },
  });

  return page.data[0]?.runId;
}

/**
 * `start(workflow, args)` for the caller in `context`: the run carries
 * `bsb.tenant` and `bsb.actor`, so `workflow_runs` lists it to the tenant and
 * the actor under RLS. With `idempotencyKey`, a run that already has the key is
 * returned instead of starting another. The Supabase World claims the key in
 * `workflow.workflow_run_keys` first, so concurrent starts with one key start
 * one run; other Worlds need `analytics` to look the key up.
 */
export function startFor<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartForOptions = {},
): Promise<Run<TResult>> {
  return startRun(context, workflow, args, options, {});
}

/**
 * Starts `workflow` as a child of the run `context` belongs to: the child
 * carries the same `bsb.tenant`, `bsb.actor` and `bsb.ticket` attributes, and
 * the parent's `subject`, so the tenant and the actor see it in
 * `workflow_runs`. Call it from a step with the `workflowContext(...)` the
 * parent run received as an argument. `options.subject` overrides the
 * parent's.
 */
export function startChild<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartForOptions & { readonly parentSubject?: WorkflowSubject } = {},
): Promise<Run<TResult>> {
  const { parentSubject, ...rest } = options;
  const subject = rest.subject ?? parentSubject;

  return startFor(context, workflow, args, {
    ...rest,
    ...(subject === undefined ? {} : { subject }),
  });
}

/**
 * The run registry methods `startOnce` uses; `createWorkflows(...).runs` has
 * them.
 */
export type StartOnceRegistry = Pick<
  Workflows["runs"],
  "claimForDispatch" | "get" | "record" | "setEngine"
> &
  Partial<Pick<Workflows["runs"], "renewDispatch">>;

export interface StartOnceOptions extends Omit<
  StartForOptions,
  "idempotencyKey"
> {
  /**
   * The idempotency key: one run per key, in the registry or the World's run
   * keys.
   */
  readonly key: string;
  /**
   * The `workflows` module's runs, from a service-role `createWorkflows`. The
   * key is claimed on `workflow_runs` (unique per tenant and key), so it works
   * with any World and survives a World purge. Without it, `startOnce` claims
   * the key in the World: its run keys, or an atomic start hook.
   */
  readonly registry?: StartOnceRegistry;
  /**
   * Seconds the registry leases the key to this start (default 60). While the
   * engine start runs, `startOnce` renews the lease every third of it, so a
   * start slower than the lease is not started again by another caller.
   */
  readonly lease?: number;
  /**
   * Milliseconds a start hook holds the key at least, counted from the start
   * (default one hour). It covers the time between the run's end and the moment
   * `world.analytics` lists the run. Only for a World that claims the key with
   * a start hook of its own, so not with `hook`.
   */
  readonly keyRetentionMs?: number;
}

/**
 * Thrown by `startOnce` when it has no `registry` and the World has neither run
 * keys nor atomic start hooks, so it can't promise a single run for a key.
 */
export class WorkflowRunKeysMissingError extends Error {
  readonly code = "WORKFLOW_RUN_KEYS_MISSING";

  constructor() {
    super(
      "better-supabase: startOnce needs a registry (createWorkflows(...).runs), or a World with run keys or atomic start hooks; use startFor for a best-effort key",
    );
    this.name = "WorkflowRunKeysMissingError";
  }
}

const KEY_RETENTION_MS = 3_600_000;

/**
 * The start hook that claims `key` for the context's tenant. A later start with
 * the token gets a `HookConflictError` that names the run, which `launchRun`
 * resolves to.
 */
function keyHook(
  key: string,
  tenant: string | undefined,
  world: World,
  retentionMs: number = KEY_RETENTION_MS,
): StartForHook {
  return {
    token: `bsb:once:${JSON.stringify([tenant ?? null, key])}`,
    ...(world.capabilities?.hookRetention?.active === true
      ? { minRetentionMs: retentionMs }
      : {}),
  };
}

/**
 * `startFor` with a required idempotency key: every start with `key` resolves
 * to the run the first one created, also when they race. The key is claimed in
 * `registry`, the World's run keys, or an atomic start hook (the Vercel,
 * Postgres and Local Worlds), in that order. A start hook keeps the key while
 * the run is live and for `keyRetentionMs`; after that the run is found in
 * `world.analytics` for as long as the World keeps it.
 */
export function startOnce<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartOnceOptions,
): Promise<Run<TResult>> {
  const { key, registry, lease, keyRetentionMs, ...rest } = options;

  if (typeof key !== "string" || key === "" || key.length > 500) {
    throw new TypeError(
      "better-supabase: startOnce needs a key of 1 to 500 characters",
    );
  }

  if (lease !== undefined && (!Number.isInteger(lease) || lease < 1)) {
    throw new TypeError(
      "better-supabase: startOnce needs a lease of 1 second or more",
    );
  }

  if (
    keyRetentionMs !== undefined &&
    (!Number.isInteger(keyRetentionMs) || keyRetentionMs < 1)
  ) {
    throw new TypeError(
      "better-supabase: startOnce needs a keyRetentionMs of 1 or more",
    );
  }

  const run = async (): Promise<Run<TResult>> => {
    const keyed = { ...rest, idempotencyKey: key };

    if (registry !== undefined) {
      const leased = { registry, lease: lease ?? 60 };

      return startRun(context, workflow, args, keyed, {}, leased);
    }

    const world = rest.world ?? (await getWorld());

    if (runKeysOf(world) !== undefined) {
      return startRun(context, workflow, args, keyed, {});
    }

    if (world.capabilities?.atomicStartHook?.active !== true) {
      throw new WorkflowRunKeysMissingError();
    }

    const hook =
      rest.hook ?? keyHook(key, context.tenant, world, keyRetentionMs);

    return startRun(context, workflow, args, { ...keyed, hook }, {});
  };

  return run();
}

const RUN_AS_ATTRIBUTES: ReadonlySet<string> = new Set([
  WORKFLOW_ATTRIBUTES.principalKind,
  WORKFLOW_ATTRIBUTES.principal,
]);

/**
 * `startFor` with `trusted` applied last: a `runAs` start sets the principal
 * and replaces `bsb.actor` with the user who triggered it (`undefined` removes
 * a key).
 */
async function startRun<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartForOptions,
  trusted: Readonly<Record<string, string | undefined>>,
  leased?: { readonly registry: StartOnceRegistry; readonly lease: number },
): Promise<Run<TResult>> {
  const key = options.idempotencyKey;
  const attributes: Record<string, string> = {};

  for (const [name, value] of Object.entries(options.attributes ?? {})) {
    if (!RUN_AS_ATTRIBUTES.has(name)) {
      attributes[name] = value;
    }
  }

  Object.assign(
    attributes,
    contextAttributes(
      context,
      options.ticket === undefined ? {} : { ticket: options.ticket },
    ),
    options.subject === undefined
      ? {}
      : { [WORKFLOW_ATTRIBUTES.subject]: subjectAttribute(options.subject) },
    key === undefined ? {} : { [WORKFLOW_ATTRIBUTES.key]: key },
  );

  for (const [name, value] of Object.entries(trusted)) {
    if (value === undefined) {
      delete attributes[name];
    } else {
      attributes[name] = value;
    }
  }

  const launch = (): Promise<Run<TResult>> =>
    launchRun(workflow, args, { attributes, options });

  const run =
    key !== undefined && leased !== undefined
      ? await startRegistered({
          ...leased,
          world: options.world,
          key,
          definition: workflowName(workflow),
          context,
          attributes,
          launch,
        })
      : await (key === undefined
          ? launch()
          : startKeyed(key, options.world, context.tenant, launch));

  if (options.mirror !== undefined) {
    await mirrorRun(
      options.mirror,
      startedRunRecord({
        runId: run.runId,
        definition: workflowName(workflow),
        attributes,
      }),
    );
  }

  return run;
}

interface Launch {
  readonly attributes: Readonly<Record<string, string>>;
  readonly options: StartForOptions;
}

/** `HookConflictError` of a refused start, typed structurally. */
function conflictingRun(cause: unknown): string | undefined {
  if (typeof cause !== "object" || cause === null) {
    return undefined;
  }

  // SAFETY: every member is checked below before use.
  const { name, kind, conflictingRunId } = cause as {
    readonly name?: unknown;
    readonly kind?: unknown;
    readonly conflictingRunId?: unknown;
  };

  return name === "HookConflictError" &&
    kind === "start" &&
    typeof conflictingRunId === "string"
    ? conflictingRunId
    : undefined;
}

async function launchRun<TArgs extends unknown[], TResult>(
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  { attributes, options }: Launch,
): Promise<Run<TResult>> {
  const { hook, retention, deploymentId, world } = options;

  if (hook?.token === "") {
    throw new TypeError("better-supabase: a start hook needs a token");
  }

  const base = {
    attributes: { ...attributes },
    ...(world === undefined ? {} : { world }),
    ...(retention === undefined ? {} : { experimental_retention: retention }),
    ...(hook === undefined
      ? {}
      : {
          experimental_hook: {
            token: hook.token,
            ...(hook.minRetentionMs === undefined
              ? {}
              : { experimental_minRetention: hook.minRetentionMs }),
            ...(hook.metadata === undefined ? {} : { metadata: hook.metadata }),
          },
        }),
  };

  try {
    if (deploymentId === undefined) {
      return await start(workflow, args, base);
    }

    // SAFETY: a cross-deployment start types its result as unknown; the caller
    // chose the deployment and owns the workflow's argument and result types.
    return (await start(workflow, args, {
      ...base,
      deploymentId,
    })) as Run<TResult>;
  } catch (cause) {
    const owner = conflictingRun(cause);

    if (owner === undefined) {
      throw cause;
    }

    return getRun<TResult>(owner);
  }
}

function workflowName(workflow: {
  readonly name: string;
  readonly workflowId?: unknown;
}): string {
  const id = workflow.workflowId;

  return typeof id === "string" ? id : workflow.name;
}

const ENGINE = "workflow-sdk";

interface RegisteredStart<TResult> {
  readonly registry: StartOnceRegistry;
  readonly lease: number;
  readonly world: World | undefined;
  readonly key: string;
  readonly definition: string;
  readonly context: RequestContext;
  readonly attributes: Readonly<Record<string, string>>;
  readonly launch: () => Promise<Run<TResult>>;
}

/**
 * Starts the run for `key` once through the run registry: a queued row holds
 * the key, the caller that leases it starts the run and records its id, and a
 * concurrent caller waits for that id. The leaseholder renews the lease while
 * the engine start runs, so a slow start keeps the key. A lease that ran out
 * because its starter died can be claimed again; the new holder first looks the
 * key up in the World, so a run the dead starter created is not started a
 * second time.
 */
async function startRegistered<TResult>(
  input: RegisteredStart<TResult>,
): Promise<Run<TResult>> {
  const { registry, key, lease } = input;
  let pending = "";

  const reserve = (): Promise<string> => {
    pending = `${PENDING_RUN_PREFIX}${crypto.randomUUID()}`;

    return registry
      .record({
        engine: ENGINE,
        externalId: pending,
        definition: input.definition,
        status: "queued",
        ...(input.context.tenant === undefined
          ? {}
          : { tenant: input.context.tenant }),
        ...(input.context.actor?.kind === "user"
          ? { actor: input.context.actor.id }
          : {}),
        attributes: input.attributes,
        idempotencyKey: key,
      })
      .orThrow();
  };

  let id = await reserve();

  for (let attempt = 0; attempt < KEY_WAIT_ATTEMPTS; attempt += 1) {
    const claimed = await registry
      .claimForDispatch({ run: id, lease })
      .orThrow();

    if (claimed !== undefined) {
      // A row another start reserved may already have its engine run, created
      // by a starter that died before it recorded the run id.
      const earlier =
        claimed.externalId === pending
          ? undefined
          : await runForKey(key, input.world, input.context.tenant);

      let run: Run<TResult>;
      const stop = renewWhileStarting(registry, id, lease);

      try {
        run =
          earlier === undefined
            ? await input.launch()
            : getRun<TResult>(earlier);
      } catch (cause) {
        stop();
        // Recording the row's own pending id ends the lease and keeps the row
        // queued, so the next caller starts the run without waiting it out.
        await registry
          .setEngine({
            run: id,
            engine: claimed.engine,
            externalId: claimed.externalId,
          })
          .orThrow()
          .catch(() => undefined);
        throw cause;
      }

      stop();
      await registry
        .setEngine({ run: id, engine: ENGINE, externalId: run.runId })
        .orThrow();

      return run;
    }

    const current = await registry.get(id).orThrow();

    if (current === undefined) {
      // The engine's own report took the row over; recording again resolves
      // the row that now holds the key.
      id = await reserve();
      continue;
    }

    if (!current.externalId.startsWith(PENDING_RUN_PREFIX)) {
      return getRun<TResult>(current.externalId);
    }

    await sleep(KEY_WAIT_MS);
  }

  throw new Error(
    `better-supabase: another start with idempotency key ${JSON.stringify(key)} has not finished`,
  );
}

/**
 * Renews the dispatch lease of `run` every third of `lease` seconds until the
 * returned function is called. A registry without `renewDispatch` keeps the
 * lease it claimed.
 */
function renewWhileStarting(
  registry: StartOnceRegistry,
  run: string,
  lease: number,
): () => void {
  if (registry.renewDispatch === undefined) {
    return () => undefined;
  }

  const timer = setInterval(
    () => {
      registry
        .renewDispatch?.({ run, lease })
        .orThrow()
        .catch(() => undefined);
    },
    Math.max(Math.floor((lease * 1000) / 3), 100),
  );

  return () => {
    clearInterval(timer);
  };
}

const KEY_WAIT_ATTEMPTS = 20;
const KEY_WAIT_MS = 250;

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

/**
 * Starts the run for `key` once. A World with run keys claims the key first, so
 * a concurrent start with the same key waits for the first one's run instead of
 * starting another; other Worlds look the key up in `analytics`.
 */
async function startKeyed<TResult>(
  key: string,
  world: World | undefined,
  tenant: string | undefined,
  launch: () => Promise<Run<TResult>>,
): Promise<Run<TResult>> {
  const target = world ?? (await getWorld());
  const keys = runKeysOf(target);

  if (keys === undefined) {
    const existing = await runForKey(key, target, tenant);

    return existing === undefined ? launch() : getRun<TResult>(existing);
  }

  for (let attempt = 0; attempt < KEY_WAIT_ATTEMPTS; attempt += 1) {
    const claim = await keys.claim(key);

    if (claim.runId !== undefined) {
      return getRun<TResult>(claim.runId);
    }

    if (claim.claimed) {
      // A run started before the key table existed carries the key only as
      // its `bsb.key` attribute.
      const existing = await runForKey(key, target);
      let run: Run<TResult>;

      try {
        run =
          existing === undefined ? await launch() : getRun<TResult>(existing);
      } catch (cause) {
        await keys.release(key).catch(() => undefined);
        throw cause;
      }

      await keys.set(key, run.runId);

      return run;
    }

    await sleep(KEY_WAIT_MS);
  }

  const existing = await runForKey(key, target);

  if (existing === undefined) {
    throw new Error(
      `better-supabase: another start with idempotency key ${JSON.stringify(key)} has not finished`,
    );
  }

  return getRun<TResult>(existing);
}

/**
 * Who an event or schedule start runs as: the publisher, a user who holds the
 * permissions, and the permission keys its steps may use. A step's
 * `bsb.forContext(context)` runs as the publisher, capped to `permissions`, so
 * a publisher who lost one fails the step. The event actor or schedule creator
 * is the run's actor (and `bsb.trigger`) and grants nothing; the publisher is
 * recorded as the run's principal.
 */
export interface WorkflowRunAs {
  readonly publisher: string;
  readonly permissions: readonly string[];
  /** The tenant the steps run in. Defaults to the event's or schedule's. */
  readonly tenant?: string;
  /**
   * What the publisher is, recorded as the run's `principal_kind`: `user`
   * (default), or `service_principal` for the app's service principal (an auth
   * user too, so steps still run as it).
   */
  readonly principalKind?: WorkflowPrincipalKind;
}

/** A fixed `WorkflowRunAs`, or one per start; `null` refuses the start. */
export type WorkflowRunAsFor<T> =
  | WorkflowRunAs
  | ((
      source: T,
    ) =>
      | WorkflowRunAs
      | null
      | undefined
      | Promise<WorkflowRunAs | null | undefined>);

const PRINCIPAL_KINDS: readonly string[] = [
  "user",
  "service_principal",
  "system",
  "external",
] satisfies readonly WorkflowPrincipalKind[];

async function resolveRunAs<T>(
  runAs: WorkflowRunAsFor<T>,
  source: T,
): Promise<WorkflowRunAs | undefined> {
  const resolved = typeof runAs === "function" ? await runAs(source) : runAs;

  if (resolved === null || resolved === undefined) {
    return undefined;
  }

  if (
    typeof resolved.publisher !== "string" ||
    resolved.publisher === "" ||
    !Array.isArray(resolved.permissions) ||
    !resolved.permissions.every((key) => typeof key === "string") ||
    (resolved.principalKind !== undefined &&
      !PRINCIPAL_KINDS.includes(resolved.principalKind))
  ) {
    throw new TypeError(
      "better-supabase: runAs needs a publisher and a list of permission keys",
    );
  }

  return resolved;
}

/**
 * The context and attributes of a start that runs as `runAs`; `trusted`
 * replaces the context's `bsb.actor` with the trigger and records the
 * principal.
 */
function runAsStart(
  runAs: WorkflowRunAs,
  start: {
    readonly tenant: string | undefined;
    readonly trigger: string | undefined;
    readonly ticket?: string | undefined;
  },
): {
  readonly context: RequestContext;
  readonly attributes: Record<string, string>;
  readonly trusted: Readonly<Record<string, string | undefined>>;
} {
  const tenant = runAs.tenant ?? start.tenant;

  return {
    context: workflowContext({
      actor: { id: runAs.publisher, kind: "user" },
      ...(tenant === undefined ? {} : { tenant }),
      claims: { [PERMISSION_CAP_CLAIM]: [...runAs.permissions] },
      ...(start.ticket === undefined ? {} : { ticket: start.ticket }),
    }),
    attributes: {
      [WORKFLOW_ATTRIBUTES.publisher]: runAs.publisher,
      ...(start.trigger === undefined
        ? {}
        : { [WORKFLOW_ATTRIBUTES.trigger]: start.trigger }),
    },
    trusted: {
      [WORKFLOW_ATTRIBUTES.actor]: start.trigger,
      [WORKFLOW_ATTRIBUTES.principalKind]: runAs.principalKind ?? "user",
      [WORKFLOW_ATTRIBUTES.principal]: runAs.publisher,
    },
  };
}

function userContext(call: WorkflowStartCall): RequestContext {
  const actor: Actor | undefined =
    call.actor === undefined ? undefined : { id: call.actor, kind: "user" };

  return {
    ...(actor === undefined ? {} : { actor }),
    ...(call.tenant === undefined ? {} : { tenant: call.tenant }),
  };
}

export interface WorkflowStarterOptions extends Pick<StartForOptions, "world"> {
  /**
   * The publisher a start runs as. Required for schedules: a schedule start
   * without it, or with `null` for it, throws and the tick records the failure.
   * An admission request runs as its actor unless this is set.
   */
  readonly runAs?: WorkflowRunAsFor<WorkflowStartCall>;
  /**
   * The workflow's arguments. Defaults to the stored input. `context` is the
   * context the run starts as, to pass to the workflow for its steps.
   */
  readonly args?: (
    call: WorkflowStartCall,
    context: RequestContext,
  ) => readonly unknown[];
}

/**
 * The `start` callback for `schedules.tick` and `admission.tick` of
 * `better-supabase/blocks/workflows`: looks the workflow up by the name the
 * schedule or request stored and starts it with `startFor`, keyed by the tick's
 * idempotency key. A schedule runs as its `runAs` publisher.
 */
export function workflowStarter(
  workflows: Readonly<Record<string, WorkflowFn<never[]>>>,
  options: WorkflowStarterOptions = {},
): WorkflowStarter {
  return async (call) => {
    const workflow = workflows[call.workflow];

    if (workflow === undefined) {
      throw new Error(
        `better-supabase: no workflow named "${call.workflow}" was passed to workflowStarter`,
      );
    }

    const runAs =
      options.runAs === undefined
        ? undefined
        : await resolveRunAs(options.runAs, call);

    if (runAs === undefined && (call.source === "schedule" || options.runAs)) {
      throw new Error(
        options.runAs === undefined
          ? `better-supabase: the schedule for "${call.workflow}" needs a runAs publisher: pass workflowStarter(workflows, { runAs })`
          : `better-supabase: runAs refused the start of "${call.workflow}"`,
      );
    }

    const started =
      runAs === undefined
        ? { context: userContext(call), attributes: {}, trusted: {} }
        : runAsStart(runAs, { tenant: call.tenant, trigger: call.actor });

    const input = Array.isArray(call.input) ? call.input : [call.input];
    const args = options.args?.(call, started.context) ?? input;

    const run = await startRun(
      started.context,
      workflow,
      // SAFETY: the stored input is the argument list the schedule or request was created with.
      args as never[],
      {
        idempotencyKey: call.idempotencyKey,
        attributes: started.attributes,
        ...(call.subject === undefined ? {} : { subject: call.subject }),
        ...(options.world === undefined ? {} : { world: options.world }),
      },
      started.trusted,
    );

    return run.runId;
  };
}

/**
 * Hook metadata that `authorizeHook` checks: the actor and tenant of `context`,
 * and the permission a tenant member needs to resume it instead.
 */
export function hookMetadata(
  context: RequestContext,
  permission?: string,
): Record<string, string> {
  return {
    ...contextAttributes(context),
    ...(permission === undefined ? {} : { "bsb.permission": permission }),
  };
}

/** `authorizeHook` refused the caller. */
export class HookForbiddenError extends Error {
  readonly status = 403;
  constructor(message: string) {
    super(message);
    this.name = "HookForbiddenError";
  }
}

export interface AuthorizeHookOptions {
  /**
   * Whether the caller holds `permission` in `tenant`, for hooks created with
   * `hookMetadata(context, permission)`, such as an approval any admin of the
   * tenant may give.
   */
  readonly can?: (
    tenant: string,
    permission: string,
  ) => boolean | Promise<boolean>;
}

function stringField(value: unknown, key: string): string | undefined {
  if (typeof value !== "object" || value === null) {
    return undefined;
  }

  const record: Record<string, unknown> = { ...value };
  const field = record[key];

  return typeof field === "string" ? field : undefined;
}

/**
 * The hook for `token` when the caller in `context` may resume it: the actor in
 * its `hookMetadata`, or a member of its tenant whom `can` grants its
 * permission. Throws `HookForbiddenError` otherwise, so a leaked token alone
 * never resumes a run.
 */
export async function authorizeHook(
  token: string,
  context: RequestContext,
  options: AuthorizeHookOptions = {},
): Promise<Hook> {
  const hook = await getHookByToken(token);
  const metadata: unknown = await hook.metadata;
  const actor = context.actor?.kind === "user" ? context.actor.id : undefined;
  const owner = stringField(metadata, WORKFLOW_ATTRIBUTES.actor);

  if (actor !== undefined && owner === actor) {
    return hook;
  }

  const tenant = stringField(metadata, WORKFLOW_ATTRIBUTES.tenant);
  const permission = stringField(metadata, "bsb.permission");

  if (
    actor !== undefined &&
    tenant !== undefined &&
    permission !== undefined &&
    options.can !== undefined &&
    (await options.can(tenant, permission))
  ) {
    return hook;
  }

  throw new HookForbiddenError(
    "better-supabase: the caller may not resume this workflow hook",
  );
}

/** Whether `type` matches `pattern` (`invoice.paid`, `organization.*` or `*`). */
function matches(pattern: string, type: string): boolean {
  if (pattern === "*" || pattern === type) {
    return true;
  }

  return pattern.endsWith(".*") && type.startsWith(pattern.slice(0, -1));
}

export interface StartOnEventOptions<TArgs extends unknown[]> {
  /** Type patterns such as `invoice.paid` or `organization.*`. */
  readonly types: readonly string[];
  /**
   * The workflow's arguments for an event. Defaults to `[event.payload]`.
   * `context` is the event's `workflowContext`, with its ticket.
   */
  readonly args?: (event: OutboxEvent, context: RequestContext) => TArgs;
  /**
   * The opaque ticket for an event's run, stored as `bsb.ticket`; `undefined`
   * for none.
   */
  readonly ticket?: (event: OutboxEvent) => string | undefined;
  /**
   * The publisher each run starts as. The event's actor is recorded as
   * `bsb.trigger` and grants nothing; `null` for an event starts nothing.
   */
  readonly runAs: WorkflowRunAsFor<OutboxEvent>;
  readonly world?: World;
}

/**
 * An outbox handler (`outbox.consume(name, handler)`) that starts `workflow`
 * for each matching event, as its `runAs` publisher in the event's tenant,
 * keyed by `event:{id}` so a redelivered batch starts nothing twice.
 */
export function startOnEvent<TArgs extends unknown[]>(
  workflow: WorkflowFn<TArgs>,
  options: StartOnEventOptions<TArgs>,
): OutboxHandler {
  return async (events) => {
    for (const event of events) {
      if (!options.types.some((pattern) => matches(pattern, event.type))) {
        continue;
      }

      const runAs = await resolveRunAs(options.runAs, event);

      if (runAs === undefined) {
        continue;
      }

      const { context, attributes, trusted } = runAsStart(runAs, {
        tenant: event.tenant ?? undefined,
        trigger: event.actorId ?? undefined,
        ticket: options.ticket?.(event),
      });

      // SAFETY: without `args`, the workflow takes the event payload as its one argument.
      const args = options.args?.(event, context) ?? ([event.payload] as TArgs);
      await startRun(
        context,
        workflow,
        args,
        {
          idempotencyKey: `event:${event.id}`,
          attributes,
          ...(options.world === undefined ? {} : { world: options.world }),
        },
        trusted,
      );
    }
  };
}

export interface ProtectWebHandlerOptions {
  /**
   * Whether the request's caller holds `permission`: resolve the session
   * (`server.context(request)`) and check it, e.g. with `member_can`. Return
   * `undefined` when there is no session (401).
   */
  readonly can: (
    request: Request,
    permission: string,
  ) => boolean | undefined | Promise<boolean | undefined>;
}

function problem(status: 401 | 403): Response {
  return Response.json(
    {
      type: "about:blank",
      title: status === 401 ? "Unauthorized" : "Forbidden",
      status,
    },
    { status, headers: { "content-type": "application/problem+json" } },
  );
}

/**
 * Puts a route of the workflow web UI or a run's stream behind `permission`:
 * answers 401 without a session and 403 without the permission, as
 * `application/problem+json`.
 */
export function protectWebHandler(
  handler: (request: Request) => Response | Promise<Response>,
  permission: string,
  options: ProtectWebHandlerOptions,
): (request: Request) => Promise<Response> {
  return async (request) => {
    const allowed = await options.can(request, permission);

    if (allowed === undefined) {
      return problem(401);
    }

    if (!allowed) {
      return problem(403);
    }

    return handler(request);
  };
}
