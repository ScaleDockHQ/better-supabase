import type { TransitionActor } from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { DbError } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { BlockOptions, CursorPageOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { subjectRefOf } from "../../core/block-subjects.ts";
import { AsyncResult, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  optionalInstant,
  optionalText,
  pageOf,
  recordOf,
  recordsOf,
  requiredInstant,
  stringsOf,
  textOf,
} from "../shared.ts";

export interface StateMachineOptions<
  S extends string = string,
> extends BlockOptions {
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<StateMachine<S>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/**
 * One available or blocked action on a record, shared across REST, MCP and AI
 * results.
 */
export interface RecordAction {
  readonly name: string;
  readonly to: string | readonly string[];
  readonly available: boolean;
  readonly blocked: { readonly code: string; readonly message: string } | null;
  readonly requiresApproval: boolean;
  readonly risk: "low" | "medium" | "high" | undefined;
}

/**
 * Tagged union of domain errors raised by state-machine actions and
 * transitions.
 */
export type StateMachineError =
  | { readonly tag: "invalid_transition"; readonly error: DbError }
  | { readonly tag: "guard_failed"; readonly error: DbError }
  | { readonly tag: "forbidden"; readonly error: DbError }
  | { readonly tag: "approval_required"; readonly error: DbError }
  | { readonly tag: "locked"; readonly error: DbError }
  | { readonly tag: "paused"; readonly error: DbError }
  | { readonly tag: "stale_write"; readonly error: DbError }
  | { readonly tag: "not_found"; readonly error: DbError }
  | { readonly tag: "other"; readonly error: DbError };

/**
 * Maps a `DbError` from a state-machine call to the tagged `StateMachineError`
 * union.
 */
export function toStateMachineError(error: DbError): StateMachineError {
  switch (error.hint ?? "") {
    case "STATE_TRANSITION_INVALID":
    case "STATE_ACTION_UNKNOWN":
    case "STATE_MACHINE_UNKNOWN": {
      return { tag: "invalid_transition", error };
    }

    case "STATE_GUARD_FAILED":
    case "STATE_ACTION_INPUT_INVALID": {
      return { tag: "guard_failed", error };
    }

    case "STATE_TRANSITION_FORBIDDEN": {
      return { tag: "forbidden", error };
    }

    case "STATE_APPROVAL_REQUIRED": {
      return { tag: "approval_required", error };
    }

    case "STATE_LOCKED": {
      return { tag: "locked", error };
    }

    case "STATE_PAUSED": {
      return { tag: "paused", error };
    }

    case "STALE_WRITE":
    case "STATE_STATUS_UNEXPECTED": {
      return { tag: "stale_write", error };
    }

    case "STATE_SUBJECT_NOT_FOUND": {
      return { tag: "not_found", error };
    }

    default: {
      return { tag: "other", error };
    }
  }
}

/** Input for `machine.run(...)`. */
export interface RunActionInput<
  S extends string = string,
  A extends string = string,
> {
  readonly subject: RecordRef<S>;
  readonly action: A;
  readonly input?: Readonly<Record<string, unknown>>;
  readonly idempotencyKey?: string;
  readonly expectedVersion?: Temporal.Instant;
  readonly expectedStatus?: string;
  readonly reason?: string;
}

/** Result of `machine.run(...)`. */
export interface RunActionResult {
  readonly action: string;
  readonly from: string;
  readonly to: string;
  readonly version: Temporal.Instant;
  readonly result: Readonly<Record<string, unknown>>;
}

/** Where a record is in its machine, from `state()`. */
export interface StatusState {
  readonly organizationId: string;
  readonly subject: RecordRef;
  readonly status: string;
  /**
   * The statuses the caller may move the record to now: the machine's edges
   * from `status`, without those whose guard the caller fails, and none while
   * the record is paused. Edges in `requiresApproval` stay in the list.
   */
  readonly next: readonly string[];
  /** Every named action (or transition) evaluated for the caller and row. */
  readonly actions: readonly RecordAction[];
  /** The machine's `order`, empty when it sets none. */
  readonly order: readonly string[];
  /** The status's 1-based position in `order`, `undefined` outside it. */
  readonly step: number | undefined;
  readonly steps: number | undefined;
  /** 0 at the first status of `order`, 1 at the last, `undefined` outside it. */
  readonly progress: number | undefined;
  /**
   * The machine version the record is pinned to. `undefined` without
   * `lifecycle: true`, or for a record created before it was on and never
   * paused or flagged since.
   */
  readonly version: number | undefined;
  /** The workflow slug of a machine with `workflow`; `undefined` otherwise. */
  readonly workflow: string | undefined;
  /**
   * The `workflow_versions` row the record runs on, pinned when it was created.
   * A later published version applies to new records only.
   */
  readonly workflowVersionId: string | undefined;
  readonly flags: readonly string[];
  /** True while a pause holds: no end, or an end still in the future. */
  readonly paused: boolean;
  readonly pausedAt: Temporal.Instant | undefined;
  readonly pausedUntil: Temporal.Instant | undefined;
  readonly pauseReason: string | undefined;
}

/** One status change from `history()`. */
export interface StatusChange {
  readonly id: string;
  /** `undefined` for the first status of a history table that records it. */
  readonly from: string | undefined;
  readonly to: string;
  readonly actorId: string | undefined;
  /** The actor details `transition()` passed, where the history keeps them. */
  readonly actorName: string | undefined;
  readonly actorEmail: string | undefined;
  readonly ip: string | undefined;
  readonly userAgent: string | undefined;
  readonly reason: string | undefined;
  readonly createdAt: Temporal.Instant;
}

export type { TransitionActor } from "../../core/block-helpers.ts";

export interface TransitionOptions {
  readonly reason?: string;
  readonly actor?: TransitionActor;
}

/** One row of a machine's stages timeline, from `stages()`. */
export interface StatusStage {
  readonly id: string;
  readonly label: string;
  readonly outcome: string | undefined;
  readonly display: number;
  /** When the record moved on from this stage; `undefined` for the open one. */
  readonly clearedAt: Temporal.Instant | undefined;
  readonly createdAt: Temporal.Instant;
}

export interface StateMachine<S extends string = string> {
  /**
   * Sets the status as the caller: the record table's policies decide whether
   * they may update it, and the trigger rejects a change the machine does not
   * allow. `not_found` for a record they can't see.
   */
  transition(
    input: { subject: RecordRef<S>; to: string } & TransitionOptions,
  ): AsyncResult<boolean>;
  /**
   * Pauses the record (`lifecycle: true`): transitions fail with `STATE_PAUSED`
   * until `until` passes, or until `resume()` without one.
   */
  pause(
    input: { subject: RecordRef<S> } & {
      readonly until?: Temporal.Instant;
      readonly reason?: string;
    },
  ): AsyncResult<boolean>;
  /** Ends a pause; `false` when the record wasn't paused. */
  resume(subject: RecordRef<S>): AsyncResult<boolean>;
  /**
   * Turns a flag the machine lists in `flags` on or off; `false` when it
   * already was.
   */
  setFlag(input: {
    subject: RecordRef<S>;
    flag: string;
    enabled: boolean;
  }): AsyncResult<boolean>;
  /** The record's status, progress, flags, pause and pinned version. */
  state(subject: RecordRef<S>): AsyncResult<StatusState>;
  /** Batched `state()` for up to 200 ids of one subject type in one query. */
  states(input: {
    readonly subjectType: S;
    readonly subjectIds: readonly string[];
  }): AsyncResult<Readonly<Record<string, StatusState>>>;
  /** Runs one named action with idempotency, expected status and lock handling. */
  run<A extends string = string>(
    input: RunActionInput<S, A>,
  ): AsyncResult<RunActionResult>;
  /**
   * Status changes, newest first; page with the last change's `createdAt` as
   * `cursor` and its `id` as `cursorId`, so changes made at the same time are
   * neither skipped nor repeated. Default 50, at most 500.
   */
  history(input: {
    subject: RecordRef<S>;
    page?:
      | (CursorPageOptions<Temporal.Instant> & { readonly cursorId?: string })
      | undefined;
  }): AsyncResult<readonly StatusChange[]>;
  /**
   * The stages timeline in display order; empty for a machine without `stages:
   * true`.
   */
  stages(subject: RecordRef<S>): AsyncResult<readonly StatusStage[]>;
}

const optionalNumber = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : Number(value);

function actionOf(value: unknown): RecordAction {
  const row = recordOf(value, "status_state.actions");
  const blockedRaw = row["blocked"];

  let blocked: { readonly code: string; readonly message: string } | null =
    null;

  if (
    blockedRaw !== null &&
    typeof blockedRaw === "object" &&
    !Array.isArray(blockedRaw)
  ) {
    // SAFETY: checked non-null, non-array object above.
    const blockedObj = blockedRaw as Record<string, unknown>;

    blocked = {
      code: textOf(blockedObj["code"]),
      message: textOf(blockedObj["message"]),
    };
  }

  const riskRaw = row["risk"];

  const risk =
    riskRaw === "low" || riskRaw === "medium" || riskRaw === "high"
      ? riskRaw
      : undefined;

  const toRaw = row["to"];
  const to = Array.isArray(toRaw) ? stringsOf(toRaw) : textOf(toRaw);

  return {
    name: textOf(row["name"]),
    to,
    available: row["available"] === true,
    blocked,
    requiresApproval: row["requiresApproval"] === true,
    risk,
  };
}

function stateOf(value: unknown): StatusState {
  const row = recordOf(value, "status_state");
  const rawActions = Array.isArray(row["actions"]) ? row["actions"] : [];

  return {
    organizationId: textOf(row["organizationId"]),
    subject: subjectRefOf(row["subjectType"], row["subjectId"]),
    status: textOf(row["status"]),
    next: stringsOf(row["next"]),
    actions: rawActions.map(actionOf),
    order: stringsOf(row["order"]),
    step: optionalNumber(row["step"]),
    steps: optionalNumber(row["steps"]),
    progress: optionalNumber(row["progress"]),
    version: optionalNumber(row["version"]),
    workflow: optionalText(row["workflow"]),
    workflowVersionId: optionalText(row["workflowVersionId"]),
    flags: stringsOf(row["flags"]),
    paused: row["paused"] === true,
    pausedAt: optionalInstant(row["pausedAt"]),
    pausedUntil: optionalInstant(row["pausedUntil"]),
    pauseReason: optionalText(row["pauseReason"]),
  };
}

function changeOf(row: Record<string, unknown>): StatusChange {
  return {
    id: textOf(row["id"]),
    from: optionalText(row["from"]),
    to: textOf(row["to"]),
    actorId: optionalText(row["actorId"]),
    actorName: optionalText(row["actorName"]),
    actorEmail: optionalText(row["actorEmail"]),
    ip: optionalText(row["ip"]),
    userAgent: optionalText(row["userAgent"]),
    reason: optionalText(row["reason"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

function stageOf(row: Record<string, unknown>): StatusStage {
  return {
    id: textOf(row["id"]),
    label: textOf(row["label"]),
    outcome: optionalText(row["outcome"]),
    display: Number(row["display"]),
    clearedAt: optionalInstant(row["clearedAt"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

/** The `state-machine` SQL module as typed calls. */
export function createStateMachine<S extends string = string>(
  options: StateMachineOptions<S>,
): StateMachine<S> {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const isTrue = (value: unknown): boolean => value === true;

  const client: StateMachine<S> = {
    transition: ({ subject, to, ...change }) =>
      call(
        "transition",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          to_status: to,
          reason: change.reason ?? null,
          actor: change.actor ?? null,
        },
        isTrue,
      ),
    pause: ({ subject, ...pause }) =>
      call(
        "pause_lifecycle",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          until: instantArg(pause.until) ?? null,
          reason: pause.reason ?? null,
        },
        isTrue,
      ),
    resume: (subject) =>
      call(
        "resume_lifecycle",
        { subject_type: subject.type, subject_id: subject.id },
        isTrue,
      ),
    setFlag: ({ subject, flag, enabled }) =>
      call(
        "set_lifecycle_flag",
        { subject_type: subject.type, subject_id: subject.id, flag, enabled },
        isTrue,
      ),
    state: (subject) =>
      call(
        "status_state",
        { subject_type: subject.type, subject_id: subject.id },
        stateOf,
      ),
    states: ({ subjectType, subjectIds }) => {
      const unique = [...new Set(subjectIds)];

      if (unique.length === 0) {
        return AsyncResult.from(() =>
          Promise.resolve(ok<Readonly<Record<string, StatusState>>>({})),
        );
      }

      const fetchChunk = (ids: readonly string[]) =>
        call(
          "status_states",
          { subject_type: subjectType, subject_ids: [...ids] },
          (value) => {
            const map = recordOf(value, "status_states");
            const out: Record<string, StatusState> = {};

            for (const [id, entry] of Object.entries(map)) {
              out[id] = stateOf(entry);
            }

            return out;
          },
        );

      if (unique.length <= 200) {
        return fetchChunk(unique);
      }

      return AsyncResult.from(async () => {
        const chunks: string[][] = [];

        for (let offset = 0; offset < unique.length; offset += 200) {
          chunks.push(unique.slice(offset, offset + 200));
        }

        const results = await Promise.all(chunks.map(fetchChunk));
        const merged: Record<string, StatusState> = {};

        for (const res of results) {
          if (!res.ok) {
            return res;
          }

          Object.assign(merged, res.data);
        }

        return ok<Readonly<Record<string, StatusState>>>(merged);
      });
    },
    run: ({
      subject,
      action,
      input,
      idempotencyKey,
      expectedVersion,
      expectedStatus,
      reason,
    }) =>
      call(
        "run_action",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          action,
          input: input ?? {},
          idempotency_key: idempotencyKey ?? null,
          expected_version: instantArg(expectedVersion) ?? null,
          expected_status: expectedStatus ?? null,
          reason: reason ?? null,
        },
        (value) => {
          const row = recordOf(value, "run_action");
          const res = row["result"];

          // SAFETY: checked non-null, non-array object above.
          const actionResult =
            res !== null && typeof res === "object" && !Array.isArray(res)
              ? (res as Readonly<Record<string, unknown>>)
              : {};

          return {
            action: textOf(row["action"]),
            from: textOf(row["from"]),
            to: textOf(row["to"]),
            version: requiredInstant(row["version"], "version"),
            result: actionResult,
          };
        },
      ),
    history: ({ subject, page }) =>
      call(
        "list_status_history",
        {
          subject_type: subject.type,
          subject_id: subject.id,
          before: instantArg(pageOf(page).cursor),
          before_id: page?.cursorId,
          max_rows: page?.limit,
        },
        (value) => recordsOf(value, "list_status_history").map(changeOf),
      ),
    stages: (subject) =>
      call(
        "list_status_stages",
        { subject_type: subject.type, subject_id: subject.id },
        (value) => recordsOf(value, "list_status_stages").map(stageOf),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "state-machine",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}

/**
 * Attaches `actions` from `status_states()` to each repository row in one
 * query.
 */
export async function attachActions<
  Row extends Readonly<Record<string, unknown>>,
  S extends string = string,
>(
  rows: readonly Row[],
  options: {
    readonly machine: StateMachine<S>;
    readonly subjectType: S;
    readonly id: (row: Row) => string;
  },
): Promise<readonly (Row & { readonly actions: readonly RecordAction[] })[]> {
  if (rows.length === 0) {
    return [];
  }

  const ids = [...new Set(rows.map(options.id))];

  const res = await options.machine.states({
    subjectType: options.subjectType,
    subjectIds: ids,
  });

  if (!res.ok) {
    return rows.map((row) => ({ ...row, actions: [] }));
  }

  return rows.map((row) => ({
    ...row,
    actions: res.data[options.id(row)]?.actions ?? [],
  }));
}
