import { describe, expect, it, vi } from "vitest";

import { createTasks } from "../../../src/blocks/tasks/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

function transport(
  results: Record<string, (args: Record<string, unknown>) => unknown>,
) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);
      const result = results[fn];

      if (!result) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(result(args));
    },
  };
}

const ROW = {
  id: "w1",
  tenant_id: "o",
  number: 12,
  identifier: "TASK-12",
  title: "Payment API",
  body: "Spec",
  parent_id: "w0",
  team_id: "t1",
  project_id: "p1",
  iteration_id: "i1",
  priority: 2,
  estimate: "3.50",
  progress: 40,
  start_at: "2026-10-20T09:00:00Z",
  end_at: "2026-10-23T09:00:00Z",
  due_at: "2026-10-24T09:00:00Z",
  pipeline_id: "pl1",
  stage_id: "s1",
  stage_entered_at: "2026-10-20T09:00:00Z",
  state: "completed",
  close_reason: "duplicate",
  closed_at: "2026-10-21T09:00:00Z",
  locked: true,
  rank: "V",
  archived_at: null,
  created_by: "u1",
  created_at: "2026-10-14T09:00:00Z",
  updated_at: "2026-10-14T09:00:00Z",
  assignees: ["u1", "u2"],
  customer_id: 7,
};

describe("tasks block", () => {
  it("creates with instants as ISO text and reads every field", async () => {
    const t = transport({ create_task: () => ROW });

    const item = await createTasks({ transport: t })
      .create({
        organizationId: "o",
        input: {
          title: "Payment API",
          startAt: Temporal.Instant.from("2026-10-20T09:00:00Z"),
        },
        assigneeIds: ["u1"],
      })
      .orThrow();

    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      attrs: { title: "Payment API", startAt: "2026-10-20T09:00:00Z" },
      assignees: ["u1"],
    });
    expect(item).toMatchObject({
      number: 12n,
      estimate: 3.5,
      state: "completed",
      closeReason: "duplicate",
      locked: true,
      assigneeIds: ["u1", "u2"],
      fields: { customer_id: 7 },
    });
  });

  it("sends and reads dueOn as a plain date", async () => {
    const t = transport({
      create_task: () => ({ ...ROW, due_on: "2026-10-23" }),
      update_tasks: () => ({ accepted: [], rejected: [] }),
    });

    const items = createTasks({ transport: t });

    const item = await items
      .create({
        organizationId: "o",
        input: {
          title: "Payment API",
          dueOn: Temporal.PlainDate.from("2026-10-23"),
        },
      })
      .orThrow();

    expect(t.calls[0]?.[1]).toMatchObject({
      attrs: { title: "Payment API", dueOn: "2026-10-23" },
    });
    expect(item.dueOn?.toString()).toBe("2026-10-23");
    expect(item.fields).not.toHaveProperty("due_on");

    await items
      .update({
        changes: [
          {
            taskId: "w1",
            field: "dueOn",
            value: Temporal.PlainDate.from("2026-10-30"),
          },
        ],
      })
      .orThrow();

    expect(t.calls[1]?.[1]).toEqual({
      changes: [{ taskId: "w1", field: "dueOn", value: "2026-10-30" }],
    });
  });

  it("creates and starts the SLA clocks in one call", async () => {
    const t = transport({
      create_task_with_sla: () => ({
        task: ROW,
        clocks: [
          {
            id: "c1",
            subject_type: "work_item",
            subject_id: "w1",
            metric: "first_response",
            started_at: "2026-10-14T09:00:00Z",
            due_at: "2026-10-14T13:00:00Z",
            state: "running",
          },
        ],
      }),
    });

    const created = await createTasks({ transport: t })
      .createWithSla({
        organizationId: "o",
        input: { title: "Payment API" },
        assigneeIds: ["u1"],
        subjectType: "work_item",
      })
      .orThrow();

    expect(t.calls).toHaveLength(1);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      attrs: { title: "Payment API" },
      assignees: ["u1"],
      subject_type: "work_item",
      priority: null,
    });
    expect(created.task.number).toBe(12n);
    expect(created.clocks).toHaveLength(1);
  });

  it("reads a sparse item and sends list filters", async () => {
    const sparse = {
      ...ROW,
      body: null,
      estimate: null,
      progress: null,
      close_reason: null,
      closed_at: null,
      assignees: null,
      customer_id: undefined,
    };

    const t = transport({ list_tasks: () => [sparse] });

    const [item] = await createTasks({ transport: t })
      .list({
        organizationId: "o",
        teamId: "t1",
        states: ["started"],
        open: true,
        search: "pay",
        after: "w9",
        limit: 5,
      })
      .orThrow();

    expect(item?.closeReason).toBeUndefined();
    expect(item?.assigneeIds).toEqual([]);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      filter: { teamId: "t1", states: ["started"], open: true },
      search: "pay",
      after: "w9",
      page_size: 5,
    });
  });

  it("sends changes, assigns, archives, removes and reads the tree", async () => {
    const t = transport({
      update_tasks: () => ({
        accepted: [{ taskId: "w1", field: "endAt" }],
        rejected: [
          {
            taskId: "w1",
            field: "dueAt",
            hint: "TASK_LOCKED",
            reason: "locked",
          },
        ],
      }),
      set_task_assignees: () => 2,
      archive_task: () => true,
      purge_task: () => true,
      task_tree: () => [
        {
          id: "w1",
          parentId: null,
          identifier: "TASK-12",
          title: "x",
          state: "started",
          startAt: null,
          endAt: null,
          dueAt: null,
          locked: false,
          depth: 0,
          progress: 50,
        },
      ],
    });

    const items = createTasks({ transport: t });

    const result = await items
      .update({
        changes: [
          {
            taskId: "w1",
            field: "endAt",
            value: Temporal.Instant.from("2026-10-23T09:00:00Z"),
          },
        ],
      })
      .orThrow();

    expect(result.rejected[0]?.hint).toBe("TASK_LOCKED");
    expect(t.calls[0]?.[1]).toEqual({
      changes: [
        { taskId: "w1", field: "endAt", value: "2026-10-23T09:00:00Z" },
      ],
    });

    await items
      .update({
        changes: [
          {
            taskId: "w1",
            field: "window",
            value: {
              startAt: Temporal.Instant.from("2026-10-22T09:00:00Z"),
              endAt: null,
            },
          },
        ],
        atomic: true,
      })
      .orThrow();

    expect(t.calls[1]?.[1]).toEqual({
      changes: [
        {
          taskId: "w1",
          field: "window",
          value: { startAt: "2026-10-22T09:00:00Z", endAt: null },
        },
      ],
      atomic: true,
    });

    const strict = await items.update({
      changes: [{ taskId: "w1", field: "dueAt", value: null }],
      strict: true,
    });

    expect(strict.ok ? undefined : strict.error).toMatchObject({
      kind: "raised",
      hint: "TASK_LOCKED",
    });
    expect(
      await items.assign({ taskId: "w1", userIds: ["u1", "u2"] }).orThrow(),
    ).toBe(2);
    expect(await items.archive({ taskId: "w1" }).orThrow()).toBe(true);
    expect(await items.restore("w1").orThrow()).toBe(true);
    expect(await items.purge("w1").orThrow()).toBe(true);
    expect((await items.tree("w1").orThrow())[0]).toMatchObject({
      depth: 0,
      progress: 50,
    });
  });

  it("saves projects and iterations with dates as ISO text", async () => {
    const t = transport({
      upsert_project: () => ({
        id: "p1",
        key: "PAY",
        name: "Payments",
        owner_id: null,
        status: "active",
        start_on: "2026-10-01",
        target_on: null,
        progress: 50,
      }),
      upsert_iteration: () => ({
        id: "i1",
        team_id: null,
        name: "Sprint 1",
        starts_on: "2026-10-19",
        ends_on: "2026-11-01",
      }),
    });

    const items = createTasks({ transport: t });

    const project = await items
      .saveProject({
        organizationId: "o",
        project: {
          key: "PAY",
          name: "Payments",
          startOn: Temporal.PlainDate.from("2026-10-01"),
        },
      })
      .orThrow();

    expect(project).toMatchObject({ key: "PAY", progress: 50 });
    expect(project.startOn?.toString()).toBe("2026-10-01");
    expect(project.archived).toBeUndefined();

    const sprint = await items
      .saveIteration({
        organizationId: "o",
        iteration: { id: "i1", name: "Sprint 1" },
      })
      .orThrow();

    expect(sprint.endsOn.toString()).toBe("2026-11-01");
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      project: null,
      attrs: { key: "PAY", name: "Payments", startOn: "2026-10-01" },
    });
    expect(t.calls[1]?.[1]).toEqual({
      tenant: "o",
      iteration: "i1",
      attrs: { name: "Sprint 1" },
    });
  });
});

describe("tasks block, sparse rows and options", () => {
  it("reads numbers given as numbers, missing dates and an empty tree node", async () => {
    const sparse = {
      ...ROW,
      number: 3,
      estimate: 2,
      progress: null,
      start_at: null,
      end_at: null,
      due_at: null,
      parent_id: null,
      team_id: null,
      project_id: null,
      iteration_id: null,
      pipeline_id: null,
      stage_id: null,
      stage_entered_at: null,
      priority: null,
      assignees: "u1",
      archived_at: "2026-10-14T09:00:00Z",
    };

    const t = transport({
      create_task: () => sparse,
      task_tree: () => [
        {
          id: "w1",
          parentId: "w0",
          identifier: "TASK-1",
          title: "x",
          state: "backlog",
          startAt: "2026-10-20T09:00:00Z",
          endAt: "2026-10-21T09:00:00Z",
          dueAt: "2026-10-22T09:00:00Z",
          locked: true,
          depth: null,
          progress: null,
        },
      ],
      upsert_project: () => ({
        id: "p1",
        key: "PAY",
        name: "Payments",
        owner_id: "u1",
        status: "planned",
        start_on: null,
        target_on: "2026-12-31",
        progress: null,
        archived_at: "2026-11-01T00:00:00Z",
        created_at: "2026-10-01T00:00:00Z",
        updated_at: "2026-11-01T00:00:00Z",
      }),
      upsert_iteration: () => ({
        id: "i1",
        team_id: "t1",
        name: "Sprint",
        starts_on: null,
        ends_on: null,
      }),
    });

    const items = createTasks({
      transport: t,
      logger: {
        error: () => undefined,
        warn: () => undefined,
        info: () => undefined,
        debug: () => undefined,
      },
      hooks: { tree: { after: () => undefined } },
    });

    const item = await items
      .create({ organizationId: "o", input: { title: "x" } })
      .orThrow();

    expect(item).toMatchObject({
      number: 3n,
      estimate: 2,
      priority: 0,
      assigneeIds: [],
      archived: true,
    });
    expect(item.progress).toBeUndefined();
    expect(t.calls[0]?.[1]).toMatchObject({ assignees: null });

    const [node] = await items.tree("w1").orThrow();

    expect(node).toMatchObject({
      parentId: "w0",
      locked: true,
      depth: 0,
      progress: 0,
    });
    expect(node?.dueAt).toBeDefined();

    const project = await items
      .saveProject({
        organizationId: "o",
        project: { id: "p1", startOn: null },
      })
      .orThrow();

    expect(project).toMatchObject({
      ownerId: "u1",
      status: "planned",
      archived: true,
    });
    expect(project.startOn).toBeUndefined();
    expect(project.createdAt?.toString()).toBe("2026-10-01T00:00:00Z");
    expect(project.updatedAt?.toString()).toBe("2026-11-01T00:00:00Z");

    const sprint = await items
      .saveIteration({ organizationId: "o", iteration: { name: "Sprint" } })
      .orThrow();

    expect(sprint.teamId).toBe("t1");
    expect(sprint.startsOn.toString()).toBe("1970-01-01");
  });

  it("sends attachments, keeps checklists, a repeat rule and watchers", async () => {
    const rule = {
      rrule: "FREQ=WEEKLY",
      tzid: "Europe/Amsterdam",
      dtstart: "2026-10-24T09:00:00Z",
    };

    const entry = {
      id: "c1",
      taskId: "w1",
      title: "Draft",
      done: true,
      doneAt: "2026-10-22T09:00:00Z",
      doneBy: "u1",
      rank: "V",
      createdAt: "2026-10-21T09:00:00Z",
    };

    const full = {
      ...ROW,
      checklist: { total: 2, done: 1 },
      recurrence: rule,
      recurs_from: "w0",
    };

    const t = transport({
      create_task: () => full,
      get_task: (args) => (args["task"] === "w1" ? full : null),
      list_task_checklist: () => [entry],
      upsert_task_checklist_item: () => ({
        ...entry,
        done: false,
        doneAt: null,
        doneBy: null,
      }),
      delete_task_checklist_item: () => true,
      set_task_recurrence: (args) => (args["rrule"] === null ? null : rule),
      repeat_task: () => ({ ...full, id: "w2", recurs_from: "w1" }),
      watch_task: () => true,
      list_task_watchers: () => [{ userId: "u2", level: "all" }],
    });

    const items = createTasks({ transport: t });

    const item = await items
      .create({
        organizationId: "o",
        input: { title: "Report", attachmentIds: ["a1"] },
      })
      .orThrow();

    expect(t.calls[0]?.[1]).toMatchObject({
      attrs: { title: "Report", attachments: ["a1"] },
    });
    expect(item).toMatchObject({
      checklist: { total: 2, done: 1 },
      recurrence: { rrule: "FREQ=WEEKLY", tzid: "Europe/Amsterdam" },
      recursFromId: "w0",
      fields: { customer_id: 7 },
    });
    expect((await items.get("w1").orThrow())?.id).toBe("w1");
    expect(await items.get("w9").orThrow()).toBeUndefined();
    expect(await items.checklist("w1").orThrow()).toEqual([
      {
        ...entry,
        doneAt: Temporal.Instant.from(entry.doneAt),
        createdAt: Temporal.Instant.from(entry.createdAt),
      },
    ]);

    const saved = await items
      .saveChecklistItem({
        taskId: "w1",
        input: { done: false },
        checklistItemId: "c1",
      })
      .orThrow();

    expect(saved.doneAt).toBeUndefined();
    expect(t.calls.at(-1)?.[1]).toEqual({
      task: "w1",
      checklist_item: "c1",
      attrs: { done: false },
    });

    await items
      .saveChecklistItem({ taskId: "w1", input: { title: "Send" } })
      .orThrow();

    expect(t.calls.at(-1)?.[1]).toMatchObject({ checklist_item: null });
    expect(await items.removeChecklistItem("c1").orThrow()).toBe(true);

    expect(
      (
        await items
          .setRecurrence({ taskId: "w1", rule: { rrule: "FREQ=WEEKLY" } })
          .orThrow()
      )?.dtstart,
    ).toEqual(Temporal.Instant.from(rule.dtstart));
    expect(t.calls.at(-1)?.[1]).toEqual({
      task: "w1",
      rrule: "FREQ=WEEKLY",
      tzid: "UTC",
    });
    expect(
      await items.setRecurrence({ taskId: "w1", rule: null }).orThrow(),
    ).toBeUndefined();

    const next = Temporal.Instant.from("2026-10-31T09:00:00Z");

    expect(
      (await items.repeat({ taskId: "w1", dueAt: next }).orThrow())
        .recursFromId,
    ).toBe("w1");
    expect(t.calls.at(-1)?.[1]).toEqual({
      task: "w1",
      due_at: "2026-10-31T09:00:00Z",
    });
    expect(await items.watch({ taskId: "w1", level: "all" }).orThrow()).toBe(
      true,
    );
    expect(await items.watchers("w1").orThrow()).toEqual([
      { userId: "u2", level: "all" },
    ]);
  });
});

describe("project budgets", () => {
  const PROJECT = {
    id: "p1",
    key: "APO",
    name: "Apollo",
    status: "active",
    start_on: null,
    target_on: null,
  };

  it("sends a budget as minor units and its currency, and reads it back", async () => {
    const t = transport({
      upsert_project: () => ({
        ...PROJECT,
        budget_amount: "50000",
        budget_currency: "EUR",
        budget_hours: "10.50",
      }),
    });

    const items = createTasks({ transport: t });

    const project = await items
      .saveProject({
        organizationId: "o",
        project: {
          key: "APO",
          name: "Apollo",
          budget: money(50_000n, "EUR"),
          budgetHours: 10.5,
        },
      })
      .orThrow();

    expect(project).toMatchObject({
      budget: money(50_000n, "EUR"),
      budgetHours: 10.5,
    });
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      project: null,
      attrs: {
        key: "APO",
        name: "Apollo",
        budgetHours: 10.5,
        budgetAmount: "50000",
        budgetCurrency: "EUR",
      },
    });
  });

  it("clears a budget, and reads a project without one", async () => {
    const t = transport({ upsert_project: () => PROJECT });
    const items = createTasks({ transport: t });

    const project = await items
      .saveProject({
        organizationId: "o",
        project: { id: "p1", budget: null, budgetHours: null },
      })
      .orThrow();

    expect(project.budget).toBeUndefined();
    expect(project.budgetHours).toBeUndefined();
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      project: "p1",
      attrs: { budgetHours: null, budgetAmount: null, budgetCurrency: null },
    });
  });
});

describe("tasks.create with custom values", () => {
  const custom = { d1: "red", d2: "5" };

  it("sets each value on the new task through the port", async () => {
    const t = transport({ create_task: () => ROW });
    const setValue = vi.fn(() => AsyncResult.ok({} as never));

    await createTasks({ transport: t, customFields: { setValue } })
      .create({ organizationId: "o", input: { title: "x" }, custom })
      .orThrow();

    expect(setValue.mock.calls).toEqual([
      [
        {
          subject: { type: "task", id: "w1" },
          definitionId: "d1",
          value: "red",
        },
      ],
      [{ subject: { type: "task", id: "w1" }, definitionId: "d2", value: "5" }],
    ]);
  });

  it("archives and purges sets in one call each and reports skipped ids", async () => {
    const t = transport({
      archive_tasks: () => ({ ids: ["w1"], skipped: ["w2"] }),
      purge_tasks: () => ({ ids: ["w1", "w2"], skipped: [] }),
      delete_tasks: () => ({ ids: ["w1", "w1x"], skipped: [] }),
    });

    const tasks = createTasks({ transport: t });

    await expect(
      tasks.archive({ taskIds: ["w1", "w2"], archived: false }).orThrow(),
    ).resolves.toEqual({ ids: ["w1"], skipped: ["w2"] });

    await expect(tasks.restore(["w1", "w2"]).orThrow()).resolves.toEqual({
      ids: ["w1"],
      skipped: ["w2"],
    });

    await expect(tasks.purge(["w1", "w2"]).orThrow()).resolves.toEqual({
      ids: ["w1", "w2"],
      skipped: [],
    });

    expect(t.calls).toEqual([
      ["archive_tasks", { ids: ["w1", "w2"], archived: false }],
      ["archive_tasks", { ids: ["w1", "w2"], archived: false }],
      ["purge_tasks", { ids: ["w1", "w2"] }],
    ]);
  });

  it("runs bulk(ids, action) over the set calls", async () => {
    const t = transport({
      archive_tasks: () => ({ ids: ["w1"], skipped: ["w2"] }),
      purge_tasks: () => ({ ids: ["w1", "w1x"], skipped: [] }),
    });

    const tasks = createTasks({ transport: t });
    const archived = await tasks.bulk(["w1", "w2", "w1"], "archive").orThrow();

    expect(archived.succeeded).toEqual(["w1"]);
    expect(archived.failed).toMatchObject([
      { id: "w2", error: { kind: "not_found" } },
    ]);

    await tasks.bulk(["w1"], "restore").orThrow();
    await tasks.bulk(["w1", "w1x"], "purge").orThrow();

    expect(await tasks.bulk([], "purge").orThrow()).toEqual({
      succeeded: [],
      failed: [],
    });
    expect(t.calls).toEqual([
      ["archive_tasks", { ids: ["w1", "w2"], archived: true }],
      ["archive_tasks", { ids: ["w1"], archived: false }],
      ["purge_tasks", { ids: ["w1", "w1x"] }],
    ]);

    const tooMany = await tasks.bulk(["a", "b"], "purge", { limit: 1 });

    expect(!tooMany.ok && tooMany.error.hint).toBe("BULK_TOO_MANY");
  });

  it("purges the task when a value is refused", async () => {
    const t = transport({ create_task: () => ROW, purge_task: () => true });

    const setValue = vi.fn(() =>
      AsyncResult.err(dbError("invalid_value", "no")),
    );

    const result = await createTasks({
      transport: t,
      customFields: { setValue },
    }).create({ organizationId: "o", input: { title: "x" }, custom });

    expect(result.ok).toBe(false);
    expect(t.calls.map((each) => each[0])).toEqual([
      "create_task",
      "purge_task",
    ]);
  });

  it("needs the port when custom values are given", async () => {
    const result = await createTasks({ transport: transport({}) }).create({
      organizationId: "o",
      input: { title: "x" },
      custom,
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "TASKS_CUSTOM_FIELDS_MISSING",
    );
  });

  it("reads and writes milestones, cycles and retired identifiers", async () => {
    const iteration = { id: "i1", name: "Cycle" };

    const t = transport({
      page_iterations: () => [iteration],
      get_iteration: (args) => {
        if (args["iteration"] === "none") {
          return null;
        }

        if (args["iteration"] === "missing") {
          return;
        }

        return iteration;
      },
      save_milestone: () => ({ id: "m" }),
      page_milestones: (args) =>
        args["project"] === "empty"
          ? { id: "nope" }
          : [{ id: "m", name: "Launch" }, { id: 1 }, "skip", { id: "n" }],
      remove_milestone: () => true,
      accept_task: () => ({ id: "w" }),
      decline_task: () => null,
      mark_duplicate: () => ({ id: "w" }),
      snooze_task: () => ({ id: "w" }),
      clone_project: () => ({ id: "p" }),
      save_iteration_cadence: () => ({ id: "c" }),
      iteration_burnup: (args) =>
        args["iteration"] === "empty"
          ? { day: "nope" }
          : [
              { day: "2026-11-01", scope: 3, started: 1, completed: 0 },
              { day: 1 },
              "skip",
              { day: "2026-11-02" },
            ],
      resolve_task_identifier: (args) =>
        args["identifier"] === "GONE" ? null : "w1",
    });

    const tasks = createTasks({ transport: t });

    expect(
      await tasks.pageIterations({ organizationId: "o" }).orThrow(),
    ).toMatchObject([{ id: "i1" }]);

    await tasks
      .pageIterations({ organizationId: "o", teamId: "t", limit: 5 })
      .orThrow();

    expect((await tasks.getIteration("none")).ok).toBe(false);
    expect((await tasks.getIteration("missing")).ok).toBe(false);
    expect(await tasks.getIteration("i1").orThrow()).toMatchObject({
      id: "i1",
    });

    await tasks
      .saveMilestone({ organizationId: "o", projectId: "p", name: "Launch" })
      .orThrow();

    expect(
      await tasks
        .saveMilestone({
          organizationId: "o",
          milestoneId: "m",
          projectId: "p",
          name: "Launch",
          description: "Ship",
          targetOn: "2026-12-01",
          rank: "a",
        })
        .orThrow(),
    ).toEqual({ id: "m" });
    expect(await tasks.pageMilestones("p").orThrow()).toEqual([
      { id: "m", name: "Launch" },
      { id: "n", name: "" },
    ]);
    expect(await tasks.pageMilestones("empty").orThrow()).toEqual([]);
    expect(await tasks.removeMilestone("m").orThrow()).toBe(true);
    expect(await tasks.acceptTask("w").orThrow()).toEqual({ id: "w" });
    expect(await tasks.declineTask("w").orThrow()).toEqual({});

    await tasks.markDuplicate({ taskId: "w", originalId: "w0" }).orThrow();
    await tasks
      .snoozeTask({ taskId: "w", until: "2026-12-01T00:00:00Z" })
      .orThrow();
    await tasks.cloneProject({ sourceId: "p" }).orThrow();
    await tasks.cloneProject({ sourceId: "p", shiftDays: 7 }).orThrow();

    await tasks
      .saveIterationCadence({ organizationId: "o", teamId: "t" })
      .orThrow();

    expect(
      t.calls.find(([fn]) => fn === "save_iteration_cadence")?.[1],
    ).toMatchObject({
      attrs: {
        weeks: null,
        cooldownDays: null,
        startWeekday: null,
        upcoming: null,
        rollover: null,
      },
    });

    await tasks
      .saveIterationCadence({
        organizationId: "o",
        teamId: "t",
        weeks: 2,
        cooldownDays: 1,
        startWeekday: 1,
        upcoming: 3,
        rollover: true,
      })
      .orThrow();

    expect(await tasks.iterationBurnup("i").orThrow()).toEqual([
      { day: "2026-11-01", scope: 3, started: 1, completed: 0 },
      { day: "2026-11-02", scope: 0, started: 0, completed: 0 },
    ]);
    expect(await tasks.iterationBurnup("empty").orThrow()).toEqual([]);
    expect(
      await tasks
        .resolveIdentifier({ organizationId: "o", identifier: "WEB-1" })
        .orThrow(),
    ).toBe("w1");
    expect(
      await tasks
        .resolveIdentifier({ organizationId: "o", identifier: "GONE" })
        .orThrow(),
    ).toBeUndefined();
  });
});

describe("iterations and projects", () => {
  it("removes an iteration and archives, restores and removes a project", async () => {
    const t = transport({
      remove_iteration: () => true,
      archive_project: (args) => args["archived"] === true,
      remove_project: () => null,
    });

    const tasks = createTasks({ transport: t });

    expect(await tasks.removeIteration("it1").orThrow()).toBe(true);
    expect(await tasks.archiveProject("p1").orThrow()).toBe(true);
    expect(await tasks.restoreProject("p1").orThrow()).toBe(false);
    expect(await tasks.removeProject("p1").orThrow()).toBe(false);
    expect(t.calls).toEqual([
      ["remove_iteration", { iteration: "it1" }],
      ["archive_project", { project: "p1", archived: true }],
      ["archive_project", { project: "p1", archived: false }],
      ["remove_project", { project: "p1" }],
    ]);
  });
});
