/* oxlint-disable eslint/max-lines -- milestone, triage and cadence methods add lines past the limit. 1 finding. */
import type { Money } from "../../commerce/money.ts";
import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { BulkCallOptions, BulkReport } from "../../core/bulk.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { CustomFields } from "../custom-fields/custom-fields.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { TasksCoordination, TaskClaim } from "./coordination.ts";

import { blockFields } from "../../core/block-fields.ts";
import { optionalPlainDateOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { bulkOfSet } from "../../core/bulk.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import { amountText } from "../money-codec.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { strictChanges } from "../strict-changes.ts";
import { coordinationClient, liveClaimOf } from "./coordination.ts";
import { compact, iterationOf, num, projectOf } from "./decode.ts";
import { projectListSurface, taskListSurface } from "./lists.ts";

/** The state a stage's category sets; `completed` and `canceled` are closed. */
export type TaskState =
  | "triage"
  | "backlog"
  | "unstarted"
  | "started"
  | "completed"
  | "canceled";

const STATES: readonly TaskState[] = [
  "triage",
  "backlog",
  "unstarted",
  "started",
  "completed",
  "canceled",
];

export type CloseReason = "completed" | "not_planned" | "duplicate" | "failed";

/** A work item. `F` types the extra columns the `fields` schema describes. */
export interface Task<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly number: bigint;
  /** `TASK-12`, or the numbering format. */
  readonly identifier: string;
  readonly title: string;
  readonly body?: string;
  readonly parentId?: string;
  readonly teamId?: string;
  readonly projectId?: string;
  readonly iterationId?: string;
  /** The milestone this item belongs to. */
  readonly milestoneId?: string;
  /** The earlier item this one duplicates. */
  readonly duplicateOfId?: string;
  /** Hidden from triage until this instant. */
  readonly snoozedUntil?: Temporal.Instant;
  /** 0 none, 1 low, 2 medium, 3 high, 4 urgent. */
  readonly priority: number;
  readonly estimate?: number;
  /** Its own progress; `tree` rolls children up when it has none. */
  readonly progress?: number;
  /**
   * Direct children that are not archived: how many are completed, and how many
   * there are.
   */
  readonly subtasks?: { readonly done: number; readonly total: number };
  readonly startAt?: Temporal.Instant;
  readonly endAt?: Temporal.Instant;
  readonly dueAt?: Temporal.Instant;
  /**
   * The day it is due, with no time or zone, for a task due "on Friday". It
   * stays the same day for every reader, where `dueAt` is an instant.
   */
  readonly dueOn?: Temporal.PlainDate;
  readonly pipelineId?: string;
  readonly stageId?: string;
  readonly stageEnteredAt?: Temporal.Instant;
  readonly state: TaskState;
  readonly closeReason?: CloseReason;
  readonly closedAt?: Temporal.Instant;
  /** The note `complete`, `cancel` or `fail` was given. `reopen` clears it. */
  readonly closeNote?: string;
  /**
   * How many prerequisites aren't completed yet. Set with the `needs` option
   * (the `waiting_on` column).
   */
  readonly waitingOn?: number;
  /** The live claim, without its token. */
  readonly claim?: TaskClaim;
  /** When and why the task was put on hold. */
  readonly heldAt?: Temporal.Instant;
  readonly holdKind?: string;
  /**
   * The profile the task is reserved for, from `delegate` with `toProfile`: its
   * name and the user who may claim it. Cleared by a new delegate, by
   * unassigning that user and by closing the task.
   */
  readonly delegateProfile?: { readonly name: string; readonly userId: string };
  /** A locked item keeps its dates, as a locked Gantt bar. */
  readonly locked: boolean;
  readonly rank: string;
  readonly assigneeIds: readonly string[];
  /** How many checklist items it has, and how many are done. */
  readonly checklist: { readonly total: number; readonly done: number };
  /** Its repeat rule, with the reminders block. */
  readonly recurrence?: TaskRecurrence;
  /** The item this one repeats. */
  readonly recursFromId?: string;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
  readonly archived: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** The actions `tasks.bulk` takes. */
export type TaskBulkAction = "archive" | "restore" | "purge" | "remove";

/** What the set forms of `archive` and `purge` did. */
export interface TaskSetResult {
  /** The items that were changed. */
  readonly ids: readonly string[];
  /** The ids that don't exist or that the caller can't change. */
  readonly skipped: readonly string[];
}

export interface TaskInput<F extends object = Record<never, never>> {
  readonly title: string;
  readonly body?: string;
  readonly parentId?: string;
  readonly teamId?: string;
  readonly projectId?: string;
  readonly iterationId?: string;
  readonly priority?: number;
  readonly estimate?: number;
  readonly progress?: number;
  readonly startAt?: Temporal.Instant;
  readonly endAt?: Temporal.Instant;
  readonly dueAt?: Temporal.Instant;
  /**
   * The day it is due, with no time or zone, for a task due "on Friday". It
   * stays the same day for every reader, where `dueAt` is an instant.
   */
  readonly dueOn?: Temporal.PlainDate;
  readonly pipelineId?: string;
  readonly stageId?: string;
  /**
   * Files to attach: ids of your own attachments in the organization that have
   * no subject yet, such as uploads made before the item existed.
   */
  readonly attachmentIds?: readonly string[];
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export type TaskField =
  | "title"
  | "body"
  | "parentId"
  | "teamId"
  | "projectId"
  | "iterationId"
  | "priority"
  | "estimate"
  | "progress"
  | "startAt"
  | "endAt"
  | "dueAt"
  | "dueOn"
  | "stageId"
  | "closeReason"
  | "attachments"
  | "window";

/**
 * The value of a `window` change: both ends written in one update, so moving
 * the window never fails the end-after-start check halfway. A key left out
 * keeps its value, and `null` clears it.
 */
export interface TaskWindow {
  readonly startAt?: Temporal.Instant | null;
  readonly endAt?: Temporal.Instant | null;
}

export interface TaskUpdateOptions {
  /**
   * Keep every change or none: the first change that fails rolls the batch back
   * and comes back as the error, instead of a `rejected` entry.
   */
  readonly atomic?: boolean;
  /**
   * Turns the first refused change into the error, with its hint as the code,
   * instead of a `rejected` entry. Accepted changes stay applied unless
   * `atomic` is set too.
   */
  readonly strict?: boolean;
}

/** A work item's repeat rule: an RFC 5545 RRULE from `dtstart` in `tzid`. */
export interface TaskRecurrence {
  readonly rrule: string;
  readonly tzid: string;
  readonly dtstart: Temporal.Instant;
}

export interface ChecklistItem {
  readonly id: string;
  readonly taskId: string;
  readonly title: string;
  readonly done: boolean;
  readonly doneAt?: Temporal.Instant;
  readonly doneBy?: string;
  readonly rank: string;
  readonly createdAt: Temporal.Instant;
}

export interface ChecklistItemInput {
  readonly title?: string;
  readonly done?: boolean;
  /** A rank key; a new item without one goes last. */
  readonly rank?: string;
}

/** `all` watches, `participating` follows, `ignore` mutes. */
export type TaskWatchLevel = "all" | "participating" | "ignore";

export interface TaskWatcher {
  readonly userId: string;
  readonly level: Exclude<TaskWatchLevel, "ignore">;
}

/**
 * One cell edit or drag: a built-in field or an extra column. `null` clears the
 * field.
 */
export interface TaskChange<F extends object = Record<never, never>> {
  readonly taskId: string;
  /**
   * The item's `updatedAt` as you read it. The change is refused with a
   * `STALE_WRITE` conflict when the item changed since.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  readonly field: TaskField | (keyof F & string);
  readonly value: unknown;
}

export interface TaskChangeResult {
  readonly accepted: readonly {
    readonly taskId: string;
    readonly field: string;
  }[];
  readonly rejected: readonly {
    readonly taskId: string;
    readonly field: string;
    readonly hint?: string;
    readonly reason: string;
  }[];
}

/** A node of `tree`, for a Gantt chart or a nested list. */
export interface TaskNode {
  readonly id: string;
  readonly parentId?: string;
  readonly identifier: string;
  readonly title: string;
  readonly state: TaskState;
  readonly startAt?: Temporal.Instant;
  readonly endAt?: Temporal.Instant;
  readonly dueAt?: Temporal.Instant;
  readonly dueOn?: Temporal.PlainDate;
  readonly locked: boolean;
  readonly depth: number;
  readonly progress: number;
}

export interface TaskListOptions {
  readonly teamId?: string;
  readonly projectId?: string;
  readonly iterationId?: string;
  readonly parentId?: string;
  readonly assigneeId?: string;
  readonly states?: readonly TaskState[];
  /** Only items that aren't completed or canceled. */
  readonly open?: boolean;
  /** Matches the title, or the start of the identifier. */
  readonly search?: string;
  /** Continues after this item. */
  readonly after?: string;
  readonly limit?: number;
}

export interface Project {
  readonly id: string;
  readonly key: string;
  readonly name: string;
  readonly ownerId?: string;
  readonly status: "planned" | "active" | "paused" | "completed" | "canceled";
  readonly startOn?: Temporal.PlainDate;
  readonly targetOn?: Temporal.PlainDate;
  /** The share of its items that are completed, canceled ones left out. */
  readonly progress?: number;
  /** What the project may cost; `billableTime.projectCosts` compares it. */
  readonly budget?: Money;
  readonly budgetHours?: number;
  readonly description?: string;
  /** The lead. Members are the record team on the project subject. */
  readonly teamId?: string;
  /** 0 none, 1 low, 2 medium, 3 high, 4 urgent. */
  readonly priority?: number;
  readonly icon?: string;
  readonly color?: string;
  readonly rank?: string;
  readonly health?: "on_track" | "at_risk" | "off_track";
  readonly healthAt?: Temporal.Instant;
  readonly startResolution?: "day" | "month" | "quarter" | "half" | "year";
  readonly targetResolution?: "day" | "month" | "quarter" | "half" | "year";
  readonly completedAt?: Temporal.Instant;
  readonly canceledAt?: Temporal.Instant;
  /** Set when the project is archived. The `archived` filter returns these. */
  readonly archived?: boolean;
  readonly createdAt?: Temporal.Instant;
  readonly updatedAt?: Temporal.Instant;
}

export interface Iteration {
  readonly id: string;
  readonly teamId?: string;
  readonly name: string;
  readonly startsOn: Temporal.PlainDate;
  readonly endsOn: Temporal.PlainDate;
}

export interface Tasks<
  F extends object = Record<never, never>,
> extends TasksCoordination<F> {
  /**
   * `custom` sets custom field values on the new item, by definition id, after
   * it is created (the `customFields` port; hint `TASKS_CUSTOM_FIELDS_MISSING`
   * without it). When a value is refused the item is removed again and the
   * error returned.
   */
  create(input: {
    organizationId: string;
    input: TaskInput<F>;
    assigneeIds?: readonly string[] | undefined;
    custom?: Readonly<Record<string, string>> | undefined;
    /** Makes a retry return the first result (`idempotency` option). */
    idempotencyKey?: string | undefined;
    /**
     * Prerequisites: ids of tasks that block this one until they are completed.
     * Needs the `needs` option and the relations manage permission.
     */
    needs?: readonly string[] | undefined;
  }): AsyncResult<Task<F>>;
  /**
   * Copies a task and its assignees, checklist and child tasks. `overrides`
   * replace the fields the caller edited. A template becomes a live task unless
   * `overrides.templateId` is set.
   */
  clone(input: {
    sourceId: string;
    overrides?: Readonly<Record<string, unknown>> | undefined;
  }): AsyncResult<Task<F>>;
  /** Extra column changes are validated with the `fields` schema first. */
  update(
    input: { changes: readonly TaskChange<F>[] } & TaskUpdateOptions,
  ): AsyncResult<TaskChangeResult>;
  /**
   * Moves the item to `stageId` and returns the refusal as the error. Without
   * `beforeId` and `afterId` it is `update` with one `stageId` change and
   * `strict`, so the `update` hooks see the move. With one of them the task is
   * placed in the lane next to that task (`move_task`, needs the rank block).
   */
  move(input: {
    taskId: string;
    stageId: string;
    beforeId?: string | undefined;
    afterId?: string | undefined;
  }): AsyncResult<true>;
  /** Replaces the assignees; new ones are notified and every one watches. */
  assign(input: {
    taskId: string;
    userIds: readonly string[];
  }): AsyncResult<number>;
  archive(input: {
    taskId: string;
    archived?: boolean | undefined;
  }): AsyncResult<boolean>;
  /**
   * Archives many items in one statement. Access is checked once, and the ids
   * that don't exist or that you can't edit come back in `skipped`.
   */
  archive(input: {
    taskIds: readonly string[];
    archived?: boolean | undefined;
  }): AsyncResult<TaskSetResult>;
  /** Brings an archived item back and records `task.restored`. */
  restore(taskId: string): AsyncResult<boolean>;
  /** Restores many items in one statement; `skipped` lists the refused ids. */
  restore(taskIds: readonly string[]): AsyncResult<TaskSetResult>;
  /**
   * Hard-deletes an item and its children and records `task.purged`. Needs
   * `permissions.purge` (the delete key unless the app names one), or the
   * item's author (ADR 1293).
   */
  purge(taskId: string): AsyncResult<boolean>;
  /** Purges many items in one statement; `skipped` lists the refused ids. */
  purge(taskIds: readonly string[]): AsyncResult<TaskSetResult>;
  /**
   * Deprecated: the old name of `purge`. It records `task.purged` and the old
   * `task.deleted`, and goes in the next minor release.
   *
   * @deprecated Use `purge`.
   */
  remove(taskId: string): AsyncResult<boolean>;
  /**
   * Deprecated: the old name of the set form of `purge`.
   *
   * @deprecated Use `purge`.
   */
  remove(taskIds: readonly string[]): AsyncResult<TaskSetResult>;
  /**
   * `archive`, `restore` or `purge` (`remove` is its deprecated name) for many
   * tasks in one statement, as the common `bulk(ids, action)` (ADR 0854): `{
   * succeeded, failed }`, where the ids the set call skipped are `failed` with
   * `not_found`. More ids than the limit (500) fail with `BULK_TOO_MANY`.
   */
  bulk(
    ids: readonly string[],
    action: TaskBulkAction,
    options?: BulkCallOptions,
  ): AsyncResult<BulkReport>;
  tree(rootId: string): AsyncResult<TaskNode[]>;
  /** One item you can read, or `undefined`. */
  get(taskId: string): AsyncResult<Task<F> | undefined>;
  checklist(taskId: string): AsyncResult<ChecklistItem[]>;
  /** Adds a checklist item, or changes the one `checklistItemId` names. */
  saveChecklistItem(input: {
    taskId: string;
    input: ChecklistItemInput;
    checklistItemId?: string | undefined;
  }): AsyncResult<ChecklistItem>;
  removeChecklistItem(checklistItemId: string): AsyncResult<boolean>;
  /**
   * Makes the item repeat (`null` stops it). Needs the reminders block;
   * `taskRecurrenceSink` creates the next item when one is completed.
   */
  setRecurrence(input: {
    taskId: string;
    rule: { readonly rrule: string; readonly tzid?: string } | null;
  }): AsyncResult<TaskRecurrence | undefined>;
  /** Creates the next item of a repeating one. Service only, idempotent. */
  repeat(input: {
    taskId: string;
    dueAt: Temporal.Instant;
  }): AsyncResult<Task<F>>;
  /** Watches, follows or mutes an item (`null` clears). Needs notifications. */
  watch(input: {
    taskId: string;
    level: TaskWatchLevel | null;
  }): AsyncResult<boolean>;
  watchers(taskId: string): AsyncResult<TaskWatcher[]>;
  /**
   * One keyset page of a tenant's items, newest number first. `filters` takes
   * `state`, `priority`, `teamId`, `projectId`, `iterationId`, `parentId`,
   * `assigneeId` (each a value or a list) and `open`; `q` matches the title and
   * identifier (ADR 1077).
   */
  page(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<Task<F>>>;
  /** Counts per `state` or `priority` for the page's `q` and filters. */
  facets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many items match the page's `q` and filters. */
  count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
  /** One item, or a `not_found` error. `get` returns `undefined` instead. */
  getTask(taskId: string): AsyncResult<Task<F>>;
  /** One keyset page of a tenant's projects by name. */
  pageProjects(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<Project>>;
  /** Counts per `status` for the page's `q` and filters. */
  projectFacets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many projects match the page's `q` and filters. */
  countProjects(
    options: CountOptions & RequiredTenantOption,
  ): AsyncResult<Count>;
  /** One project, or a `not_found` error. */
  getProject(projectId: string): AsyncResult<Project>;
  /** A capped convenience; `page` pages by keyset (ADR 1077). */
  list(
    input: { organizationId: string } & TaskListOptions,
  ): AsyncResult<Task<F>[]>;
  saveProject(input: {
    organizationId: string;
    project: Partial<
      Omit<
        Project,
        "id" | "progress" | "startOn" | "targetOn" | "budget" | "budgetHours"
      >
    > & {
      readonly id?: string;
      readonly startOn?: Temporal.PlainDate | null;
      readonly targetOn?: Temporal.PlainDate | null;
      readonly budget?: Money | null;
      readonly budgetHours?: number | null;
      readonly archived?: boolean;
    };
  }): AsyncResult<Project>;
  saveIteration(input: {
    organizationId: string;
    iteration: Partial<Omit<Iteration, "id">> & { readonly id?: string };
  }): AsyncResult<Iteration>;
  /** Iterations of a tenant, soonest first. `teamId` narrows them. */
  pageIterations(input: {
    organizationId: string;
    teamId?: string | undefined;
    limit?: number | undefined;
  }): AsyncResult<Iteration[]>;
  /** One iteration, or a `not_found` error. */
  getIteration(iterationId: string): AsyncResult<Iteration>;
  /** Deletes an iteration. Tasks that pointed at it keep no iteration. */
  removeIteration(iterationId: string): AsyncResult<boolean>;
  /** Archives a project and records `project.archived`. */
  archiveProject(projectId: string): AsyncResult<boolean>;
  /** Brings an archived project back and records `project.restored`. */
  restoreProject(projectId: string): AsyncResult<boolean>;
  /**
   * Deletes a project that is already archived, unlinks its tasks and records
   * `project.deleted`.
   */
  removeProject(projectId: string): AsyncResult<boolean>;
  /** Saves a milestone on a project. Omit `milestoneId` to create one. */
  saveMilestone(input: {
    organizationId: string;
    milestoneId?: string;
    projectId: string;
    name: string;
    description?: string;
    targetOn?: string;
    rank?: string;
  }): AsyncResult<Readonly<Record<string, unknown>>>;
  /** The milestones of one project, in rank order. */
  pageMilestones(
    projectId: string,
  ): AsyncResult<readonly { readonly id: string; readonly name: string }[]>;
  removeMilestone(milestoneId: string): AsyncResult<boolean>;
  /** Moves a triaged task to the backlog. */
  acceptTask(taskId: string): AsyncResult<Readonly<Record<string, unknown>>>;
  /** Closes a triaged task with the reason `not_planned`. */
  declineTask(taskId: string): AsyncResult<Readonly<Record<string, unknown>>>;
  /** Closes a task as a duplicate and copies its watchers to the original. */
  markDuplicate(input: {
    taskId: string;
    originalId: string;
  }): AsyncResult<Readonly<Record<string, unknown>>>;
  /** Hides a task until `until`. Housekeeping clears it. */
  snoozeTask(input: {
    taskId: string;
    until: string;
  }): AsyncResult<Readonly<Record<string, unknown>>>;
  /** Copies a project, its milestones and its root tasks. */
  cloneProject(input: {
    sourceId: string;
    shiftDays?: number;
  }): AsyncResult<Readonly<Record<string, unknown>>>;
  /** The cycle length, cooldown and rollover of one team. */
  saveIterationCadence(input: {
    organizationId: string;
    teamId: string;
    weeks?: number;
    cooldownDays?: number;
    startWeekday?: number;
    upcoming?: number;
    rollover?: boolean;
  }): AsyncResult<Readonly<Record<string, unknown>>>;
  /** Scope, started and completed per day for one iteration. */
  iterationBurnup(
    iterationId: string,
  ): AsyncResult<
    readonly {
      readonly day: string;
      readonly scope: number;
      readonly started: number;
      readonly completed: number;
    }[]
  >;
  /** The task id behind an identifier, including one a move retired. */
  resolveIdentifier(input: {
    organizationId: string;
    identifier: string;
  }): AsyncResult<string | undefined>;
  /**
   * Moves the item to `stageId`, a stage of the `completed` category, and
   * checks that the item is completed afterwards. A stage of another category
   * comes back as an `invalid_input` error (the item has moved by then).
   */
  complete(input: {
    taskId: string;
    /** The first stage of the `completed` category when left out. */
    stageId?: string | undefined;
    /** Kept as `closeNote` and sent with `task.closed`. */
    note?: string | undefined;
  }): AsyncResult<true>;
  /** `complete` for a stage of the `canceled` category. */
  cancel(input: {
    taskId: string;
    stageId?: string | undefined;
    note?: string | undefined;
  }): AsyncResult<true>;
  /**
   * Adds `userId` to the item's assignees and keeps the others; `assign`
   * replaces them. The client has no signed-in user, so the caller passes its
   * id (`ctx.user.id` in an action). Returns the assignee count, and does
   * nothing when the user is already assigned.
   */
  assignToMe(input: { taskId: string; userId: string }): AsyncResult<number>;
  /**
   * Moves a closed item back to `stageId`, a stage of an open category, and
   * checks that it is open afterwards.
   */
  reopen(input: { taskId: string; stageId: string }): AsyncResult<true>;
}

export interface TasksOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  readonly schema?: string;
  /**
   * A Standard Schema for the item's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on reads, and validates them on `create` and `update`.
   */
  readonly fields?: S;
  readonly hooks?: NoInfer<BlockHooks<Tasks<FieldsOf<S>>>>;
  readonly logger?: Logger;
  /** Claims `create({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly mappers?: readonly ErrorMapper[];
  /**
   * The `custom-fields` port, which `create({ custom })` sets values through.
   * `createBlocks` passes it.
   */
  readonly customFields?: Pick<CustomFields, "setValue">;
}

/** The fields `update` writes without the `fields` schema. */
const BUILT_IN: ReadonlySet<string> = new Set<TaskField>([
  "title",
  "body",
  "parentId",
  "teamId",
  "projectId",
  "iterationId",
  "priority",
  "estimate",
  "progress",
  "startAt",
  "endAt",
  "dueAt",
  "dueOn",
  "stageId",
  "closeReason",
  "window",
]);

/** The states of an item that is not closed. */
const OPEN_STATES: readonly TaskState[] = [
  "triage",
  "backlog",
  "unstarted",
  "started",
];

const KNOWN = new Set([
  "id",
  "tenant_id",
  "number",
  "identifier",
  "title",
  "body",
  "parent_id",
  "team_id",
  "project_id",
  "iteration_id",
  "milestone_id",
  "duplicate_of",
  "snoozed_until",
  "priority",
  "estimate",
  "progress",
  "start_at",
  "end_at",
  "due_at",
  "due_on",
  "pipeline_id",
  "stage_id",
  "stage_entered_at",
  "state",
  "close_reason",
  "closed_at",
  "close_note",
  "waiting_on",
  "claim",
  "held_at",
  "hold_kind",
  "hold_return_stage_id",
  "delegate_profile",
  "locked",
  "rank",
  "archived_at",
  "subtasks",
  "recurs_from",
  "checklist",
  "recurrence",
  "created_by",
  "created_at",
  "updated_at",
  "assignees",
]);

const idsOf = (value: unknown): string[] =>
  Array.isArray(value) ? value.map((each) => textOf(each)) : [];

const setResultOf = (value: unknown): TaskSetResult => {
  const row = isRecord(value) ? value : {};

  return { ids: idsOf(row["ids"]), skipped: idsOf(row["skipped"]) };
};

function itemOf(value: unknown): Task {
  const row = recordOf(value, "work item");
  const reason = optionalText(row["close_reason"]);

  return compact<Task>({
    id: textOf(row["id"]),
    organizationId: textOf(row["tenant_id"]),
    number: BigInt(textOf(row["number"])),
    identifier: textOf(row["identifier"]),
    title: textOf(row["title"]),
    body: optionalText(row["body"]),
    parentId: optionalText(row["parent_id"]),
    teamId: optionalText(row["team_id"]),
    projectId: optionalText(row["project_id"]),
    iterationId: optionalText(row["iteration_id"]),
    milestoneId: optionalText(row["milestone_id"]),
    duplicateOfId: optionalText(row["duplicate_of"]),
    snoozedUntil: optionalInstant(row["snoozed_until"]),
    priority: num(row["priority"]) ?? 0,
    estimate: num(row["estimate"]),
    progress: num(row["progress"]),
    subtasks: subtasksOf(row["subtasks"]),
    startAt: optionalInstant(row["start_at"]),
    endAt: optionalInstant(row["end_at"]),
    dueAt: optionalInstant(row["due_at"]),
    dueOn: optionalPlainDateOf(row["due_on"]),
    pipelineId: optionalText(row["pipeline_id"]),
    stageId: optionalText(row["stage_id"]),
    stageEnteredAt: optionalInstant(row["stage_entered_at"]),
    state: enumOrThrow(row["state"], STATES, "work item state"),
    closeReason:
      reason === undefined
        ? undefined
        : enumOrThrow(
            reason,
            ["completed", "not_planned", "duplicate", "failed"] as const,
            "close reason",
          ),
    closedAt: optionalInstant(row["closed_at"]),
    closeNote: optionalText(row["close_note"]),
    waitingOn: num(row["waiting_on"]),
    claim: liveClaimOf(row["claim"]),
    heldAt: optionalInstant(row["held_at"]),
    holdKind: optionalText(row["hold_kind"]),
    delegateProfile: reservationOf(row["delegate_profile"]),
    locked: row["locked"] === true,
    rank: textOf(row["rank"]),
    assigneeIds: Array.isArray(row["assignees"])
      ? row["assignees"].map(String)
      : [],
    checklist: checklistSummaryOf(row["checklist"]),
    recurrence: recurrenceOf(row["recurrence"]),
    recursFromId: optionalText(row["recurs_from"]),
    fields: Object.fromEntries(
      Object.entries(row).filter(([key]) => !KNOWN.has(key)),
    ),
    archived: row["archived_at"] !== null && row["archived_at"] !== undefined,
    createdAt: requiredInstant(row["created_at"], "createdAt"),
    updatedAt: requiredInstant(row["updated_at"], "updatedAt"),
  });
}

function subtasksOf(
  value: unknown,
): { readonly done: number; readonly total: number } | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const done = num(value["done"]);
  const total = num(value["total"]);

  return done === undefined || total === undefined
    ? undefined
    : { done, total };
}

function reservationOf(value: unknown): Task["delegateProfile"] {
  if (!isRecord(value)) {
    return undefined;
  }

  const name = optionalText(value["name"]);
  const userId = optionalText(value["userId"]);

  return name === undefined || userId === undefined
    ? undefined
    : { name, userId };
}

function checklistSummaryOf(value: unknown): Task["checklist"] {
  const row = isRecord(value) ? value : {};

  return { total: num(row["total"]) ?? 0, done: num(row["done"]) ?? 0 };
}

function recurrenceOf(value: unknown): TaskRecurrence | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  return {
    rrule: textOf(value["rrule"]),
    tzid: textOf(value["tzid"]),
    dtstart: requiredInstant(value["dtstart"], "dtstart"),
  };
}

function checklistItemOf(value: unknown): ChecklistItem {
  const row = recordOf(value, "checklist item");

  return compact<ChecklistItem>({
    id: textOf(row["id"]),
    taskId: textOf(row["taskId"]),
    title: textOf(row["title"]),
    done: row["done"] === true,
    doneAt: optionalInstant(row["doneAt"]),
    doneBy: optionalText(row["doneBy"]),
    rank: textOf(row["rank"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  });
}

function watcherOf(value: unknown): TaskWatcher {
  const row = recordOf(value, "watcher");

  return {
    userId: textOf(row["userId"]),
    level: enumOrThrow(
      row["level"],
      ["all", "participating"] as const,
      "watch level",
    ),
  };
}

function nodeOf(value: unknown): TaskNode {
  const row = recordOf(value, "work item node");

  return compact<TaskNode>({
    id: textOf(row["id"]),
    parentId: optionalText(row["parentId"]),
    identifier: textOf(row["identifier"]),
    title: textOf(row["title"]),
    state: enumOrThrow(row["state"], STATES, "work item state"),
    startAt: optionalInstant(row["startAt"]),
    endAt: optionalInstant(row["endAt"]),
    dueAt: optionalInstant(row["dueAt"]),
    dueOn: optionalPlainDateOf(row["dueOn"]),
    locked: row["locked"] === true,
    depth: num(row["depth"]) ?? 0,
    progress: num(row["progress"]) ?? 0,
  });
}

/** A value as the database reads it: instants and dates as ISO text. */
function valueArg(value: unknown): unknown {
  if (
    value instanceof temporal().Instant ||
    value instanceof temporal().PlainDate
  ) {
    return value.toString();
  }

  return value;
}

const args = (input: object): Record<string, unknown> =>
  Object.fromEntries(
    Object.entries(input).map(([key, value]) => [key, valueArg(value)]),
  );

/**
 * The tasks block: issues and tasks on pipelines, with batched edits for a grid
 * or a Gantt chart, assignees, a progress tree, projects and iterations.
 */
export function createTasks<S extends StandardSchemaV1 | undefined = undefined>(
  options: TasksOptions<S>,
): Tasks<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);

  const call = blockCall(options.transport, options.schema, options.mappers);

  const jsonObject = (value: unknown): Readonly<Record<string, unknown>> =>
    isRecord(value) ? value : {};

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "work item fields",
  );

  /**
   * `create_task`, claimed through the `idempotency` option when a key is
   * given.
   */
  const claimed = (
    name: string,
    scope: string,
    key: string | undefined,
    sent: Readonly<Record<string, unknown>>,
  ): AsyncResult<Task> =>
    idempotentCall({
      claims: options.idempotency,
      key,
      scope,
      name,
      args: sent,
      run: () => call(name, sent, (value) => value),
      decode: itemOf,
    });

  /** Moves the item, then checks the state the stage's category gave it. */
  const settle = (
    { taskId, stageId }: { taskId: string; stageId: string },
    expected: readonly TaskState[],
    label: string,
  ): AsyncResult<true> =>
    hooked
      .move({ taskId, stageId })
      .andThen(() => hooked.get(taskId))
      .andThen((item) =>
        Promise.resolve(
          item !== undefined && expected.includes(item.state)
            ? ok(true as const)
            : err(
                dbError(
                  "invalid_input",
                  `Stage ${stageId} does not make work item ${taskId} ${label}`,
                ),
              ),
        ),
      );

  /**
   * `close_task` when there is a note or no stage to move to, so the SQL picks
   * the stage and stores the note. A bare stage keeps the move-then-check path,
   * which also works on a database that hasn't taken the 0.82 upgrade.
   */
  const close = (
    {
      taskId,
      stageId,
      note,
    }: {
      taskId: string;
      stageId?: string | undefined;
      note?: string | undefined;
    },
    outcome: "completed" | "canceled",
  ): AsyncResult<true> =>
    stageId !== undefined && note === undefined
      ? settle({ taskId, stageId }, [outcome], outcome)
      : call(
          "close_task",
          { task: taskId, outcome, note: note ?? null, stage: stageId ?? null },
          () => true as const,
        );

  const taskPages = entityList<Task, RequiredTenantOption>({
    entity: "task",
    surface: taskListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_tasks",
    rowOf: (row) => itemOf(row),
  });

  const projectPages = entityList<Project, RequiredTenantOption>({
    entity: "project",
    surface: projectListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_projects",
    rowOf: (row) => projectOf(row),
  });

  const client: Tasks<F> = {
    create: ({
      organizationId,
      input,
      assigneeIds,
      custom,
      idempotencyKey,
      needs,
    }) => {
      const { fields: extra, attachmentIds, ...attrs } = input;
      const entries = Object.entries(custom ?? {});

      if (entries.length > 0 && options.customFields === undefined) {
        return AsyncResult.err(
          dbError(
            "invalid_input",
            "createTasks needs the customFields port to set custom values",
            { hint: "TASKS_CUSTOM_FIELDS_MISSING" },
          ),
        );
      }

      return fields
        .args(extra)
        .andThen((checked) =>
          claimed("create_task", organizationId, idempotencyKey, {
            tenant: organizationId,
            attrs: {
              ...args(attrs),
              ...(attachmentIds === undefined
                ? {}
                : { attachments: [...attachmentIds] }),
              ...(needs === undefined ? {} : { needs: [...needs] }),
              ...(checked === undefined ? {} : { fields: checked }),
            },
            assignees: assigneeIds === undefined ? null : [...assigneeIds],
          }).andThen(fields.row),
        )
        .andThen(async (created) => {
          for (const [definitionId, value] of entries) {
            // SAFETY: the check above returned when entries exist without the port.
            const set = await options.customFields!.setValue({
              subject: { type: "task", id: created.id },
              definitionId,
              value,
            });

            if (!set.ok) {
              await hooked.purge(created.id);

              return set;
            }
          }

          return ok(created);
        });
    },
    clone: ({ sourceId, overrides }) =>
      call(
        "clone_task",
        { source: sourceId, overrides: overrides ?? null },
        itemOf,
      ).andThen(fields.row),
    update: ({ changes, ...updateOptions }) =>
      AsyncResult.from(async () => {
        for (const change of changes) {
          if (BUILT_IN.has(change.field)) {
            continue;
          }

          const valid = await fields.write({ [change.field]: change.value });

          if (!valid.ok) {
            return valid;
          }
        }

        return ok(changes);
      }).andThen((checked) =>
        call(
          "update_tasks",
          {
            changes: checked.map((change) => ({
              taskId: change.taskId,
              field: change.field,
              ...(change.expectedVersion === undefined
                ? {}
                : { expectedVersion: change.expectedVersion.toString() }),
              value:
                change.field === "window" && isRecord(change.value)
                  ? args(change.value)
                  : valueArg(change.value),
            })),
            ...(updateOptions.atomic === true ? { atomic: true } : {}),
          },
          (value) => {
            const row = recordOf(value, "update_tasks");

            return {
              accepted: recordsOf(row["accepted"], "accepted").map((item) => ({
                taskId: textOf(item["taskId"]),
                field: textOf(item["field"]),
              })),
              rejected: recordsOf(row["rejected"], "rejected").map((item) =>
                compact<TaskChangeResult["rejected"][number]>({
                  taskId: textOf(item["taskId"]),
                  field: textOf(item["field"]),
                  hint: optionalText(item["hint"]),
                  reason: textOf(item["reason"]),
                }),
              ),
            };
          },
        ).andThen((result) => strictChanges(result, updateOptions.strict)),
      ),
    move: ({ taskId, stageId, beforeId, afterId }) =>
      beforeId === undefined && afterId === undefined
        ? hooked
            .update({
              changes: [{ taskId, field: "stageId", value: stageId }],
              strict: true,
            })
            .map(() => true as const)
        : call(
            "move_task",
            {
              task: taskId,
              stage: stageId,
              before: beforeId ?? null,
              after: afterId ?? null,
            },
            () => true as const,
          ),
    ...coordinationClient<F>({
      call,
      itemOf,
      fields,
      idempotency: options.idempotency,
      args,
    }),
    assign: ({ taskId, userIds }) =>
      call(
        "set_task_assignees",
        { task: taskId, users: [...userIds] },
        (value) => num(value) ?? 0,
      ),
    // SAFETY: the implementation handles both overloads of `archive`.
    archive: ((
      input:
        | { taskId: string; archived?: boolean | undefined }
        | { taskIds: readonly string[]; archived?: boolean | undefined },
    ) => {
      const archived = input.archived ?? true;

      return "taskIds" in input
        ? call(
            "archive_tasks",
            { ids: [...input.taskIds], archived },
            setResultOf,
          )
        : call(
            "archive_task",
            { task: input.taskId, archived },
            (value) => value === true,
          );
    }) as Tasks<F>["archive"],
    // SAFETY: the implementation handles both overloads of `restore`.
    restore: ((target: string | readonly string[]) =>
      typeof target === "string"
        ? call(
            "archive_task",
            { task: target, archived: false },
            (value) => value === true,
          )
        : call(
            "archive_tasks",
            { ids: [...target], archived: false },
            setResultOf,
          )) as Tasks<F>["restore"],
    // SAFETY: the implementation handles both overloads of `purge`.
    purge: ((target: string | readonly string[]) =>
      typeof target === "string"
        ? call("purge_task", { task: target }, (value) => value === true)
        : call(
            "purge_tasks",
            { ids: [...target] },
            setResultOf,
          )) as Tasks<F>["purge"],
    // SAFETY: the implementation handles both overloads of `remove`.
    // oxlint-disable-next-line typescript/no-deprecated -- implements the deprecated alias of `purge`.
    remove: ((target: string | readonly string[]) =>
      typeof target === "string"
        ? call("delete_task", { task: target }, (value) => value === true)
        : call(
            "delete_tasks",
            { ids: [...target] },
            setResultOf,
          )) as Tasks<F>["remove"],
    bulk: (ids, action, bulkOptions) =>
      bulkOfSet(
        ids,
        (unique) =>
          action === "purge"
            ? call("purge_tasks", { ids: [...unique] }, setResultOf)
            : action === "remove"
              ? call("delete_tasks", { ids: [...unique] }, setResultOf)
              : call(
                  "archive_tasks",
                  { ids: [...unique], archived: action === "archive" },
                  setResultOf,
                ),
        bulkOptions,
      ),
    tree: (rootId) =>
      call("task_tree", { root: rootId }, (value) =>
        recordsOf(value, "task_tree").map(nodeOf),
      ),
    get: (taskId) =>
      call("get_task", { task: taskId }, (value) =>
        value === null || value === undefined ? undefined : itemOf(value),
      ).andThen((item) =>
        item === undefined ? AsyncResult.ok(undefined) : fields.row(item),
      ),
    checklist: (taskId) =>
      call("list_task_checklist", { task: taskId }, (value) =>
        recordsOf(value, "list_task_checklist").map(checklistItemOf),
      ),
    saveChecklistItem: ({ taskId, input, checklistItemId }) =>
      call(
        "upsert_task_checklist_item",
        { task: taskId, checklist_item: checklistItemId ?? null, attrs: input },
        checklistItemOf,
      ),
    removeChecklistItem: (checklistItemId) =>
      call(
        "delete_task_checklist_item",
        { checklist_item: checklistItemId },
        (value) => value === true,
      ),
    setRecurrence: ({ taskId, rule }) =>
      call(
        "set_task_recurrence",
        { task: taskId, rrule: rule?.rrule ?? null, tzid: rule?.tzid ?? "UTC" },
        recurrenceOf,
      ),
    repeat: ({ taskId, dueAt }) =>
      call(
        "repeat_task",
        { task: taskId, due_at: dueAt.toString() },
        itemOf,
      ).andThen(fields.row),
    watch: ({ taskId, level }) =>
      call("watch_task", { task: taskId, level }, (value) => value === true),
    watchers: (taskId) =>
      call("list_task_watchers", { task: taskId }, (value) =>
        recordsOf(value, "list_task_watchers").map(watcherOf),
      ),
    page: (pageOptions) =>
      taskPages
        .page(pageOptions)
        .andThen((page) =>
          fields.rows(page.items).map((items) => ({ ...page, items })),
        ),
    facets: taskPages.facets,
    count: taskPages.count,
    getTask: (taskId) =>
      hooked
        .get(taskId)
        .andThen((item) => foundOrNotFound("task", item, taskId)),
    pageProjects: projectPages.page,
    projectFacets: projectPages.facets,
    countProjects: projectPages.count,
    getProject: (projectId) =>
      call("get_project", { project: projectId }, (value) =>
        value === null || value === undefined ? undefined : projectOf(value),
      ).andThen((project) => foundOrNotFound("project", project, projectId)),
    list: ({ organizationId, ...list }) => {
      const { search, after, limit, ...filter } = list;

      return call(
        "list_tasks",
        {
          tenant: organizationId,
          filter,
          search: search ?? null,
          after: after ?? null,
          page_size: limit ?? null,
        },
        (value) => recordsOf(value, "list_tasks").map(itemOf),
      ).andThen(fields.rows);
    },
    saveProject: ({ organizationId, project }) => {
      const { id, budget, ...attrs } = project;

      const amounts =
        budget === undefined
          ? {}
          : {
              budgetAmount: budget === null ? null : amountText(budget),
              budgetCurrency: budget?.currency ?? null,
            };

      return call(
        "upsert_project",
        {
          tenant: organizationId,
          project: id ?? null,
          attrs: { ...args(attrs), ...amounts },
        },
        projectOf,
      );
    },
    saveIteration: ({ organizationId, iteration }) => {
      const { id, ...attrs } = iteration;

      return call(
        "upsert_iteration",
        { tenant: organizationId, iteration: id ?? null, attrs: args(attrs) },
        iterationOf,
      );
    },
    pageIterations: ({ organizationId, teamId, limit }) =>
      call(
        "page_iterations",
        {
          tenant: organizationId,
          filters: {
            ...(teamId === undefined ? {} : { teamId }),
            ...(limit === undefined ? {} : { limit }),
          },
        },
        (value) => recordsOf(value, "page_iterations").map(iterationOf),
      ),
    getIteration: (iterationId) =>
      call("get_iteration", { iteration: iterationId }, (value) =>
        value === null || value === undefined ? undefined : iterationOf(value),
      ).andThen((iteration) =>
        foundOrNotFound("iteration", iteration, iterationId),
      ),
    removeIteration: (iterationId) =>
      call(
        "remove_iteration",
        { iteration: iterationId },
        (value) => value === true,
      ),
    archiveProject: (projectId) =>
      call(
        "archive_project",
        { project: projectId, archived: true },
        (value) => value === true,
      ),
    restoreProject: (projectId) =>
      call(
        "archive_project",
        { project: projectId, archived: false },
        (value) => value === true,
      ),
    removeProject: (projectId) =>
      call("remove_project", { project: projectId }, (value) => value === true),
    saveMilestone: (input) =>
      call(
        "save_milestone",
        {
          tenant: input.organizationId,
          id: input.milestoneId ?? null,
          attrs: {
            projectId: input.projectId,
            name: input.name,
            description: input.description ?? null,
            targetOn: input.targetOn ?? null,
            rank: input.rank ?? null,
          },
        },
        jsonObject,
      ),
    pageMilestones: (projectId) =>
      call("page_milestones", { project: projectId }, (value) =>
        (Array.isArray(value) ? value : []).flatMap((row) => {
          if (!isRecord(row) || typeof row["id"] !== "string") {
            return [];
          }

          return [
            {
              id: row["id"],
              name: typeof row["name"] === "string" ? row["name"] : "",
            },
          ];
        }),
      ),
    removeMilestone: (milestoneId) =>
      call(
        "remove_milestone",
        { milestone: milestoneId },
        (value) => value === true,
      ),
    acceptTask: (taskId) => call("accept_task", { task: taskId }, jsonObject),
    declineTask: (taskId) => call("decline_task", { task: taskId }, jsonObject),
    markDuplicate: ({ taskId, originalId }) =>
      call(
        "mark_duplicate",
        { task: taskId, original: originalId },
        jsonObject,
      ),
    snoozeTask: ({ taskId, until }) =>
      call("snooze_task", { task: taskId, until }, jsonObject),
    cloneProject: ({ sourceId, shiftDays = 0 }) =>
      call(
        "clone_project",
        { source: sourceId, shift_days: shiftDays },
        jsonObject,
      ),
    saveIterationCadence: (input) =>
      call(
        "save_iteration_cadence",
        {
          tenant: input.organizationId,
          team: input.teamId,
          attrs: {
            weeks: input.weeks ?? null,
            cooldownDays: input.cooldownDays ?? null,
            startWeekday: input.startWeekday ?? null,
            upcoming: input.upcoming ?? null,
            rollover: input.rollover ?? null,
          },
        },
        jsonObject,
      ),
    iterationBurnup: (iterationId) =>
      call("iteration_burnup", { iteration: iterationId }, (value) =>
        (Array.isArray(value) ? value : []).flatMap((row) => {
          if (!isRecord(row) || typeof row["day"] !== "string") {
            return [];
          }

          return [
            {
              day: row["day"],
              scope: typeof row["scope"] === "number" ? row["scope"] : 0,
              started: typeof row["started"] === "number" ? row["started"] : 0,
              completed:
                typeof row["completed"] === "number" ? row["completed"] : 0,
            },
          ];
        }),
      ),
    resolveIdentifier: ({ organizationId, identifier }) =>
      call(
        "resolve_task_identifier",
        { tenant: organizationId, identifier },
        (value) => (typeof value === "string" ? value : undefined),
      ),
    complete: (input) => close(input, "completed"),
    cancel: (input) => close(input, "canceled"),
    reopen: (input) => settle(input, OPEN_STATES, "open"),
    assignToMe: ({ taskId, userId }) =>
      hooked.get(taskId).andThen((item) => {
        if (item === undefined) {
          return Promise.resolve(
            err(dbError("not_found", `Work item ${taskId} not found`)),
          );
        }

        if (item.assigneeIds.includes(userId)) {
          return Promise.resolve(ok(item.assigneeIds.length));
        }

        return hooked.assign({
          taskId,
          userIds: [...item.assigneeIds, userId],
        });
      }),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Tasks<F> = withBlockHooks(client, options.hooks, {
    block: "tasks",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
