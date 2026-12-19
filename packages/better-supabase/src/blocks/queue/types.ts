import type { StandardSchemaV1 } from "@standard-schema/spec";

import type { AuthorizationDetail } from "../../auth/delegation.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { CronCaller } from "../../core/cron-route.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { JobRef, JobSource } from "../../core/jobs.ts";
import type { Kick } from "../../core/kick.ts";
import type { Logger } from "../../core/logger.ts";
import type { Actor, RequestContext } from "../../core/plugin.ts";
import type { BlockProblemOptions } from "../../core/problem.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { SqlClient } from "../../postgres/executor.ts";
import type { BlockTemporalOptions, CursorPageOptions } from "../shared.ts";
import type {
  QueueProvider,
  QueueRpcClient,
  QueueRun,
  QueueStats,
  ScheduleProvider,
} from "./backends.ts";

export type QueueSchemas = Readonly<Record<string, StandardSchemaV1>>;

type PayloadIn<
  Q extends QueueSchemas,
  N extends keyof Q,
> = StandardSchemaV1.InferInput<Q[N]>;

/** The payload a handler of queue `N` gets, after its schema ran. */
export type PayloadOut<
  Q extends QueueSchemas,
  N extends keyof Q,
> = StandardSchemaV1.InferOutput<Q[N]>;

/**
 * What a job records about the request that enqueued it, under wire names: the
 * actor, the tenant, the ticket, and the delegation of the token, so
 * `bsb.forContext(job.context)` runs the job under the same terms.
 */
export interface JobContext {
  readonly actor?: Actor;
  readonly tenant?: string;
  /**
   * The RFC 8693 `act` claim: a support or impersonated session (a read-only
   * support session stays read-only), or the full chain of an OAuth client or
   * agent.
   */
  readonly act?: Readonly<Record<string, unknown>>;
  /** The OAuth client of a delegated token. */
  readonly client_id?: string;
  /** The scopes the user granted the client, space-separated. */
  readonly scope?: string;
  /** The token's RFC 9396 authorization details. */
  readonly authorization_details?: readonly AuthorizationDetail[];
  /** The opaque ticket `forContext` resolves into the context the job runs as. */
  readonly ticket?: string;
  /** The permission keys a `forContext({ permissions })` cap left the work. */
  readonly bsb_permission_cap?: readonly string[];
}

export interface Job<P = unknown> {
  /** The pgmq message id. */
  readonly id: number;
  readonly queue: string;
  readonly payload: P;
  /** 1 on the first run (pgmq's `read_ct`). */
  readonly attempts: number;
  readonly maxAttempts: number;
  readonly enqueuedAt: Temporal.Instant;
  /** End of the lease: the job becomes claimable again after this. */
  readonly visibleUntil: Temporal.Instant;
  readonly lastError: string | null;
  /**
   * The actor and tenant recorded at enqueue, ready for
   * `bsb.forContext(job.context)`, which runs as that user with RLS. Without a
   * recorded tenant, `membershipsExtension()` applies its `onMissing` unless
   * the worker runs with `allTenants: true`.
   */
  readonly context: RequestContext;
  /**
   * The schedule run that enqueued the job, when a push delivery carried one (a
   * Vercel schedule on `vercelQueueRoute`).
   */
  readonly schedule?: ScheduledRun;
}

/** One run of a schedule, as an external scheduler reported it. */
export interface ScheduledRun {
  /** The schedule name, as `jobs.schedule` took it. */
  readonly name: string;
  /** The same for every delivery of the run; dedupe on it. */
  readonly executionId: string;
  /** When the schedule matched, before jitter. */
  readonly scheduledAt: Temporal.Instant;
}

export interface EnqueueOptions {
  /** Run no earlier than this. */
  readonly runAt?: Temporal.Instant;
  /**
   * Whole seconds to wait before running; a fraction or a negative number is a
   * `validation` error.
   */
  readonly delay?: number;
  /** Defaults to 5. After this many failed attempts the job is archived as dead. */
  readonly maxAttempts?: number;
  /**
   * While a job with this key is waiting or running, enqueueing again returns
   * its id. SQL connections only.
   */
  readonly dedupeKey?: string;
  /**
   * Which jobs with the same `dedupeKey` take the enqueue: `"always"` (the
   * default) a waiting or running one, `"waiting"` only one no worker has
   * claimed yet, so a change made during a run queues one follow-up (a
   * debounce).
   */
  readonly dedupe?: "always" | "waiting";
  /**
   * The request context whose actor and tenant the job records, next to the
   * payload. The tenant is `context.tenant`, the one `membershipsExtension()`
   * resolved, or the `tenant_id` claim (then `app_metadata.tenant_id`). A
   * delegated token's `client_id`, `scope`, `authorization_details` and `act`
   * chain are recorded too; an invalid `act` chain fails with `forbidden`.
   */
  readonly context?: RequestContext;
  /**
   * An opaque ticket, recorded instead of `context.ticket`.
   * `bsb.forContext(job.context)` resolves it through the authorization
   * provider's `tickets.subject` and runs as the context it returns.
   */
  readonly ticket?: string;
}

export interface EnqueueOnceOptions extends Omit<
  EnqueueOptions,
  "dedupeKey" | "dedupe"
> {
  /** The key that makes the enqueue happen once. */
  readonly dedupeKey: string;
}

export interface EnqueueOnceResult {
  readonly id: number;
  /** True when a job with the key already existed; `id` is that job. */
  readonly duplicate: boolean;
}

export interface ScheduleOptions {
  /** The actor and tenant every scheduled run records, as in `enqueue`. */
  readonly context?: RequestContext;
  /**
   * The tenant the schedule belongs to, for `listSchedules({ tenant })` and
   * `unscheduleAll({ tenant })`. Defaults to the tenant of `context`. Needs
   * `blocks.queue.options.scheduler: "drain"` or `vercelScheduler`.
   */
  readonly tenant?: string;
  /**
   * The IANA time zone the cron fields are read in. Defaults to `UTC`. Other
   * zones need `blocks.queue.options.scheduler: "drain"` or `vercelScheduler`.
   */
  readonly timeZone?: string;
  /**
   * A SQL function without arguments that returns boolean, such as
   * `app.has_overdue_invoices`. A due run whose probe returns false enqueues
   * nothing: pg_cron and the drain keep the schedule due, the Vercel bridge
   * skips that run. `vercelScheduler` without a bridge rejects it.
   */
  readonly probe?: string;
}

export interface UnscheduleOptions {
  /** The tenant the schedule was written with, for `vercelScheduler`. */
  readonly tenant?: string;
}

/** One run another scheduler fired, for `enqueueScheduledRun`. */
export interface ScheduledRunInput {
  readonly name: string;
  readonly queue: string;
  /** The payload as the schedule stored it, with its recorded context. */
  readonly payload: unknown;
  /** Each id enqueues once, so a redelivered run doesn't run twice. */
  readonly executionId: string;
  /** Checked first; a false probe skips this run. */
  readonly probe?: string;
  /** Defaults to 5. */
  readonly maxAttempts?: number;
}

/** One schedule of the set `ensureSchedules` keeps. */
export interface ScheduleDefinition<
  Q extends QueueSchemas,
  N extends Extract<keyof Q, string> = Extract<keyof Q, string>,
> extends ScheduleOptions {
  readonly name: string;
  readonly cron: string;
  readonly queue: N;
  readonly payload: PayloadIn<Q, N>;
}

/** Each queue's `ScheduleDefinition`, so `payload` follows `queue`. */
export type ScheduleDefinitions<Q extends QueueSchemas> = {
  readonly [N in Extract<keyof Q, string>]: ScheduleDefinition<Q, N>;
}[Extract<keyof Q, string>];

export interface EnsureSchedulesOptions {
  /**
   * The set's name prefix, such as `workflow:`. Every definition's name starts
   * with it, and existing schedules under it that the set doesn't name are
   * removed.
   */
  readonly prefix: string;
  /**
   * Only this tenant's schedules under the prefix are compared and removed, and
   * definitions without their own tenant get it.
   */
  readonly tenant?: string;
}

export interface EnsureSchedulesResult {
  /** The names written, in the order given. */
  readonly scheduled: readonly string[];
  /** Schedules under the prefix that the set no longer names. */
  readonly removed: readonly string[];
}

export interface ListDeadOptions extends CursorPageOptions<number> {
  /** Defaults to 100, at most 1000. */
  readonly limit?: number;
  /** Only dead letters with a lower id, for the next page. */
  readonly cursor?: number;
}

export interface RetryDeadOptions {
  /** The dead letters to retry. Defaults to the newest `limit`. */
  readonly ids?: readonly number[];
  /** Defaults to 1000. */
  readonly limit?: number;
}

export interface PurgeJobsOptions<N extends string = string> {
  readonly queues?: readonly N[];
  /** Seconds, or an interval such as `"7 days"`. */
  readonly olderThan?: number | string;
  /** Seconds, or an interval such as `"30 days"`. */
  readonly deadOlderThan?: number | string;
  /** Defaults to 10000. */
  readonly batch?: number;
}

/** A dead letter as `listDead` returns it. */
export interface DeadJob<P = unknown> {
  readonly id: number;
  readonly queue: string;
  /** The stored payload, unvalidated: its schema may have changed since. */
  readonly payload: P;
  readonly context: RequestContext;
  readonly attempts: number;
  readonly maxAttempts: number;
  readonly lastError: string | null;
  readonly enqueuedAt: Temporal.Instant;
  /** When it was archived as dead. */
  readonly diedAt: Temporal.Instant | null;
  readonly reason: "attempts" | "permanent";
}

export interface RunSchedulesOptions {
  /** Seconds a claimed schedule stays leased. Defaults to 60. */
  readonly lease?: number;
  /** Defaults to 100. */
  readonly batch?: number;
}

export interface DrainOptions extends Omit<
  WorkOptions,
  "pollInterval" | "maxPollInterval" | "signal"
> {
  /** Stop claiming after this many ms; claimed jobs still finish. */
  readonly budgetMs?: number;
}

export interface DrainAllOptions<Q extends QueueSchemas> extends Omit<
  DrainOptions,
  "onError"
> {
  /** The queues to drain, in order, with their handlers. */
  readonly handlers: {
    readonly [N in Extract<keyof Q, string>]?: JobHandler<PayloadOut<Q, N>>;
  };
  /** Total time in ms for schedules and queues. Defaults to 50000. */
  readonly budgetMs?: number;
  /** Enqueue due schedules first (the drain scheduler). Defaults to true. */
  readonly schedules?: boolean;
  readonly onError?: (error: DbError, job?: Job) => void;
}

export interface DrainRouteOptions<Q extends QueueSchemas>
  extends DrainAllOptions<Q>, BlockProblemOptions {
  /**
   * The bearer token callers send (`Authorization: Bearer <secret>`), such as
   * Vercel's `CRON_SECRET`. Required unless `caller` is set.
   */
  readonly secret: string | undefined;
  /**
   * `"vercel-schedule"` also accepts a Vercel schedule run (`ce-type:
   * com.vercel.schedule.v1beta`) without the secret. Safe only on a private
   * function with a `schedule/v1beta` trigger, which has no public URL.
   */
  readonly caller?: CronCaller;
  /** Hooks around each authorized drain, such as cron monitor check-ins. */
  readonly monitor?: DrainMonitor;
}

export interface DrainRouteResult {
  /** Schedules whose run was enqueued. */
  readonly schedules: number;
  readonly queues: Readonly<Record<string, DrainResult>>;
  /** True when the budget ran out before every queue was empty. */
  readonly budgetExhausted: boolean;
  /**
   * Schedule or queue runs that failed as a whole (individual job failures are
   * in `queues`).
   */
  readonly errors: number;
  readonly skipped?: number;
}

export interface SchedulesRouteOptions
  extends RunSchedulesOptions, BlockProblemOptions {
  /** As in `DrainRouteOptions`: `CRON_SECRET`, sent by the clock. */
  readonly secret: string | undefined;
  /** As in `DrainRouteOptions`. */
  readonly caller?: CronCaller;
  readonly onError?: (error: DbError) => void;
}

export interface SchedulesRouteResult {
  /** Schedules whose run was sent. */
  readonly schedules: number;
  /** 1 when `runSchedules` failed. */
  readonly errors: number;
}

/**
 * Hooks around one authorized drain, for cron monitoring such as Sentry
 * check-ins. A hook that throws is reported to `onError` and never fails the
 * drain.
 */
export interface DrainMonitor {
  /**
   * Before schedules run. Its return value (a check-in id) is passed to
   * `onFinish`.
   */
  onStart?(request: Request): unknown;
  /** After the queues ran, with the result the route answers with. */
  onFinish?(result: DrainRouteResult, started: unknown): unknown;
}

/** A schedule as `listSchedules` returns it. */
export interface ScheduleInfo {
  readonly name: string;
  readonly cron: string;
  readonly timeZone: string;
  /** Null under pg_cron, which keeps only the command. */
  readonly queue: string | null;
  readonly tenant: string | null;
  /** The next run; null under pg_cron. */
  readonly nextRun: Temporal.Instant | null;
  readonly lastRun: Temporal.Instant | null;
  /** Set while a drain holds the schedule. */
  readonly leasedUntil: Temporal.Instant | null;
  readonly createdAt: Temporal.Instant | null;
  readonly probe: string | null;
  /**
   * `false` while the schedule is disabled. Absent when the scheduler can't
   * pause.
   */
  readonly enabled?: boolean;
  /** `true` for a one-time schedule. Absent when the scheduler has none. */
  readonly once?: boolean;
}

export interface ScheduleFilter {
  /** Schedules whose name starts with this, e.g. `workflow:`. */
  readonly prefix?: string;
  readonly tenant?: string;
}

export interface ClaimOptions {
  /** Defaults to 1. */
  readonly batch?: number;
  /** Seconds a claimed job stays invisible to other workers. Defaults to 300. */
  readonly lease?: number;
}

export interface FailOptions {
  /**
   * Retry after this many seconds instead of the exponential backoff. SQL
   * connections only.
   */
  readonly retryIn?: number;
  readonly retry?: false;
}

export type JobHandler<P> = (
  payload: P,
  job: Job<P>,
  signal: AbortSignal,
) => unknown;

export interface WorkOptions extends ClaimOptions {
  /** Jobs handled at once. Defaults to 1. */
  readonly concurrency?: number;
  /**
   * First wait between polls when the queue is empty, in ms. Defaults to 1000.
   * Each empty poll doubles the wait up to `maxPollInterval`; a claimed job
   * resets it.
   */
  readonly pollInterval?: number;
  /** Longest wait between empty polls, in ms. Defaults to 30000. */
  readonly maxPollInterval?: number;
  /** Stops the loop; running jobs finish first. */
  readonly signal?: AbortSignal;
  readonly onError?: (error: DbError, job: Job) => void;
  /**
   * Run jobs that recorded no tenant with a context that
   * `membershipsExtension()` and tenant buckets don't scope. Off by default, so
   * such jobs get the `onMissing` of `membershipsExtension()`.
   */
  readonly allTenants?: boolean;
}

export interface DrainResult {
  readonly succeeded: number;
  readonly failed: number;
  readonly skipped?: number;
}

export interface Queue<Q extends QueueSchemas> {
  /**
   * Validates the payload with the queue's schema, then enqueues it. Returns
   * the job id.
   */
  enqueue<N extends Extract<keyof Q, string>>(
    input: { queue: N; payload: PayloadIn<Q, N> } & EnqueueOptions,
  ): AsyncResult<number>;
  /**
   * Enqueues once per `dedupeKey`: while a job with the key is waiting, running
   * or still archived (until `purge` removes it), returns its id with
   * `duplicate: true` instead. For inbound deliveries that a sender retries.
   * SQL connections or a transport only.
   */
  enqueueOnce<N extends Extract<keyof Q, string>>(input: {
    queue: N;
    payload: PayloadIn<Q, N>;
    options: EnqueueOnceOptions;
  }): AsyncResult<EnqueueOnceResult>;
  /**
   * `enqueue` that returns `{ jobId: "queue:<queue>:<id>" }`, so `jobs.get`
   * reads the message back (ADR 1076).
   */
  enqueueJob<N extends Extract<keyof Q, string>>(
    input: { queue: N; payload: PayloadIn<Q, N> } & EnqueueOptions,
  ): AsyncResult<JobRef>;
  /**
   * One message's run record: its state, attempts and last error, never its
   * payload. `null` when the id is unknown, or purged from the archive. SQL
   * connections or a transport only.
   */
  get(input: {
    queue: Extract<keyof Q, string>;
    id: number;
  }): AsyncResult<QueueRun | null>;
  /**
   * The `queue` source of `createJobs`: `jobs.get("queue:<queue>:<id>")` reads
   * a message that `enqueueJob`, or a block that enqueues on this queue,
   * returned.
   */
  readonly runs: JobSource;
  claim<N extends Extract<keyof Q, string>>(
    input: { queue: N } & ClaimOptions,
  ): AsyncResult<Job<PayloadOut<Q, N>>[]>;
  /**
   * Archives the job. `false` when the lease was lost (another worker claimed
   * it since).
   */
  complete(job: Job): AsyncResult<boolean>;
  /**
   * Returns the new state: `queued` (will retry), `dead` (archived), or `null`
   * when the lease was lost.
   */
  fail(
    input: { job: Job; error: unknown } & FailOptions,
  ): AsyncResult<"queued" | "dead" | null>;
  /**
   * Pushes the lease out by `lease` seconds. `false` when it was lost or the
   * transport can't.
   */
  extend(input: { job: Job; lease: number }): AsyncResult<boolean>;
  /**
   * Enqueues a dead letter again with its payload and attempts, and removes it
   * from the archive. Returns the new id, or `null` when `id` is not a dead
   * letter of `queue`. SQL connections only.
   */
  replay(input: {
    queue: Extract<keyof Q, string>;
    id: number;
  }): AsyncResult<number | null>;
  /**
   * Counts per queue (ready, in flight, delayed, dead and the oldest waiting
   * message's age), for an admin page. Defaults to every queue `createQueue`
   * declared. SQL connections only.
   */
  stats<N extends Extract<keyof Q, string>>(
    queues?: readonly N[],
  ): AsyncResult<Record<N, QueueStats>>;
  /**
   * A queue's dead letters, newest first, for an admin page. SQL connections
   * only.
   */
  listDead<N extends Extract<keyof Q, string>>(
    input: { queue: N } & ListDeadOptions,
  ): AsyncResult<DeadJob<PayloadOut<Q, N>>[]>;
  /**
   * Enqueues dead letters again, the `ids` given or the newest `limit` (1000),
   * each with its payload, attempts and dedupe key. Returns how many went back
   * on the queue. SQL connections only.
   */
  retryDead(
    input: { queue: Extract<keyof Q, string> } & RetryDeadOptions,
  ): AsyncResult<number>;
  /**
   * Deletes archived messages (`purge_job_archive`): completed ones after
   * `olderThan` (7 days) and dead letters after `deadOlderThan` (30 days), up
   * to `batch` per queue. Covers every queue `createQueue` declared unless
   * `queues` is given. Returns how many. SQL connections or a transport only.
   */
  purge<N extends Extract<keyof Q, string>>(
    options?: PurgeJobsOptions<N>,
  ): AsyncResult<number>;
  /** A job handler that runs `purge`; schedule it nightly. */
  purgeJob(
    options?: PurgeJobsOptions<Extract<keyof Q, string>>,
  ): JobHandler<unknown>;
  /**
   * Enqueues `payload` on a cron schedule (`'0 3 * * *'`, `'@daily'`, `'30
   * seconds'`), with pg_cron or the drain scheduler
   * (`blocks.queue.options.scheduler`). Re-scheduling a name replaces it. SQL
   * connections only.
   */
  schedule<N extends Extract<keyof Q, string>>(
    input: {
      name: string;
      cron: string;
      queue: N;
      payload: PayloadIn<Q, N>;
    } & ScheduleOptions,
  ): AsyncResult<void>;
  unschedule(name: string, options?: UnscheduleOptions): AsyncResult<boolean>;
  /**
   * Enqueues `payload` once at `at`, then the schedule ends. Re-scheduling a
   * name replaces it. Needs a scheduler with one-time schedules (Vercel
   * Schedules); the SQL scheduler answers `invalid_request`.
   */
  scheduleOnce<N extends Extract<keyof Q, string>>(
    input: {
      name: string;
      at: Temporal.Instant;
      queue: N;
      payload: PayloadIn<Q, N>;
    } & ScheduleOptions,
  ): AsyncResult<void>;
  /**
   * One schedule by name; `null` when none has it. Needs `getSchedule` on the
   * scheduler.
   */
  getSchedule(
    name: string,
    options?: UnscheduleOptions,
  ): AsyncResult<ScheduleInfo | null>;
  /**
   * Turns a disabled schedule on, optionally only until `until`. `false` when
   * no schedule has the name.
   */
  enableSchedule(
    name: string,
    options?: UnscheduleOptions & { readonly until?: Temporal.Instant },
  ): AsyncResult<boolean>;
  /**
   * Pauses a schedule without removing it. `false` when no schedule has the
   * name.
   */
  disableSchedule(
    name: string,
    options?: UnscheduleOptions,
  ): AsyncResult<boolean>;
  /**
   * Runs a schedule once now with its stored payload. `false` when no schedule
   * has the name.
   */
  runSchedule(name: string, options?: UnscheduleOptions): AsyncResult<boolean>;
  /**
   * Makes the schedules under `prefix` (and `tenant`) exactly `definitions`:
   * writes each one, keeping the next run of a schedule whose cron and time
   * zone didn't change, and removes the rest. Every payload and cron is checked
   * before anything is written. Run it on deploy or after a settings change;
   * running it twice changes nothing. SQL connections only.
   */
  ensureSchedules(input: {
    definitions: readonly ScheduleDefinitions<Q>[];
    options: EnsureSchedulesOptions;
  }): AsyncResult<EnsureSchedulesResult>;
  /**
   * Schedules by name prefix or tenant, with their next and last run. SQL
   * connections only.
   */
  listSchedules(filter?: ScheduleFilter): AsyncResult<ScheduleInfo[]>;
  /**
   * Removes every schedule of a tenant, for tenant deletion; returns how many.
   * SQL connections only.
   */
  unscheduleAll(filter: { readonly tenant: string }): AsyncResult<number>;
  /**
   * Enqueues one run of every due schedule (the drain scheduler) and moves it
   * to its next time. Returns how many ran. Missed runs collapse into one.
   */
  runSchedules(options?: RunSchedulesOptions): AsyncResult<number>;
  /**
   * Enqueues one run another scheduler fired, such as a Vercel schedule on the
   * bridge topic: checks the probe, then sends the stored payload once per
   * `executionId`. `null` when the probe reports no work and the run is
   * skipped. SQL connections or a transport only.
   */
  enqueueScheduledRun(
    input: ScheduledRunInput,
  ): AsyncResult<EnqueueOnceResult | null>;
  /**
   * A route handler for a clock on a queue without a drain (Vercel Queues):
   * checks the bearer secret, runs `runSchedules` and answers with a
   * `SchedulesRouteResult`. Supabase Cron calls it every minute with
   * `blocks.queue.options.httpTick`.
   */
  schedulesRoute(
    options: SchedulesRouteOptions,
  ): (request: Request) => Promise<Response>;
  /**
   * Processes ready jobs until the queue is empty or the budget is spent. For
   * cron and edge invocations.
   */
  drain<N extends Extract<keyof Q, string>>(
    input: { queue: N; handler: JobHandler<PayloadOut<Q, N>> } & DrainOptions,
  ): Promise<DrainResult>;
  /**
   * Runs due schedules and drains each queue in `handlers` within the budget,
   * returning a `DrainRouteResult` directly without HTTP bearer auth.
   */
  drainAll(options: DrainAllOptions<Q>): Promise<DrainRouteResult>;
  /**
   * A route handler for a cron caller such as Vercel Cron: checks the bearer
   * secret, runs due schedules, then drains each queue in `handlers` within the
   * budget, and answers with a `DrainRouteResult`.
   */
  drainRoute(
    options: DrainRouteOptions<Q>,
  ): (request: Request) => Promise<Response>;
  /** Polls and processes jobs until `signal` aborts. */
  work<N extends Extract<keyof Q, string>>(
    input: { queue: N; handler: JobHandler<PayloadOut<Q, N>> } & WorkOptions,
  ): Promise<DrainResult>;
  /**
   * Runs one job a push backend delivered (a Vercel Queues callback): checks
   * the payload against the queue's schema and runs `handler`, with the same
   * tenant context as `drain`. The job is not settled; the caller acknowledges
   * it on `ok` and retries or drops it on an error.
   */
  runJob<N extends Extract<keyof Q, string>>(
    input: {
      queue: N;
      delivery: JobDelivery;
      handler: JobHandler<PayloadOut<Q, N>>;
    } & RunJobOptions,
  ): AsyncResult<void>;
}

/** One message a push backend handed to `runJob`. */
export interface JobDelivery {
  /** A number for `Job.id`; push backends with string ids pass a local handle. */
  readonly id: number;
  /** 1 on the first delivery. */
  readonly attempts: number;
  readonly enqueuedAt: Date | string;
  readonly visibleUntil?: Date | string;
  /** The stored body, `{ payload, max_attempts }`. */
  readonly message: unknown;
  /** The schedule run the delivery came from, which the job exposes. */
  readonly schedule?: ScheduledRun;
}

export interface RunJobOptions {
  /** As in `WorkOptions`. */
  readonly allTenants?: boolean;
  readonly signal?: AbortSignal;
}

/**
 * The options `createQueue` takes: the queues, and where jobs live. Pass one of
 * `backend`, `sql` or `client`, or a `transport`; the first one set in that
 * order wins, so a block built by `createBlocks` (which passes the shared
 * `transport`) can still run over `sql` set with `.with()`.
 */
export interface QueueOptions<
  Q extends QueueSchemas = QueueSchemas,
> extends BlockTemporalOptions {
  /**
   * A Standard Schema for each queue's payload, keyed by queue name. Without it
   * the client knows no queue: `createBlocks` builds the block that way unless
   * `queueBlock.with({ queues })` sets them.
   */
  readonly queues?: Q;
  /** Any `QueueProvider`. */
  readonly backend?: QueueProvider;
  /**
   * What decides when schedules fire, apart from the queue: `sqlScheduler`
   * (Supabase Cron or the drain scheduler) or `vercelScheduler` (Vercel
   * Schedules). Defaults to the queue's own schedule methods. A pair that can't
   * deliver, such as pg_cron with Vercel Queues, throws a `TypeError`.
   */
  readonly scheduler?: ScheduleProvider;
  /**
   * A service SQL connection (`postgres.admin`, `ctx.sql`), for the full
   * feature set.
   */
  readonly sql?: SqlClient;
  /**
   * A service-role Supabase client. With `schema`, it calls the wrappers
   * `blocks.queue.api` writes into that schema, for the full feature set over
   * the Data API. Without, it goes through the `pgmq_public` RPCs.
   */
  readonly client?: QueueRpcClient;
  /**
   * A service-role `rpcTransport` over the wrappers `blocks.queue.api` writes,
   * for the full feature set over the Data API.
   */
  readonly transport?: BlockTransport;
  /**
   * The schema of the functions over `transport`, or over `client` (which then
   * uses the wrappers instead of `pgmq_public`). Default `better_supabase` for
   * `transport`.
   */
  readonly schema?: string;
  /** Error mappers that run before the built-in ones, over `transport`. */
  readonly mappers?: readonly ErrorMapper[];
  /** `withBlockHooks` hooks around the methods that return an `AsyncResult`. */
  readonly hooks?: NoInfer<BlockHooks<Queue<Q>>>;
  /**
   * Drains a queue right after a successful `enqueue`, `enqueueOnce`, `replay`
   * or `retryDead` on it, e.g. `{ waitUntil: bsb.waitUntil, run: (queue) =>
   * queue.drain({ queue, handler: handlers[queue] }) }`.
   */
  readonly kick?: NoInfer<Kick<Extract<keyof Q, string>>>;
  /** Receives the errors `after` hooks and `kick` throw. */
  readonly logger?: Logger;
  /**
   * The clock for `runAt` delays and schedule runs; pass the definition's `now`
   * option to share one clock. Defaults to `Temporal.Now.instant()`.
   */
  readonly now?: () => Temporal.Instant;
}
