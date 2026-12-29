import type { ExtraFields, FieldsOf } from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { JobSource } from "../../core/jobs.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { RunState } from "../../core/run-state.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions, CursorPageOptions } from "../shared.ts";

/** A workflow run's state, in the words ai-chat and ai-schedules runs share. */
export type WorkflowRunStatus = Exclude<RunState, "cancel_requested">;

/**
 * The record a run belongs to: a subject type from `config.recordTypes` and its
 * id.
 */
export interface WorkflowSubject {
  readonly type: string;
  readonly id: string;
}

/** Who a run's steps act as. */
export type WorkflowPrincipalKind =
  | "user"
  | "service_principal"
  | "system"
  | "external";

export interface WorkflowPrincipal {
  readonly kind: WorkflowPrincipalKind;
  /** The user's or service principal's id; absent for `system`. */
  readonly id: string | undefined;
}

/** `test` runs come from the builder's test button: no outbox events, no alerts. */
export type WorkflowRunMode = "live" | "test";

/** A run of any engine, as the `workflows` module records it. */
/** `F` is the extra run columns `options.fields` describes. */
export interface WorkflowRun<F extends object = Record<never, never>> {
  readonly id: string;
  /** The engine that runs it, e.g. `workflow-sdk`. */
  readonly engine: string;
  /** The engine's id for the run. */
  readonly externalId: string;
  /** The workflow it runs. */
  readonly definition: string;
  readonly tenant: string | undefined;
  readonly actor: string | undefined;
  readonly status: WorkflowRunStatus;
  readonly attributes: Readonly<Record<string, unknown>>;
  readonly error: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  readonly startedAt: Temporal.Instant | undefined;
  readonly completedAt: Temporal.Instant | undefined;
  readonly cancelRequestedAt: Temporal.Instant | undefined;
  /** The record it was started on. */
  readonly subject: WorkflowSubject | undefined;
  /** Who its steps act as, when the engine reported it. */
  readonly principal: WorkflowPrincipal | undefined;
  readonly mode: WorkflowRunMode;
  /** The trigger node it started from, in a graph with several. */
  readonly triggerNode: string | undefined;
  /** The key a start claimed for the tenant; one run holds a key. */
  readonly idempotencyKey: string | undefined;
  /** Until when a process holds the run's dispatch lease. */
  readonly dispatchUntil: Temporal.Instant | undefined;
  /**
   * The extra columns the columns the app's schema files add adds, by database
   * name.
   */
  readonly fields: ExtraFields<F>;
}

export interface WorkflowSchedule {
  readonly id: string;
  readonly tenant: string | undefined;
  readonly name: string;
  readonly workflow: string;
  readonly input: unknown;
  readonly cron: string;
  readonly timezone: string;
  readonly nextRunAt: Temporal.Instant;
  readonly lastRunAt: Temporal.Instant | undefined;
  readonly paused: boolean;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
}

export interface WorkflowRunsQuery extends CursorPageOptions<Temporal.Instant> {
  readonly tenant?: string;
  /** The workflow function name. */
  readonly definition?: string;
  /**
   * The workflow editor's definitions: runs started from any of these ids (the
   * `bsb.definition` attribute). Use it instead of scanning pages.
   */
  readonly definitionId?: string | readonly string[];
  readonly status?: WorkflowRunStatus;
  /** One record's runs. */
  readonly subject?: WorkflowSubject;
  /** `live` (the default), `test`, or `all`. */
  readonly mode?: WorkflowRunMode | "all";
  /** At most this many runs, newest first (default 50, at most 500). */
  readonly limit?: number;
  /** Runs created before this instant, for the next page. */
  readonly cursor?: Temporal.Instant;
  /**
   * The id of the run at `cursor` (the previous page's last run), so runs
   * created at the same instant are neither skipped nor repeated.
   */
  readonly cursorId?: string;
}

/** What an engine reports about a run (service role). */
export interface WorkflowRunRecord<F extends object = Record<never, never>> {
  readonly engine: string;
  readonly externalId: string;
  readonly definition: string;
  readonly status: WorkflowRunStatus;
  readonly tenant?: string;
  readonly actor?: string;
  readonly attributes?: Readonly<Record<string, unknown>>;
  readonly error?: string;
  readonly startedAt?: Temporal.Instant;
  readonly completedAt?: Temporal.Instant;
  /** Kept from the first report that names one. */
  readonly subject?: WorkflowSubject;
  /** Kept from the first report that names one. */
  readonly principal?: WorkflowPrincipal;
  /** Set by the first report (default `live`). */
  readonly mode?: WorkflowRunMode;
  readonly triggerNode?: string;
  /**
   * One run per tenant and key: a second report with a key another run holds
   * returns that run's id and records nothing.
   */
  readonly idempotencyKey?: string;
  /** Values for the extra run columns, validated by `options.fields`. */
  readonly fields?: Readonly<Record<string, unknown>> & Partial<F>;
}

export interface WorkflowScheduleInput {
  /** Unique per tenant: creating it again replaces it. */
  readonly name: string;
  readonly workflow: string;
  /**
   * Five cron fields, a macro such as `@daily`, or an interval such as `30
   * seconds`.
   */
  readonly cron: string;
  /** IANA time zone the cron fields are read in (default `UTC`). */
  readonly timezone?: string;
  /** The workflow's arguments. */
  readonly input?: unknown;
  readonly tenant?: string;
}

/** One start the tick asks the engine for. */
export interface WorkflowStartCall {
  /** A due schedule or a queued admission request. */
  readonly source: "schedule" | "admission";
  readonly workflow: string;
  readonly input: unknown;
  readonly tenant: string | undefined;
  /**
   * The schedule's creator or the request's actor. For a schedule it is the
   * trigger, recorded for audit; the run needs a `runAs` publisher.
   */
  readonly actor: string | undefined;
  /** The record a queued request named. */
  readonly subject?: WorkflowSubject;
  /** Pass to the engine so a repeated tick doesn't start the run twice. */
  readonly idempotencyKey: string;
}

/** Starts a run and returns the engine's run id. */
export type WorkflowStarter = (call: WorkflowStartCall) => Promise<string>;

export interface WorkflowTickOptions {
  readonly start: WorkflowStarter;
  /** Seconds a claimed row stays leased (default 60). */
  readonly lease?: number;
  readonly batch?: number;
}

export interface WorkflowTickResult {
  readonly started: number;
  /** The rows whose start threw; they run again once their lease ends. */
  readonly failed: readonly { readonly id: string; readonly error: string }[];
}

export interface WorkflowStartRequest {
  /** The admission key: runs with the same key share the limits below. */
  readonly key: string;
  readonly workflow: string;
  readonly input?: unknown;
  readonly tenant?: string;
  readonly actor?: string;
  /** The record the run belongs to. */
  readonly subject?: WorkflowSubject;
  /** At most this many runs with the key at once. */
  readonly concurrency?: number;
  /** Waits this many seconds and replaces a request with the key still waiting. */
  readonly debounce?: number;
  /** Drops the request while a run with the key is waiting or active. */
  readonly singleton?: boolean;
}

export interface WorkflowStartTicket {
  readonly id: string | undefined;
  readonly status: "pending" | "dropped";
}

export interface WorkflowsOptions<
  S extends StandardSchemaV1 | undefined = StandardSchemaV1 | undefined,
> extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /**
   * `withBlockHooks` hooks around the methods of each group, such as a rule on
   * who may create a schedule: `{ schedules: { create: { before } } }`.
   */
  readonly hooks?: NoInfer<WorkflowsHooks<FieldsOf<S>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /**
   * A Standard Schema for the extra run columns `record` sets. A write the
   * schema rejects is a `validation` error and sends nothing.
   */
  readonly fields?: S;
}

/** Hooks for the methods of each group of `Workflows`. */
export interface WorkflowsHooks<F extends object = Record<never, never>> {
  readonly runs?: BlockHooks<Workflows<F>["runs"]>;
  readonly schedules?: BlockHooks<Workflows<F>["schedules"]>;
  readonly semaphores?: BlockHooks<Workflows<F>["semaphores"]>;
  readonly admission?: BlockHooks<Workflows<F>["admission"]>;
}

/** `F` is the extra run columns `options.fields` describes. */
export interface Workflows<F extends object = Record<never, never>> {
  /**
   * The `workflow` job kind for `createJobs` (ADR 0852): a run as a job result.
   * `queued` is `pending`, `waiting` is `running`, `cancelled` is `failed` with
   * the hint `WORKFLOW_RUN_CANCELLED`; `result` is the run once it completed.
   * `null` for a run the caller cannot see.
   */
  readonly jobs: JobSource;
  readonly runs: {
    /** The runs the caller may read, newest first. */
    list(query?: WorkflowRunsQuery): AsyncResult<readonly WorkflowRun<F>[]>;
    /** A run by its id or its engine's id. */
    get(run: string): AsyncResult<WorkflowRun<F> | undefined>;
    /**
     * Marks a run for cancellation: the actor, `workflows.manage` in its
     * tenant, or the service role. The engine does the cancelling.
     */
    requestCancel(run: string): AsyncResult<WorkflowRun<F> | undefined>;
    /** Creates or updates a run (service role; engines call it). */
    record(run: WorkflowRunRecord<F>): AsyncResult<string>;
    /**
     * Leases a queued run that has no engine run yet for `lease` seconds
     * (default 60; service role). Resolves `undefined` when the run is gone,
     * already started, or leased by another caller.
     */
    claimForDispatch(input: {
      readonly run: string;
      readonly lease?: number;
    }): AsyncResult<WorkflowRun<F> | undefined>;
    /**
     * Extends the lease `claimForDispatch` gave by `lease` seconds (default 60;
     * service role). Resolves `false` when the lease already ran out or the run
     * has its engine run.
     */
    renewDispatch(input: {
      readonly run: string;
      readonly lease?: number;
    }): AsyncResult<boolean>;
    /**
     * Records the engine's run id on a queued run and ends its lease (service
     * role). When the engine already reported the run, that row keeps its id
     * and takes the key.
     */
    setEngine(input: {
      readonly run: string;
      readonly engine: string;
      readonly externalId: string;
    }): AsyncResult<WorkflowRun<F> | undefined>;
    /** Deletes finished runs older than `olderThan` seconds (default 30 days). */
    purge(options?: {
      readonly olderThan?: number;
      readonly batch?: number;
    }): AsyncResult<number>;
  };
  readonly schedules: {
    /**
     * Creates or replaces a schedule: the service role, or `workflows.manage`
     * in its tenant.
     */
    create(input: WorkflowScheduleInput): AsyncResult<WorkflowSchedule>;
    list(
      tenant?: string,
      options?: { readonly limit?: number },
    ): AsyncResult<readonly WorkflowSchedule[]>;
    pause(input: {
      id: string;
      paused?: boolean | undefined;
    }): AsyncResult<boolean>;
    remove(id: string): AsyncResult<boolean>;
    /**
     * Starts every due schedule once (service role), with the idempotency key
     * `schedule:<id>:<fire time>`, then moves it to its next cron time after
     * now. Call it from a cron route or a job.
     */
    tick(options: WorkflowTickOptions): AsyncResult<WorkflowTickResult>;
  };
  readonly semaphores: {
    /**
     * Takes one of `max` slots of `key` for `holder`, for `ttl` seconds
     * (default 300).
     */
    acquire(input: {
      key: string;
      holder: string;
      options: { readonly max: number; readonly ttl?: number };
    }): AsyncResult<boolean>;
    release(input: { key: string; holder: string }): AsyncResult<boolean>;
  };
  readonly admission: {
    /** Queues a start under its key's concurrency, debounce and singleton rules. */
    request(input: WorkflowStartRequest): AsyncResult<WorkflowStartTicket>;
    /** Starts the queued requests whose key has room (service role). */
    tick(options: WorkflowTickOptions): AsyncResult<WorkflowTickResult>;
  };
}
