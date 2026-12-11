import type { IcsTodo, IcsTodoStatus } from "../calendar/ics.ts";
import type { Task, TaskState } from "./tasks.ts";

import { toIcs } from "../calendar/ics.ts";

export interface TasksIcsOptions {
  /** `X-WR-CALNAME`. */
  readonly name?: string;
  /**
   * The domain in each `UID`, `<task id>@<domain>`, so the UIDs stay the same
   * across exports and unique across apps. Default `better-supabase.local`.
   */
  readonly domain?: string;
  /** The zone a date `DUE` reads a start in. Default `UTC`. */
  readonly tz?: string;
  /** The task's page, for `URL`. */
  readonly url?: (task: Task) => string | undefined;
  readonly prodId?: string;
  /** `DTSTAMP` of the calendar's own lines. Default now. */
  readonly now?: Temporal.Instant;
}

const STATUS: Readonly<Record<TaskState, IcsTodoStatus>> = {
  triage: "needs-action",
  backlog: "needs-action",
  unstarted: "needs-action",
  started: "in-process",
  completed: "completed",
  canceled: "cancelled",
};

/**
 * The iCalendar priority of a task priority: 4 urgent is 1, 3 high is 3, 2
 * medium is 5, 1 low is 9, and 0 none is undefined (RFC 5545 3.8.1.9).
 */
const PRIORITY: readonly number[] = [0, 9, 5, 3, 1];

/** A task as a `VTODO`: the plain date `dueOn` wins over `dueAt`. */
export function taskTodo(task: Task, options: TasksIcsOptions = {}): IcsTodo {
  const url = options.url?.(task);
  const due = task.dueOn ?? task.dueAt;

  return {
    uid: `${task.id}@${options.domain ?? "better-supabase.local"}`,
    title: `${task.identifier} ${task.title}`,
    status: STATUS[task.state],
    ...(task.body === undefined ? {} : { description: task.body }),
    ...(task.startAt === undefined ? {} : { startsAt: task.startAt }),
    ...(due === undefined ? {} : { due }),
    ...(options.tz === undefined ? {} : { tz: options.tz }),
    ...(task.closedAt === undefined ? {} : { completedAt: task.closedAt }),
    priority: PRIORITY[task.priority] ?? 0,
    ...(task.progress === undefined ? {} : { percentComplete: task.progress }),
    ...(url === undefined ? {} : { url }),
    updatedAt: task.updatedAt,
  };
}

/**
 * Tasks as an iCalendar file of `VTODO`s, through `toIcs`, for a to-do app or a
 * calendar's task list.
 */
export function tasksToIcs(
  tasks: readonly Task[],
  options: TasksIcsOptions = {},
): string {
  return toIcs([], {
    todos: tasks.map((task) => taskTodo(task, options)),
    ...(options.name === undefined ? {} : { name: options.name }),
    ...(options.prodId === undefined ? {} : { prodId: options.prodId }),
    ...(options.now === undefined ? {} : { now: options.now }),
  });
}
