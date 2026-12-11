import { describe, expect, it } from "vitest";

import type { Task } from "../../../src/blocks/tasks/tasks.ts";

import { taskTodo, tasksToIcs } from "../../../src/blocks/tasks/tasks-ics.ts";

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

const TASK = {
  id: "w1",
  organizationId: "o",
  number: 12n,
  identifier: "TASK-12",
  title: "Payment API",
  body: "Spec, with a comma",
  priority: 4,
  progress: 40,
  startAt: at("2026-10-20T09:00:00Z"),
  dueOn: Temporal.PlainDate.from("2026-10-23"),
  dueAt: at("2026-10-24T09:00:00Z"),
  state: "started",
  assigneeIds: [],
  locked: false,
  createdAt: at("2026-10-14T09:00:00Z"),
  updatedAt: at("2026-10-15T09:00:00Z"),
  fields: {},
} as unknown as Task;

describe("tasksToIcs", () => {
  it("writes a task as a VTODO with a date DUE from dueOn", () => {
    const ics = tasksToIcs([TASK], { domain: "app.test", name: "Work" });

    expect(ics).toContain(
      "BEGIN:VTODO\r\nUID:w1@app.test\r\nDTSTAMP:20261015T090000Z\r\n",
    );
    expect(ics).toContain(
      "DTSTART;VALUE=DATE:20261020\r\nDUE;VALUE=DATE:20261023\r\n",
    );
    expect(ics).toContain("SUMMARY:TASK-12 Payment API\r\n");
    expect(ics).toContain("DESCRIPTION:Spec\\, with a comma\r\n");
    expect(ics).toContain(
      "STATUS:IN-PROCESS\r\nPRIORITY:1\r\nPERCENT-COMPLETE:40\r\nEND:VTODO",
    );
    expect(ics).toContain("X-WR-CALNAME:Work");
  });

  it("uses dueAt without dueOn and marks a completed task", () => {
    const done = {
      ...TASK,
      dueOn: undefined,
      state: "completed",
      closedAt: at("2026-10-22T10:00:00Z"),
      priority: 0,
    } as unknown as Task;

    const todo = taskTodo(done);

    expect(todo).toMatchObject({
      uid: "w1@better-supabase.local",
      status: "completed",
      priority: 0,
    });

    const ics = tasksToIcs([done]);

    expect(ics).toContain(
      "DTSTART:20261020T090000Z\r\nDUE:20261024T090000Z\r\n",
    );
    expect(ics).toContain(
      "STATUS:COMPLETED\r\nCOMPLETED:20261022T100000Z\r\nPRIORITY:0\r\n",
    );
  });

  it("leaves out a start that isn't before the due day", () => {
    const late = {
      ...TASK,
      startAt: at("2026-10-23T09:00:00Z"),
    } as unknown as Task;

    expect(tasksToIcs([late])).not.toContain("DTSTART");
  });
});
