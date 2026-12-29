/* oxlint-disable eslint/max-lines -- the run record (get_job, queue.get and the job source) adds lines past the limit. 1 finding. */
import type { StandardSchemaV1 } from "@standard-schema/spec";

import type { Budget } from "../../core/block-helpers.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type { SqlClient } from "../../postgres/executor.ts";
import type {
  DueSchedule,
  QueueMessageBody,
  QueueMessageRow,
  QueueProvider,
  QueueRpcClient,
  QueueRun,
  QueueStats,
  ScheduleProvider,
  StoredSchedule,
} from "./backends.ts";
import type { JobOutcome } from "./outcome.ts";
import type {
  ClaimOptions,
  DrainAllOptions,
  DrainResult,
  DrainRouteResult,
  EnqueueOptions,
  FailOptions,
  Job,
  JobHandler,
  Queue,
  QueueOptions,
  QueueSchemas,
  RunSchedulesOptions,
  ScheduleOptions,
  SchedulesRouteResult,
  WorkOptions,
} from "./types.ts";

import { blockCall, budget, leaseHeartbeat } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { rpcTransport } from "../../core/block-transport.ts";
import { canonicalJson } from "../../core/canonical-json.ts";
import { tenantFrom, tenantPathsFor } from "../../core/claims.ts";
import { cronRoute } from "../../core/cron-route.ts";
import { nextCronRun } from "../../core/cron.ts";
import { dbError, DbException } from "../../core/errors.ts";
import { jobRef } from "../../core/jobs.ts";
import { kicker, kickHooks } from "../../core/kick.ts";
import { consoleLogger } from "../../core/logger.ts";
import { allTenantsContext } from "../../core/plugin.ts";
import { AsyncResult, err, ok, toDbError } from "../../core/result.ts";
import { sleep } from "../../core/sleep.ts";
import { validate } from "../../core/standard.ts";
import { temporal } from "../../core/temporal-required.ts";
import { nowInstant } from "../../core/temporal.ts";
import {
  applyTemporal,
  asDbError,
  errorText,
  pageOf,
  run,
  seconds,
  toInstant,
} from "../shared.ts";
import {
  millis,
  pgmqPublicBackend,
  sqlOnly,
  unsupportedSchedule,
  sqlQueueProvider,
  transportQueueProvider,
} from "./backends.ts";
import { unwrap, wrapPayload } from "./envelope.ts";
import {
  isPermanent,
  PERMANENT_JOB_CODE,
  PermanentJobError,
  permanentResultError,
  skippedOf,
} from "./outcome.ts";
import { queueRuns } from "./runs.ts";
import { checkSchedulerPair } from "./scheduler-pair.ts";

/**
 * Transient claim errors in a row a lane retries, with backoff, before the loop
 * throws.
 */
const CLAIM_RETRIES = 3;

/** The abort reason of a job whose lease couldn't be extended. */
const LEASE_LOST: unique symbol = Symbol("lease lost");

const TRANSIENT: ReadonlySet<DbError["kind"]> = new Set([
  "network",
  "timeout",
  "serialization",
  "rate_limited",
]);

function toJob(queue: string, row: QueueMessageRow): Job {
  const message = row.message ?? {};
  const { payload, context } = unwrap(message.payload);

  return {
    id: Number(row.id),
    queue,
    payload,
    context,
    attempts: row.attempts,
    maxAttempts: message.max_attempts ?? 5,
    enqueuedAt: toInstant(row.enqueued_at),
    visibleUntil: toInstant(row.visible_until),
    lastError: message.last_error ?? null,
  };
}

const QUEUE_NAME = /^[a-z_][a-z0-9_]{0,46}$/;

/** What `createQueue` stores jobs through. */
export type JobsSource =
  | SqlClient
  | QueueRpcClient
  | BlockTransport
  | QueueProvider;

/**
 * `transport` with every call made through `blockCall`, so a rejection is
 * mapped to a `DbError` (with the app's `mappers` first), as in every block.
 */
function mappedTransport(
  transport: BlockTransport,
  mappers: readonly ErrorMapper[] | undefined,
): BlockTransport {
  return {
    async call(schema, fn, args) {
      const result = await blockCall(transport, schema, mappers)(
        fn,
        args,
        (value) => value,
      );

      if (!result.ok) {
        throw new DbException(result.error);
      }

      return result.data;
    },
  };
}

function backendOf(
  options: Pick<
    QueueOptions,
    "backend" | "sql" | "client" | "transport" | "schema" | "mappers"
  >,
  now: () => Temporal.Instant,
): QueueProvider {
  if (options.backend) {
    return options.backend;
  }

  if (options.sql) {
    return sqlQueueProvider(options.sql, now);
  }

  if (options.client && options.schema) {
    return transportQueueProvider(
      mappedTransport(
        rpcTransport(options.client, { schema: options.schema }),
        options.mappers,
      ),
      { now, schema: options.schema },
    );
  }

  if (options.client) {
    return pgmqPublicBackend(options.client);
  }

  if (options.transport) {
    return transportQueueProvider(
      mappedTransport(options.transport, options.mappers),
      { now, ...(options.schema ? { schema: options.schema } : {}) },
    );
  }

  throw new TypeError(
    "createQueue needs a backend, sql, client or transport to store jobs",
  );
}

const later = (a: Temporal.Instant, b: Temporal.Instant): Temporal.Instant =>
  temporal().Instant.compare(a, b) >= 0 ? a : b;

/** Up to 100 messages go in one `sendBatch`, the Vercel Queues limit. */
const BATCH = 100;

/**
 * Typed jobs on Supabase Queues (pgmq), over the `jobs` SQL module.
 *
 * Pass a service SQL connection (`postgres.admin`, `ctx.sql`) for the full
 * feature set, a service-role `rpcTransport` over the wrappers
 * `blocks.queue.api` writes for the same features over the Data API (or a
 * service-role Supabase client with `schema` set to that schema), a
 * service-role Supabase client to go through the `pgmq_public` RPCs, or any
 * `QueueProvider`. Queue names are lowercase letters, digits and underscores.
 */
export function createQueue<const Q extends QueueSchemas>(
  options: QueueOptions<Q>,
): Queue<Q> {
  applyTemporal(options);
  // SAFETY: without `queues` Q is the default, which `{}` satisfies.
  const queues = options.queues ?? ({} as Q);
  const now = options.now ?? nowInstant;

  for (const name of Object.keys(queues)) {
    if (!QUEUE_NAME.test(name)) {
      throw new TypeError(
        `Queue "${name}": pgmq queue names are lowercase letters, digits and underscores (at most 47)`,
      );
    }
  }

  const transport = backendOf(options, now);
  const scheduler: ScheduleProvider = options.scheduler ?? transport;

  if (options.scheduler) {
    checkSchedulerPair(
      transport,
      options.scheduler,
      options.backend !== undefined,
    );
  }

  const schemaOf = (queue: string): StandardSchemaV1 => {
    const schema = queues[queue];

    if (!schema) {
      throw new TypeError(
        `Unknown queue "${queue}". Queues: ${Object.keys(queues).join(", ")}`,
      );
    }

    return schema;
  };

  const complete = (job: Job, outcome?: JobOutcome): AsyncResult<boolean> =>
    run(() =>
      outcome === undefined
        ? transport.complete(job)
        : transport.complete(job, outcome),
    );

  const fail = ({
    job,
    error,
    ...failOptions
  }: { job: Job; error: unknown } & FailOptions): AsyncResult<
    "queued" | "dead" | null
  > =>
    run(() =>
      failOptions.retry === false
        ? transport.fail(job, errorText(error), failOptions.retryIn, true)
        : transport.fail(job, errorText(error), failOptions.retryIn),
    );

  const claim = ({
    queue,
    ...claimOptions
  }: { queue: string } & ClaimOptions): AsyncResult<Job[]> =>
    run(async () => {
      schemaOf(queue);

      const rows = await transport.read(
        queue,
        claimOptions.lease ?? 300,
        claimOptions.batch ?? 1,
      );

      return rows.map((row) => toJob(queue, row));
    });

  /**
   * Extends the lease of every job in `held` at half the lease, so jobs waiting
   * their turn in a claimed batch don't expire before they run. A job whose
   * lease can't be extended is aborted: another worker may already hold it.
   */
  const heartbeat = (
    held: ReadonlyMap<Job, AbortController>,
    lease: number,
  ): (() => void) | undefined =>
    transport.leases
      ? leaseHeartbeat(lease, () => {
          for (const [job, controller] of held) {
            void run(() => transport.extend(job, lease)).then((extended) => {
              if (!extended.ok || !extended.data) {
                controller.abort(LEASE_LOST);
              }

              return extended;
            });
          }
        })
      : undefined;

  const leaseLost = (job: Job, workOptions: WorkOptions): false => {
    workOptions.onError?.(
      dbError(
        "conflict",
        `The lease on job ${String(job.id)} in "${job.queue}" was lost, so another worker may run it`,
        { code: "JOB_LEASE_LOST" },
      ),
      job,
    );

    return false;
  };

  /**
   * Validates the payload and runs `handler`. A payload that fails the schema
   * is an error result; a handler that throws, or returns an error `Result`,
   * throws.
   */
  const execute = async (
    job: Job,
    handler: JobHandler<unknown>,
    allTenants: boolean | undefined,
    signal: AbortSignal,
  ): Promise<Result<JobOutcome | undefined>> => {
    const payload = await validate(schemaOf(job.queue), job.payload, "payload");

    if (!payload.ok) {
      return payload;
    }

    const context =
      allTenants && job.context.tenant === undefined
        ? allTenantsContext(job.context)
        : job.context;

    const outcome: unknown = await handler(
      payload.data,
      { ...job, payload: payload.data, context },
      signal,
    );

    if (
      typeof outcome === "object" &&
      outcome !== null &&
      "ok" in outcome &&
      outcome.ok === false &&
      "error" in outcome
    ) {
      // SAFETY: the in check above proves outcome has an error field.
      const failure = (outcome as { error: unknown }).error;

      throw permanentResultError(failure)
        ? new PermanentJobError(errorText(failure), { cause: failure })
        : failure;
    }

    return ok(skippedOf(outcome));
  };

  const handle = async (
    job: Job,
    handler: JobHandler<unknown>,
    workOptions: WorkOptions,
    controller: AbortController = new AbortController(),
  ): Promise<boolean | "skipped"> => {
    if (controller.signal.reason === LEASE_LOST) {
      return leaseLost(job, workOptions);
    }

    try {
      const executed = await execute(
        job,
        handler,
        workOptions.allTenants,
        controller.signal,
      );

      if (!executed.ok) {
        await fail({ job, error: executed.error.message });
        workOptions.onError?.(executed.error, job);

        return false;
      }

      if (controller.signal.reason === LEASE_LOST) {
        return leaseLost(job, workOptions);
      }

      const completed = await complete(job, executed.data);

      if (!completed.ok) {
        // The job stays claimed until its lease runs out, then runs again.
        workOptions.onError?.(completed.error, job);

        return false;
      }

      if (!completed.data) {
        return leaseLost(job, workOptions);
      }

      return executed.data === undefined ? true : "skipped";
    } catch (cause) {
      if (controller.signal.reason === LEASE_LOST) {
        return leaseLost(job, workOptions);
      }

      controller.abort();
      await fail(
        isPermanent(cause)
          ? { job, error: cause, retry: false }
          : { job, error: cause },
      );
      // SAFETY: repositories only reject with DbError objects, which carry a kind field.
      workOptions.onError?.(
        typeof cause === "object" && cause !== null && "kind" in cause
          ? (cause as DbError)
          : toDbError(cause),
        job,
      );

      return false;
    }
  };

  const loop = async (
    queue: string,
    handler: JobHandler<unknown>,
    workOptions: WorkOptions,
    forever: boolean,
    spent: Budget = budget(undefined),
  ): Promise<DrainResult> => {
    const concurrency = Math.max(1, workOptions.concurrency ?? 1);
    const lease = workOptions.lease ?? 300;
    const firstWait = workOptions.pollInterval ?? 1000;
    const maxWait = Math.max(firstWait, workOptions.maxPollInterval ?? 30_000);
    let succeeded = 0;
    let failed = 0;
    let skipped = 0;
    // One lane's fatal claim error stops the others before the loop throws.
    const stop = new AbortController();

    const signal = workOptions.signal
      ? AbortSignal.any([workOptions.signal, stop.signal])
      : stop.signal;

    const lanes = Array.from({ length: concurrency }, async () => {
      let wait = firstWait;
      let misses = 0;

      while (!signal.aborted) {
        if (spent.expired()) {
          return;
        }

        const claimed = await claim({
          queue,
          ...workOptions,
          batch: workOptions.batch ?? 1,
        });

        if (!claimed.ok) {
          misses += 1;

          if (misses > CLAIM_RETRIES || !TRANSIENT.has(claimed.error.kind)) {
            stop.abort();
            throw new TypeError(claimed.error.message, {
              cause: claimed.error,
            });
          }

          await sleep(
            Math.min(firstWait * 2 ** (misses - 1), spent.remaining()),
            signal,
          );
          continue;
        }

        misses = 0;

        if (claimed.data.length === 0) {
          if (!forever) {
            return;
          }

          await sleep(wait, signal);
          wait = Math.min(maxWait, wait * 2);
          continue;
        }

        wait = firstWait;

        const held = new Map(
          claimed.data.map((job) => [job, new AbortController()] as const),
        );

        const stopHeartbeat = heartbeat(held, lease);

        try {
          for (const job of claimed.data) {
            const handled = await handle(
              job,
              handler,
              workOptions,
              held.get(job),
            );

            if (handled === false) {
              failed += 1;
            } else {
              succeeded += 1;
              skipped += handled === "skipped" ? 1 : 0;
            }

            held.delete(job);
          }
        } finally {
          stopHeartbeat?.();
        }
      }
    });

    const settled = await Promise.allSettled(lanes);

    for (const lane of settled) {
      if (lane.status === "rejected") {
        throw lane.reason;
      }
    }

    return skipped > 0 ? { succeeded, failed, skipped } : { succeeded, failed };
  };

  const runSchedules = async (
    scheduleOptions: RunSchedulesOptions,
  ): Promise<number> => {
    if (!scheduler.dueSchedules || !scheduler.advanceSchedule) {
      return 0;
    }

    const advanceSchedule = scheduler.advanceSchedule.bind(scheduler);

    const due = await scheduler.dueSchedules(
      scheduleOptions.lease ?? 60,
      scheduleOptions.batch ?? 100,
    );

    const keyOf = (schedule: DueSchedule): string =>
      `schedule:${schedule.name}:${schedule.nextRun.toString()}`;

    let ran = 0;

    const advance = async (schedule: DueSchedule): Promise<void> => {
      const next = millis(
        nextCronRun(
          schedule.cron,
          schedule.timeZone,
          later(now(), schedule.nextRun),
        ),
      );

      if (await advanceSchedule(schedule.name, schedule.nextRun, next)) {
        ran += 1;
      }
    };

    if (transport.sendBatch === undefined || due.length < 2) {
      for (const schedule of due) {
        await transport.send(
          schedule.queue,
          schedule.payload,
          0,
          5,
          keyOf(schedule),
        );
        await advance(schedule);
      }

      return ran;
    }

    const sendBatch = transport.sendBatch.bind(transport);
    const failures: Error[] = [];

    for (const queue of new Set(due.map((schedule) => schedule.queue))) {
      const runs = due.filter((schedule) => schedule.queue === queue);

      for (let start = 0; start < runs.length; start += BATCH) {
        const chunk = runs.slice(start, start + BATCH);

        const sent = await sendBatch(
          queue,
          chunk.map((schedule) => ({
            payload: schedule.payload,
            delay: 0,
            maxAttempts: 5,
            dedupeKey: keyOf(schedule),
          })),
        );

        for (const [index, schedule] of chunk.entries()) {
          const outcome = sent[index];

          if (outcome instanceof Error) {
            failures.push(outcome);
          } else {
            await advance(schedule);
          }
        }
      }
    }

    // Unsent schedules stay due, so the next run sends them again.
    if (failures[0] !== undefined) {
      throw failures[0];
    }

    return ran;
  };

  interface PreparedSchedule {
    readonly name: string;
    readonly cron: string;
    readonly queue: string;
    readonly payload: unknown;
    readonly timeZone: string;
    readonly tenant: string | undefined;
    readonly probe: string | undefined;
  }

  const prepare = async (
    name: string,
    cron: string,
    queue: string,
    payload: unknown,
    scheduleOptions: ScheduleOptions,
    tenantDefault?: string,
  ): Promise<Result<PreparedSchedule>> => {
    const valid = await validate(schemaOf(queue), payload, "payload");

    if (!valid.ok) {
      return valid;
    }

    const timeZone = scheduleOptions.timeZone ?? "UTC";

    try {
      nextCronRun(cron, timeZone, now());
    } catch (cause) {
      return err(
        dbError("validation", errorText(cause), {
          issues: [{ message: errorText(cause), path: [name, "cron"] }],
        }),
      );
    }

    const wrapped = wrapPayload(valid.data, scheduleOptions.context);

    if (!wrapped.ok) {
      return wrapped;
    }

    return ok({
      name,
      cron,
      queue,
      payload: wrapped.data,
      timeZone,
      tenant:
        scheduleOptions.tenant ??
        (scheduleOptions.context
          ? tenantFrom(scheduleOptions.context, tenantPathsFor(undefined))
          : undefined) ??
        tenantDefault,
      probe: scheduleOptions.probe,
    });
  };

  const sameSchedule = (
    current: StoredSchedule,
    prepared: PreparedSchedule,
  ): boolean =>
    current.payload !== undefined &&
    current.cron === prepared.cron &&
    current.timeZone === prepared.timeZone &&
    current.queue === prepared.queue &&
    (current.tenant ?? undefined) === prepared.tenant &&
    (current.probe ?? undefined) === prepared.probe &&
    canonicalJson(current.payload) === canonicalJson(prepared.payload ?? {});

  const write = (prepared: PreparedSchedule): Promise<void> =>
    scheduler.schedule(
      prepared.name,
      prepared.cron,
      prepared.queue,
      prepared.payload,
      prepared.timeZone,
      millis(nextCronRun(prepared.cron, prepared.timeZone, now())),
      prepared.tenant,
      prepared.probe,
    );

  const purge: Queue<Q>["purge"] = (purgeOptions = {}) =>
    run(async () => {
      if (!transport.purge) {
        sqlOnly("purge");
      }

      const backendPurge = transport.purge.bind(transport);

      const interval = (value: number | string | undefined) =>
        value === undefined ? undefined : seconds(value);

      const counts = await Promise.all(
        (purgeOptions.queues ?? Object.keys(queues)).map((queue) => {
          schemaOf(queue);

          return backendPurge(queue, {
            olderThan: interval(purgeOptions.olderThan),
            deadOlderThan: interval(purgeOptions.deadOlderThan),
            batch: purgeOptions.batch,
          });
        }),
      );

      return counts.reduce((sum, count) => sum + count, 0);
    });

  const delayOf = (enqueueOptions: EnqueueOptions): Result<number> => {
    const delay = enqueueOptions.delay;

    if (delay !== undefined && (!Number.isInteger(delay) || delay < 0)) {
      return err(
        dbError("validation", "delay is a whole number of seconds", {
          issues: [
            { message: "Expected a non-negative integer", path: ["delay"] },
          ],
        }),
      );
    }

    return ok(
      delay ??
        (enqueueOptions.runAt
          ? Math.max(
              0,
              Math.ceil(
                (enqueueOptions.runAt.epochMilliseconds -
                  now().epochMilliseconds) /
                  1000,
              ),
            )
          : 0),
    );
  };

  /**
   * The validated payload in its envelope, and the delay, for `enqueue` and
   * `enqueueOnce`.
   */
  const prepareSend = async (
    queue: string,
    payload: unknown,
    enqueueOptions: EnqueueOptions,
  ): Promise<Result<{ message: unknown; delay: number }>> => {
    const valid = await validate(schemaOf(queue), payload, "payload");

    if (!valid.ok) {
      return valid;
    }

    const delay = delayOf(enqueueOptions);

    if (!delay.ok) {
      return delay;
    }

    const message = wrapPayload(
      valid.data,
      enqueueOptions.context,
      enqueueOptions.ticket === undefined
        ? {}
        : { ticket: enqueueOptions.ticket },
    );

    if (!message.ok) {
      return message;
    }

    return ok({ message: message.data, delay: delay.data });
  };

  const getRun = (queue: string, id: number): AsyncResult<QueueRun | null> =>
    run(() => {
      schemaOf(queue);

      return transport.get?.(queue, id) ?? sqlOnly("get");
    });

  const client: Queue<Q> = {
    runs: queueRuns({
      get: getRun,
      declared: (queue) => Object.hasOwn(queues, queue),
    }),
    get: ({ queue, id }) => getRun(queue, id),
    enqueueJob(input) {
      return client
        .enqueue(input)
        .map((id) => jobRef("queue", `${input.queue}:${String(id)}`));
    },
    enqueue({ queue, payload, ...enqueueOptions }) {
      return AsyncResult.from(async () => {
        const prepared = await prepareSend(queue, payload, enqueueOptions);

        if (!prepared.ok) {
          return prepared;
        }

        const { message, delay } = prepared.data;

        return run(() =>
          transport.send(
            queue,
            message,
            delay,
            enqueueOptions.maxAttempts ?? 5,
            enqueueOptions.dedupeKey,
            enqueueOptions.dedupe,
          ),
        );
      });
    },
    enqueueOnce({ queue, payload, options: enqueueOptions }) {
      return AsyncResult.from(async () => {
        const prepared = await prepareSend(queue, payload, enqueueOptions);

        if (!prepared.ok) {
          return prepared;
        }

        const { message, delay } = prepared.data;

        return run(() => {
          if (!transport.sendOnce) {
            sqlOnly("enqueueOnce");
          }

          return transport.sendOnce(
            queue,
            message,
            delay,
            enqueueOptions.maxAttempts ?? 5,
            enqueueOptions.dedupeKey,
          );
        });
      });
    },
    claim,
    complete,
    fail,
    extend: ({ job, lease }) => run(() => transport.extend(job, lease)),
    stats: (names) =>
      run(async () => {
        const list = names ?? Object.keys(queues);

        for (const queue of list) {
          schemaOf(queue);
        }

        if (list.length === 0) {
          // SAFETY: empty list produces an empty record matching the requested keys.
          return {} as Record<(typeof list)[number], QueueStats>;
        }

        if (transport.statsMany && list.length > 1) {
          try {
            const batched = await transport.statsMany(list);

            // SAFETY: statsMany populates an entry for every requested queue name.
            return batched as Record<(typeof list)[number], QueueStats>;
          } catch (cause) {
            const { code } = asDbError(cause);

            if (code !== "42883" && code !== "PGRST202") {
              throw cause;
            }
          }
        }

        const stats = (queue: string): Promise<QueueStats> =>
          transport.stats?.(queue) ?? sqlOnly("stats");

        const entries = await Promise.all(
          list.map(async (queue) => [queue, await stats(queue)] as const),
        );

        // SAFETY: the entries are exactly the requested queue names.
        return Object.fromEntries(entries) as Record<
          (typeof list)[number],
          QueueStats
        >;
      }),
    listDead: ({ queue, ...listOptions }) =>
      run(async () => {
        if (!transport.listDead) {
          sqlOnly("listDead");
        }

        schemaOf(queue);

        const rows = await transport.listDead(
          queue,
          listOptions.limit ?? 100,
          pageOf(listOptions).cursor,
        );

        return rows.map((row) => {
          const message = row.message ?? {};
          const { payload, context } = unwrap(message.payload);

          return {
            id: Number(row.id),
            queue,
            // SAFETY: the payload was validated with this queue's schema at enqueue.
            payload: payload as never,
            context,
            attempts: row.attempts,
            maxAttempts: message.max_attempts ?? 5,
            lastError: message.last_error ?? null,
            enqueuedAt: toInstant(row.enqueued_at),
            diedAt: row.died_at === null ? null : toInstant(row.died_at),
            reason:
              message.dead_reason === "permanent"
                ? ("permanent" as const)
                : ("attempts" as const),
          };
        });
      }),
    retryDead: ({ queue, ...retryOptions }) =>
      run(async () => {
        if (!transport.retryDead) {
          sqlOnly("retryDead");
        }

        schemaOf(queue);

        return transport.retryDead(
          queue,
          retryOptions.ids,
          retryOptions.limit ?? 1000,
        );
      }),
    purge,
    purgeJob: (purgeOptions) => async () => purge(purgeOptions).orThrow(),
    replay: ({ queue, id }) =>
      run(() => {
        if (!transport.replay) {
          sqlOnly("replay");
        }

        return transport.replay(queue, id);
      }),
    schedule({ name, cron, queue, payload, ...scheduleOptions }) {
      return AsyncResult.from(async () => {
        const prepared = await prepare(
          name,
          cron,
          queue,
          payload,
          scheduleOptions,
        );

        if (!prepared.ok) {
          return prepared;
        }

        return run(() => write(prepared.data));
      });
    },
    unschedule: (name, unscheduleOptions = {}) =>
      run(() => scheduler.unschedule(name, unscheduleOptions.tenant)),
    scheduleOnce({ name, at, queue, payload, ...scheduleOptions }) {
      return AsyncResult.from(async () => {
        const valid = await validate(schemaOf(queue), payload, "payload");

        if (!valid.ok) {
          return valid;
        }

        const wrapped = wrapPayload(valid.data, scheduleOptions.context);

        if (!wrapped.ok) {
          return wrapped;
        }

        return run(async () => {
          if (!scheduler.scheduleOnce) {
            unsupportedSchedule("scheduleOnce", scheduler.name);
          }

          await scheduler.scheduleOnce(
            name,
            at,
            queue,
            wrapped.data,
            scheduleOptions.timeZone ?? "UTC",
            scheduleOptions.tenant ??
              (scheduleOptions.context
                ? tenantFrom(scheduleOptions.context, tenantPathsFor(undefined))
                : undefined),
            scheduleOptions.probe,
          );
        });
      });
    },
    getSchedule: (name, getOptions = {}) =>
      run(async () => {
        if (!scheduler.getSchedule) {
          unsupportedSchedule("getSchedule", scheduler.name);
        }

        return (await scheduler.getSchedule(name, getOptions.tenant)) ?? null;
      }),
    enableSchedule: (name, enableOptions = {}) =>
      run(async () => {
        if (!scheduler.enableSchedule) {
          unsupportedSchedule("enableSchedule", scheduler.name);
        }

        return scheduler.enableSchedule(
          name,
          enableOptions.tenant,
          enableOptions.until,
        );
      }),
    disableSchedule: (name, disableOptions = {}) =>
      run(async () => {
        if (!scheduler.disableSchedule) {
          unsupportedSchedule("disableSchedule", scheduler.name);
        }

        return scheduler.disableSchedule(name, disableOptions.tenant);
      }),
    runSchedule: (name, runOptions = {}) =>
      run(async () => {
        if (!scheduler.runScheduleNow) {
          unsupportedSchedule("runSchedule", scheduler.name);
        }

        return scheduler.runScheduleNow(name, runOptions.tenant);
      }),
    ensureSchedules({ definitions, options: ensureOptions }) {
      return AsyncResult.from(async () => {
        const { prefix, tenant } = ensureOptions;

        if (prefix.length === 0) {
          return err(
            dbError(
              "invalid_request",
              "ensureSchedules needs a non-empty prefix",
            ),
          );
        }

        const names = new Set<string>();
        const prepared: PreparedSchedule[] = [];

        for (const definition of definitions) {
          if (
            !definition.name.startsWith(prefix) ||
            names.has(definition.name)
          ) {
            return err(
              dbError(
                "invalid_request",
                names.has(definition.name)
                  ? `Schedule "${definition.name}" is defined twice`
                  : `Schedule "${definition.name}" does not start with "${prefix}"`,
              ),
            );
          }

          names.add(definition.name);

          const ready = await prepare(
            definition.name,
            definition.cron,
            definition.queue,
            definition.payload,
            definition,
            tenant,
          );

          if (!ready.ok) {
            return ready;
          }

          prepared.push(ready.data);
        }

        return run(async () => {
          if (!scheduler.listSchedules) {
            sqlOnly("ensureSchedules");
          }

          const existing = await scheduler.listSchedules({
            prefix,
            ...(tenant === undefined ? {} : { tenant }),
          });

          const stored = new Map(
            existing.map((schedule) => [schedule.name, schedule] as const),
          );

          for (const schedule of prepared) {
            const current = stored.get(schedule.name);

            if (current === undefined || !sameSchedule(current, schedule)) {
              await write(schedule);
            }
          }

          const removed: string[] = [];

          for (const schedule of existing) {
            if (names.has(schedule.name)) {
              continue;
            }

            if (
              await scheduler.unschedule(
                schedule.name,
                schedule.tenant ?? undefined,
              )
            ) {
              removed.push(schedule.name);
            }
          }

          return { scheduled: [...names], removed };
        });
      });
    },
    listSchedules: (filter = {}) =>
      run(async () => {
        if (!scheduler.listSchedules) {
          sqlOnly("listSchedules");
        }

        return (await scheduler.listSchedules(filter)).map(
          ({ payload: _payload, ...info }) => info,
        );
      }),
    unscheduleAll: (filter) =>
      run(() => {
        if (!scheduler.unscheduleTenant) {
          sqlOnly("unscheduleAll");
        }

        return scheduler.unscheduleTenant(filter.tenant);
      }),
    runSchedules: (scheduleOptions = {}) =>
      run(() => runSchedules(scheduleOptions)),
    enqueueScheduledRun: (input) =>
      run(async () => {
        schemaOf(input.queue);

        if (input.probe !== undefined) {
          if (!transport.hasWork) {
            sqlOnly("A schedule probe");
          }

          if (!(await transport.hasWork(input.probe))) {
            return null;
          }
        }

        if (!transport.sendOnce) {
          sqlOnly("enqueueScheduledRun");
        }

        return transport.sendOnce(
          input.queue,
          input.payload,
          0,
          input.maxAttempts ?? 5,
          `schedule:${input.name}:${input.executionId}`,
        );
      }),
    schedulesRoute: (routeOptions) =>
      cronRoute(
        {
          name: "schedules",
          secret: routeOptions.secret,
          problem: routeOptions.problem,
          caller: routeOptions.caller,
        },
        async () => {
          const ran = await run(() => runSchedules(routeOptions));

          if (!ran.ok) {
            routeOptions.onError?.(ran.error);
          }

          const result: SchedulesRouteResult = {
            schedules: ran.ok ? ran.data : 0,
            errors: ran.ok ? 0 : 1,
          };

          return Response.json(result);
        },
      ),
    drain: ({ queue, handler, ...drainOptions }) =>
      loop(queue, handler, drainOptions, false, budget(drainOptions.budgetMs)),
    work: ({ queue, handler, ...workOptions }) =>
      loop(queue, handler, workOptions, true),
    runJob: ({ queue, delivery, handler, ...runOptions }) =>
      run(async () => {
        const job = toJob(queue, {
          id: delivery.id,
          attempts: delivery.attempts,
          enqueued_at: delivery.enqueuedAt,
          visible_until: delivery.visibleUntil ?? new Date(),
          // SAFETY: a delivery carries the body `send` wrote, { payload, max_attempts }.
          message: delivery.message as QueueMessageBody | null,
        });

        let executed: Result<JobOutcome | undefined>;

        try {
          executed = await execute(
            delivery.schedule === undefined
              ? job
              : { ...job, schedule: delivery.schedule },
            handler,
            runOptions.allTenants,
            runOptions.signal ?? new AbortController().signal,
          );
        } catch (cause) {
          if (!isPermanent(cause)) {
            throw cause;
          }

          throw new DbException(
            dbError("invalid_request", errorText(cause), {
              code: PERMANENT_JOB_CODE,
            }),
          );
        }

        if (!executed.ok) {
          throw new DbException(executed.error);
        }
      }),
    async drainAll(
      sweepOptions: DrainAllOptions<Q>,
    ): Promise<DrainRouteResult> {
      for (const queue of Object.keys(sweepOptions.handlers)) {
        schemaOf(queue);
      }

      const spent = budget(sweepOptions.budgetMs ?? 50_000);
      let errors = 0;

      const report = (cause: unknown): void => {
        errors += 1;
        sweepOptions.onError?.(toDbError(cause));
      };

      let scheduled = 0;

      if (sweepOptions.schedules ?? true) {
        const ran = await run(() => runSchedules({}));

        if (ran.ok) {
          scheduled = ran.data;
        } else {
          errors += 1;
          sweepOptions.onError?.(ran.error);
        }
      }

      const results: Record<string, DrainResult> = {};

      const handled = Object.entries(sweepOptions.handlers).filter(
        ([, handler]) => handler !== undefined,
      );

      let ready: ReadonlySet<string> | undefined;

      if (transport.readyQueues && handled.length > 0 && !spent.expired()) {
        try {
          ready = new Set(
            await transport.readyQueues(handled.map(([queue]) => queue)),
          );
        } catch (cause) {
          report(cause);
        }
      }

      for (const [queue, handler] of handled) {
        if (ready !== undefined && !ready.has(queue)) {
          results[queue] = { succeeded: 0, failed: 0 };
          continue;
        }

        if (spent.expired()) {
          break;
        }

        try {
          results[queue] = await loop(
            queue,
            // SAFETY: handlers maps each queue name to the handler for its
            // payload; loop validates the payload with that queue's schema.
            handler as JobHandler<unknown>,
            sweepOptions,
            false,
            spent,
          );
        } catch (cause) {
          report(cause);
          results[queue] = { succeeded: 0, failed: 0 };
        }
      }

      const skipped = Object.values(results).reduce(
        (sum, drained) => sum + (drained.skipped ?? 0),
        0,
      );

      return {
        schedules: scheduled,
        queues: results,
        budgetExhausted: spent.expired(),
        errors,
        ...(skipped > 0 ? { skipped } : {}),
      };
    },
    drainRoute(routeOptions) {
      for (const queue of Object.keys(routeOptions.handlers)) {
        schemaOf(queue);
      }

      return cronRoute(
        {
          name: "drain",
          secret: routeOptions.secret,
          problem: routeOptions.problem,
          caller: routeOptions.caller,
        },
        async (request) => {
          const monitor = routeOptions.monitor;

          const watch = async (fn: () => unknown): Promise<unknown> => {
            try {
              return await fn();
            } catch (cause) {
              routeOptions.onError?.(toDbError(cause));

              return undefined;
            }
          };

          const started = monitor?.onStart
            ? await watch(() => monitor.onStart?.(request))
            : undefined;

          const result = await client.drainAll(routeOptions);

          if (monitor?.onFinish) {
            await watch(() => monitor.onFinish?.(result, started));
          }

          return Response.json(result);
        },
      );
    },
  };

  const logger = options.logger ?? consoleLogger;

  const hooked = withBlockHooks(client, options.hooks, {
    block: "queue",
    logger,
  });

  return withBlockHooks(
    hooked,
    kickHooks<Queue<Q>, Extract<keyof Q, string>>(
      options.kick && kicker(options.kick, logger, "queue"),
      ["enqueue", "enqueueOnce", "replay", "retryDead"],
      // SAFETY: each kicked method's first argument names its queue.
      ([input]) => (input as { queue: Extract<keyof Q, string> }).queue,
    ),
    { block: "queue", logger },
  );
}
