import type { World } from "@workflow/world";
import type { Run } from "workflow/api";

import { getRun, start } from "workflow/api";
import { HookConflictError, WorkflowStartError } from "workflow/errors";
import { getWorld } from "workflow/runtime";

import type { WorkflowSubject } from "../blocks/workflows/contract.ts";
import type { RequestContext } from "../core/plugin.ts";
import type { StartOnceRegistry } from "./keyed-start.ts";
import type { WorkflowRunMirror } from "./mirror.ts";

import { unwrap, withContext } from "../blocks/queue/envelope.ts";
import { sleep } from "../blocks/shared.ts";
import { subjectAttribute, WORKFLOW_ATTRIBUTES } from "./attributes.ts";
import { startKeyed, startRegistered } from "./keyed-start.ts";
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
   * admission (the SDK's `hook` start option). A second start with the same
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
 * `start(workflow, args)` for the caller in `context`: the run carries
 * `bsb.tenant` and `bsb.actor`, so `workflow_runs` lists it to the tenant and
 * the actor under RLS. With `idempotencyKey`, a run that already has the key is
 * returned instead of starting another. The Supabase World claims the key for
 * the context's tenant in `workflow.workflow_run_keys` first, so concurrent
 * starts with one key start one run; other Worlds need `analytics` to look the
 * key up. A key is scoped to the tenant on every World.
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

  const run = async (): Promise<Run<TResult>> => {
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
export async function startRun<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartForOptions,
  trusted: Readonly<Record<string, string | undefined>>,
  leased?: { readonly registry: StartOnceRegistry; readonly lease: number },
): Promise<Run<TResult>> {
  const started = await startRunOutcome(
    context,
    workflow,
    args,
    options,
    trusted,
    leased,
  );

  return started.run;
}

/** A start, and whether it created the run or resolved to an earlier one. */
export interface RunStart<TResult> {
  readonly run: Run<TResult>;
  /** `false` when the start resolved to a run an earlier start created. */
  readonly created: boolean;
}

/** `startRun`, with whether this start created the run. */
export async function startRunOutcome<TArgs extends unknown[], TResult>(
  context: RequestContext,
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  options: StartForOptions,
  trusted: Readonly<Record<string, string | undefined>>,
  leased?: { readonly registry: StartOnceRegistry; readonly lease: number },
): Promise<RunStart<TResult>> {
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

  let created = false;

  const launch = async (): Promise<Run<TResult>> => {
    const launched = await launchRun(workflow, args, { attributes, options });

    ({ created } = launched);

    return launched.run;
  };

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

  return { run, created };
}

interface Launch {
  readonly attributes: Readonly<Record<string, string>>;
  readonly options: StartForOptions;
}

/** The run that owns the token of a start the World refused. */
function conflictingRun(cause: unknown): string | undefined {
  return HookConflictError.is(cause) && cause.kind === "start"
    ? cause.conflictingRunId
    : undefined;
}

const START_ATTEMPTS = 3;
const START_RETRY_MS = 200;

async function launchRun<TArgs extends unknown[], TResult>(
  workflow: WorkflowFn<TArgs, TResult>,
  args: TArgs,
  { attributes, options }: Launch,
): Promise<RunStart<TResult>> {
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
          hook: {
            token: hook.token,
            ...(hook.minRetentionMs === undefined
              ? {}
              : { minRetention: hook.minRetentionMs }),
            ...(hook.metadata === undefined ? {} : { metadata: hook.metadata }),
          },
        }),
  };

  for (let attempt = 1; ; attempt += 1) {
    try {
      if (deploymentId === undefined) {
        return { run: await start(workflow, args, base), created: true };
      }

      // SAFETY: a cross-deployment start types its result as unknown; the
      // caller chose the deployment and owns the workflow's argument and result
      // types.
      const run = (await start(workflow, args, {
        ...base,
        deploymentId,
      })) as Run<TResult>;

      return { run, created: true };
    } catch (cause) {
      const owner = conflictingRun(cause);

      if (owner !== undefined) {
        return { run: getRun<TResult>(owner), created: false };
      }

      // A start with a hook whose outcome is unknown is safe to repeat with
      // the same token: the World admits one candidate, and the repeat either
      // becomes it or is refused with the run that did.
      if (
        hook === undefined ||
        !WorkflowStartError.is(cause) ||
        attempt >= START_ATTEMPTS
      ) {
        throw cause;
      }

      await sleep(START_RETRY_MS * attempt);
    }
  }
}

function workflowName(workflow: {
  readonly name: string;
  readonly workflowId?: unknown;
}): string {
  const id = workflow.workflowId;

  return typeof id === "string" ? id : workflow.name;
}
