import type { FieldsOf } from "../../core/block-fields.ts";
import type { Result } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  WorkflowPrincipal,
  WorkflowPrincipalKind,
  WorkflowRun,
  WorkflowRunStatus,
  Workflows,
  WorkflowSchedule,
  WorkflowsOptions,
  WorkflowStartCall,
  WorkflowSubject,
  WorkflowTickOptions,
  WorkflowTickResult,
} from "./contract.ts";

import { blockFields, extraFieldsArg } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { assertCron, nextCronRun } from "../../core/cron.ts";
import { dbError } from "../../core/errors.ts";
import { jobResultOf } from "../../core/jobs.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import {
  applyTemporal,
  blockCall,
  errorText,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  pageOf,
  recordOf,
  recordsOf,
  requiredInstant,
  seconds,
  textOf,
} from "../shared.ts";

const STATUSES: ReadonlySet<string> = new Set<WorkflowRunStatus>([
  "queued",
  "running",
  "waiting",
  "completed",
  "failed",
  "cancelled",
]);

function isStatus(text: string): text is WorkflowRunStatus {
  return STATUSES.has(text);
}

/**
 * An engine may add statuses: an unknown one reads as `running`, never as
 * finished.
 */
function statusOf(value: unknown): WorkflowRunStatus {
  const text = textOf(value);

  return isStatus(text) ? text : "running";
}

const PRINCIPAL_KINDS: ReadonlySet<string> = new Set<WorkflowPrincipalKind>([
  "user",
  "service_principal",
  "system",
  "external",
]);

function isPrincipalKind(text: string): text is WorkflowPrincipalKind {
  return PRINCIPAL_KINDS.has(text);
}

/** The subject in `subjectType` and `subjectId`, when both are set. */
function workflowSubjectOf(
  row: Record<string, unknown>,
): WorkflowSubject | undefined {
  const type = optionalText(row["subjectType"]);
  const id = optionalText(row["subjectId"]);

  return type === undefined || id === undefined ? undefined : { type, id };
}

function principalOf(
  row: Record<string, unknown>,
): WorkflowPrincipal | undefined {
  const kind = textOf(row["principalKind"]);

  return isPrincipalKind(kind)
    ? { kind, id: optionalText(row["principalId"]) }
    : undefined;
}

/** A run from the jsonb the module returns, with its extra columns unparsed. */
export function workflowRunOf(row: Record<string, unknown>): WorkflowRun {
  const attributes = row["attributes"];

  return {
    id: textOf(row["id"]),
    engine: textOf(row["engine"]),
    externalId: textOf(row["externalId"]),
    definition: textOf(row["definition"]),
    tenant: optionalText(row["tenant"]),
    actor: optionalText(row["actor"]),
    status: statusOf(row["status"]),
    attributes: isRecord(attributes) ? attributes : {},
    error: optionalText(row["error"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    startedAt: optionalInstant(row["startedAt"]),
    completedAt: optionalInstant(row["completedAt"]),
    cancelRequestedAt: optionalInstant(row["cancelRequestedAt"]),
    subject: workflowSubjectOf(row),
    principal: principalOf(row),
    mode: row["mode"] === "test" ? "test" : "live",
    triggerNode: optionalText(row["triggerNode"]),
    idempotencyKey: optionalText(row["idempotencyKey"]),
    dispatchUntil: optionalInstant(row["dispatchUntil"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function scheduleOf(row: Record<string, unknown>): WorkflowSchedule {
  return {
    id: textOf(row["id"]),
    tenant: optionalText(row["tenant"]),
    name: textOf(row["name"]),
    workflow: textOf(row["workflow"]),
    input: row["input"],
    cron: textOf(row["cron"]),
    timezone: textOf(row["timezone"]),
    nextRunAt: requiredInstant(row["nextRunAt"], "nextRunAt"),
    lastRunAt: optionalInstant(row["lastRunAt"]),
    paused: row["paused"] === true,
    createdBy: optionalText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

const subjectField = (
  subject: WorkflowSubject | undefined,
): { readonly subject?: WorkflowSubject } =>
  subject === undefined ? {} : { subject };

/**
 * The `workflows` module's runs, schedules, semaphores and start admission, for
 * any engine. Run with the user's transport to read what RLS allows; the ticks
 * and `record` need the service role.
 *
 * ```ts
 * const workflows = createWorkflows({ transport: rpcTransport(supabase) });
 * const runs = await workflows.runs.list({ tenant: orgId }).orThrow();
 * ```
 */
export function createWorkflows<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: WorkflowsOptions<S>): Workflows<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const now = (): Temporal.Instant => temporal().Now.instant();
  const fields = blockFields<F>(options.fields, "workflow run fields");

  const parsedRun = async (raw: Record<string, unknown>) => {
    const run = workflowRunOf(raw);
    const parsed = await fields.read(run.fields);

    if (!parsed.ok) {
      return parsed;
    }

    return ok<WorkflowRun<F>>({
      ...run,
      fields: { ...run.fields, ...parsed.data },
    });
  };

  const rawValue = (value: unknown): unknown => value;

  const optionalRun = (
    value: unknown,
  ): Promise<Result<WorkflowRun<F> | undefined>> =>
    isRecord(value) ? parsedRun(value) : Promise.resolve(ok(undefined));

  const tick = (
    claimFn: string,
    options: WorkflowTickOptions,
    each: (row: Record<string, unknown>) => {
      readonly call: WorkflowStartCall;
      readonly done: (run: string) => AsyncResult<unknown>;
    },
  ): AsyncResult<WorkflowTickResult> =>
    call(
      claimFn,
      { lease: options.lease ?? 60, batch: options.batch ?? 50 },
      (value) => recordsOf(value, claimFn),
    ).andThen(async (rows) => {
      let started = 0;
      const failed: { id: string; error: string }[] = [];

      for (const row of rows) {
        const id = textOf(row["id"]);
        const step = each(row);

        try {
          const run = await options.start(step.call);
          const done = await step.done(run);

          if (!done.ok) {
            return err(done.error);
          }

          started += 1;
        } catch (cause) {
          failed.push({ id, error: errorText(cause) });
        }
      }

      return ok({ started, failed });
    });

  const client: Workflows<F> = {
    jobs: {
      get: (id) =>
        client.runs.get(id).map((run) => {
          if (run === undefined) {
            return null;
          }

          const status =
            run.status === "queued"
              ? "pending"
              : run.status === "waiting"
                ? "running"
                : run.status === "cancelled"
                  ? "failed"
                  : run.status;

          return jobResultOf("workflow", run.id, {
            status,
            ...(run.status === "completed" ? { result: run } : {}),
            ...(status === "failed"
              ? {
                  error: dbError(
                    "raised",
                    run.status === "cancelled"
                      ? "The run was cancelled"
                      : (run.error ?? "The run failed"),
                    {
                      hint:
                        run.status === "cancelled"
                          ? "WORKFLOW_RUN_CANCELLED"
                          : "WORKFLOW_RUN_FAILED",
                    },
                  ),
                }
              : {}),
          });
        }),
    },
    runs: {
      list: (query = {}) =>
        call(
          "workflow_runs_list",
          {
            tenant: query.tenant,
            definition: query.definition,
            status: query.status,
            max: query.limit,
            before: instantArg(pageOf(query).cursor),
            before_id: query.cursorId,
            subject_type: query.subject?.type,
            subject_id: query.subject?.id,
            mode: query.mode === "all" ? null : (query.mode ?? "live"),
            definition_ids:
              query.definitionId === undefined
                ? undefined
                : typeof query.definitionId === "string"
                  ? [query.definitionId]
                  : [...query.definitionId],
          },
          (value) => recordsOf(value, "workflow_runs_list"),
        ).andThen(async (rows) => {
          const runs: WorkflowRun<F>[] = [];

          for (const row of rows) {
            const parsed = await parsedRun(row);

            if (!parsed.ok) {
              return parsed;
            }

            runs.push(parsed.data);
          }

          return ok(runs);
        }),
      get: (run) =>
        call("workflow_run_get", { run }, rawValue).andThen(optionalRun),
      requestCancel: (run) =>
        call("request_workflow_cancel", { run }, rawValue).andThen(optionalRun),
      claimForDispatch: ({ run, lease = 60 }) =>
        call("claim_workflow_run_dispatch", { run, lease }, rawValue).andThen(
          optionalRun,
        ),
      renewDispatch: ({ run, lease = 60 }) =>
        call(
          "renew_workflow_run_dispatch",
          { run, lease },
          (value) => value === true,
        ),
      setEngine: ({ run, engine, externalId }) =>
        call(
          "set_workflow_run_engine",
          { run, engine, external_id: externalId },
          rawValue,
        ).andThen(optionalRun),
      record: (run) =>
        AsyncResult.from(() =>
          extraFieldsArg(fields, run.fields ?? {}),
        ).andThen((more) =>
          call(
            "record_workflow_run",
            {
              engine: run.engine,
              external_id: run.externalId,
              definition: run.definition,
              status: run.status,
              tenant: run.tenant,
              actor: run.actor,
              attributes: run.attributes,
              error: run.error,
              started_at: instantArg(run.startedAt),
              completed_at: instantArg(run.completedAt),
              subject_type: run.subject?.type,
              subject_id: run.subject?.id,
              principal_kind: run.principal?.kind,
              principal_id: run.principal?.id,
              mode: run.mode,
              trigger_node: run.triggerNode,
              idempotency_key: run.idempotencyKey,
              ...more,
            },
            textOf,
          ),
        ),
      purge: (purge = {}) =>
        call(
          "purge_workflow_runs",
          {
            older_than:
              purge.olderThan === undefined
                ? undefined
                : seconds(purge.olderThan),
            batch: purge.batch,
          },
          Number,
        ),
    },
    schedules: {
      create: (input) => {
        const timezone = input.timezone ?? "UTC";
        assertCron(input.cron);

        return call(
          "create_workflow_schedule",
          {
            name: input.name,
            workflow: input.workflow,
            cron: input.cron,
            next_run: nextCronRun(input.cron, timezone, now()).toString(),
            payload: { input: input.input ?? [] },
            timezone,
            tenant: input.tenant,
          },
          (value) => scheduleOf(recordOf(value, "create_workflow_schedule")),
        );
      },
      list: (tenant, options) =>
        call("workflow_schedules_list", { tenant }, (value) => {
          const rows = recordsOf(value, "workflow_schedules_list").map(
            scheduleOf,
          );

          return options?.limit === undefined
            ? rows
            : rows.slice(0, options.limit);
        }),
      pause: ({ id, paused = true }) =>
        call(
          "pause_workflow_schedule",
          { schedule: id, paused },
          (value) => value === true,
        ),
      remove: (id) =>
        call(
          "delete_workflow_schedule",
          { schedule: id },
          (value) => value === true,
        ),
      tick: (tickOptions) =>
        tick("claim_due_workflow_schedules", tickOptions, (row) => {
          const schedule = scheduleOf(row);
          const fireAt = requiredInstant(row["fireAt"], "fireAt");

          const after =
            temporal().Instant.compare(fireAt, now()) > 0 ? fireAt : now();

          return {
            call: {
              source: "schedule",
              workflow: schedule.workflow,
              input: schedule.input,
              tenant: schedule.tenant,
              actor: schedule.createdBy,
              idempotencyKey: `schedule:${schedule.id}:${fireAt.toString()}`,
            },
            done: () =>
              call(
                "advance_workflow_schedule",
                {
                  schedule: schedule.id,
                  fired: fireAt.toString(),
                  next_run: nextCronRun(
                    schedule.cron,
                    schedule.timezone,
                    after,
                  ).toString(),
                },
                (value) => value === true,
              ),
          };
        }),
    },
    semaphores: {
      acquire: ({ key, holder, options: semaphore }) =>
        call(
          "acquire_workflow_semaphore",
          {
            key,
            holder,
            max: semaphore.max,
            ttl: seconds(semaphore.ttl ?? 300),
          },
          (value) => value === true,
        ),
      release: ({ key, holder }) =>
        call(
          "release_workflow_semaphore",
          { key, holder },
          (value) => value === true,
        ),
    },
    admission: {
      request: (input) =>
        call(
          "request_workflow_start",
          {
            key: input.key,
            workflow: input.workflow,
            payload: { input: input.input ?? [] },
            tenant: input.tenant,
            actor: input.actor,
            concurrency: input.concurrency,
            debounce:
              input.debounce === undefined
                ? undefined
                : seconds(input.debounce),
            singleton: input.singleton,
            subject_type: input.subject?.type,
            subject_id: input.subject?.id,
          },
          (value) => {
            const row = recordOf(value, "request_workflow_start");

            return {
              id: optionalText(row["id"]),
              status: row["status"] === "dropped" ? "dropped" : "pending",
            };
          },
        ),
      tick: (tickOptions) =>
        tick("claim_workflow_start_requests", tickOptions, (row) => {
          const id = textOf(row["id"]);

          return {
            call: {
              source: "admission",
              workflow: textOf(row["workflow"]),
              input: row["input"],
              tenant: optionalText(row["tenant"]),
              actor: optionalText(row["actor"]),
              ...subjectField(workflowSubjectOf(row)),
              idempotencyKey: `admission:${id}`,
            },
            done: (run) =>
              call(
                "mark_workflow_start_request",
                { request: id, run },
                (value) => value === true,
              ),
          };
        }),
    },
  };

  const hooks = options.hooks ?? {};
  const logger = options.logger ? { logger: options.logger } : {};

  return {
    jobs: client.jobs,
    runs: withBlockHooks(client.runs, hooks.runs, {
      block: "workflows.runs",
      ...logger,
    }),
    schedules: withBlockHooks(client.schedules, hooks.schedules, {
      block: "workflows.schedules",
      ...logger,
    }),
    semaphores: withBlockHooks(client.semaphores, hooks.semaphores, {
      block: "workflows.semaphores",
      ...logger,
    }),
    admission: withBlockHooks(client.admission, hooks.admission, {
      block: "workflows.admission",
      ...logger,
    }),
  };
}
