import type { World } from "@workflow/world";

import type { OutboxEvent, OutboxHandler } from "../blocks/outbox/outbox.ts";
import type {
  WorkflowPrincipalKind,
  WorkflowStartCall,
  WorkflowStarter,
} from "../blocks/workflows/workflows.ts";
import type { Actor, RequestContext } from "../core/plugin.ts";
import type { StartForOptions, WorkflowFn } from "./workflow-sdk.ts";

import { PERMISSION_CAP_CLAIM } from "../auth/delegation.ts";
import { matchesEventType } from "../core/event-pattern.ts";
import { WORKFLOW_ATTRIBUTES } from "./attributes.ts";
import { isWorkflowPrincipalKind } from "./engine.ts";
import { startRun, workflowContext } from "./workflow-sdk.ts";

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
      !isWorkflowPrincipalKind(resolved.principalKind))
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
      if (
        !options.types.some((pattern) => matchesEventType(pattern, event.type))
      ) {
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
