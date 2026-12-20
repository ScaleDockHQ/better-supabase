import { describe, expect, it, vi } from "vitest";

import type { AiTaskOutcome } from "../../../src/blocks/ai-schedules/index.ts";
import type { BlockTransport } from "../../../src/core/block-transport.ts";

import {
  aiTaskContext,
  createAiSchedules,
} from "../../../src/blocks/ai-schedules/index.ts";
import { DbException } from "../../../src/core/errors.ts";

const AT = "2026-01-01T00:00:00Z";
const NOW = Temporal.Instant.from("2026-01-01T10:15:00Z");

const taskRow = (overrides: Record<string, unknown> = {}) => ({
  id: "t1",
  tenant_id: "o1",
  user_id: "u1",
  chat_id: null,
  agent_id: "a1",
  title: "Digest",
  prompt: "Summarize",
  cron: "0 9 * * *",
  timezone: "UTC",
  enabled: true,
  next_run_at: AT,
  last_run_at: null,
  created_at: AT,
  updated_at: AT,
  ...overrides,
});

const runRow = (overrides: Record<string, unknown> = {}) => ({
  id: "r1",
  task_id: "t1",
  tenant_id: "o1",
  user_id: "u1",
  status: "queued",
  scheduled_at: AT,
  chat_id: null,
  error: null,
  started_at: null,
  finished_at: null,
  created_at: AT,
  ...overrides,
});

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(handlers: Record<string, Handler>) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];

  const transport: BlockTransport = {
    call: (_schema, fn, args) => {
      calls.push({ fn, args });
      const handler = handlers[fn];

      if (!handler) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(handler(args));
    },
  };

  return { transport, calls };
}

describe("createAiSchedules", () => {
  it("computes the next run when the schedule changes", async () => {
    const { transport, calls } = fakeTransport({
      upsert_ai_task: () => taskRow(),
    });

    const tasks = createAiSchedules({ transport, now: () => NOW });
    await tasks.create({
      organizationId: "o1",
      task: {
        title: "Digest",
        prompt: "Summarize",
        cron: "0 9 * * *",
        timezone: "Europe/Amsterdam",
        chatId: null,
        agentId: "a1",
      },
    });

    expect(calls[0]?.args).toEqual({
      tenant: "o1",
      id: undefined,
      fields: {
        title: "Digest",
        prompt: "Summarize",
        cron: "0 9 * * *",
        timezone: "Europe/Amsterdam",
        chat_id: null,
        agent_id: "a1",
      },
      next_run_at: "2026-01-02T08:00:00Z",
    });

    await tasks.update({
      organizationId: "o1",
      taskId: "t1",
      fields: { title: "New" },
    });

    expect(calls[1]?.args["next_run_at"]).toBeUndefined();

    await tasks.update({
      organizationId: "o1",
      taskId: "t1",
      fields: { cron: "30 minutes" },
    });

    expect(calls[2]?.args["next_run_at"]).toBe("2026-01-01T10:45:00Z");

    await tasks.pause({ organizationId: "o1", taskId: "t1" });
    await tasks.resume({ organizationId: "o1", taskId: "t1" });

    expect(calls.slice(3).map(({ args }) => args["fields"])).toEqual([
      { enabled: false },
      { enabled: true },
    ]);
  });

  it("rejects bad schedules before calling the database", async () => {
    const { transport, calls } = fakeTransport({});
    const tasks = createAiSchedules({ transport, now: () => NOW });

    const bad = await tasks.create({
      organizationId: "o1",
      task: { title: "x", prompt: "y", cron: "every tuesday" },
    });

    expect(bad.ok ? undefined : bad.error.hint).toBe("AI_TASK_INVALID");

    const zoneOnly = await tasks.update({
      organizationId: "o1",
      taskId: "t1",
      fields: { timezone: "UTC" },
    });

    expect(zoneOnly.ok ? undefined : zoneOnly.error.message).toContain(
      "together",
    );
    expect(calls).toEqual([]);
  });

  it("lists tasks and runs", async () => {
    const { transport, calls } = fakeTransport({
      list_ai_tasks: () => [
        taskRow({
          last_run: runRow({ status: "completed", chat_id: "c1" }),
          enabled: false,
          created_at: new Date(AT),
        }),
      ],
      list_ai_task_runs: () => [runRow({ status: "bogus", error: "boom" })],
      delete_ai_task: () => true,
    });

    const tasks = createAiSchedules({ transport });

    const [task] = await tasks
      .list({ organizationId: "o1", all: true })
      .orThrow();

    expect(task?.lastRun).toMatchObject({ chatId: "c1", status: "completed" });
    expect(task?.enabled).toBe(false);

    const [run] = await tasks.runs({ taskId: "t1", limit: 2 }).orThrow();

    expect(run).toMatchObject({ status: "failed", error: "boom" });
    expect(await tasks.remove("t1").orThrow()).toBe(true);

    await tasks.list({ organizationId: "o1" });

    expect(calls.map(({ args }) => args)).toEqual([
      { tenant: "o1", mine: false },
      { task_id: "t1", max_rows: 2 },
      { id: "t1" },
      { tenant: "o1", mine: true },
    ]);
  });

  it("ticks, schedules and drains runs", async () => {
    const outcomes: AiTaskOutcome[] = [];

    const service = fakeTransport({
      claim_due_ai_tasks: () => ({
        runs: [runRow(), runRow({ id: "r2" }), runRow({ id: "r3" })],
        unscheduled: [
          { id: "t1", cron: "0 9 * * *", timezone: "UTC" },
          { id: "t2", cron: "nope", timezone: "UTC" },
        ],
      }),
      schedule_ai_tasks: () => 2,
      start_ai_task_run: (args) =>
        args["id"] === "r3"
          ? null
          : {
              ...runRow({ id: args["id"], status: "running" }),
              task: taskRow(),
            },
      finish_ai_task_run: () => true,
    });

    const run = vi
      .fn()
      .mockResolvedValueOnce({ chatId: "c1" })
      .mockRejectedValueOnce(new Error("model down"));

    const tasks = createAiSchedules({
      transport: fakeTransport({}).transport,
      service: service.transport,
      run,
      notify: (outcome) => outcomes.push(outcome),
      now: () => NOW,
    });

    expect(await tasks.drain({ batch: 5 }).orThrow()).toBe(2);
    expect(
      service.calls.find(({ fn }) => fn === "schedule_ai_tasks")?.args,
    ).toEqual({
      items: {
        items: [
          { id: "t1", next_run_at: "2026-01-02T09:00:00Z" },
          { id: "t2", next_run_at: "2026-01-02T10:15:00Z" },
        ],
      },
    });
    expect(
      service.calls
        .filter(({ fn }) => fn === "finish_ai_task_run")
        .map(({ args }) => args),
    ).toEqual([
      { id: "r1", succeeded: true, error: undefined, chat_id: "c1" },
      { id: "r2", succeeded: false, error: "model down", chat_id: undefined },
    ]);
    expect(outcomes.map((outcome) => outcome.ok)).toEqual([true, false]);
  });

  it("sends the notification type through the notifier after each run", async () => {
    const service = fakeTransport({
      claim_due_ai_tasks: () => ({ runs: [runRow()], unscheduled: [] }),
      start_ai_task_run: () => ({
        ...runRow({ status: "running" }),
        task: taskRow(),
      }),
      finish_ai_task_run: () => true,
    });

    const send = vi.fn();

    const tasks = createAiSchedules({
      transport: service.transport,
      run: vi.fn().mockRejectedValueOnce(new Error("model down")),
      notifier: { send },
      notification: "ai_task.finished",
      now: () => NOW,
    });

    expect(await tasks.drain({ batch: 1 }).orThrow()).toBe(1);
    expect(send).toHaveBeenCalledWith({
      type: "ai_task.finished",
      input: {
        recipients: ["u1"],
        tenant: "o1",
        key: "ai-task-run:r1",
        data: { taskId: "t1", runId: "r1", ok: false, error: "model down" },
      },
    });

    const silent = vi.fn();
    await createAiSchedules({
      transport: service.transport,
      run: vi.fn().mockResolvedValueOnce({ chatId: "c1" }),
      notifier: { send: silent },
      now: () => NOW,
    })
      .drain({ batch: 1 })
      .orThrow();

    expect(silent).not.toHaveBeenCalled();
  });

  it("skips scheduling when nothing needs it and stops on abort", async () => {
    const service = fakeTransport({
      claim_due_ai_tasks: () => ({ runs: [runRow()], unscheduled: [] }),
    });

    const tasks = createAiSchedules({ transport: service.transport });
    const controller = new AbortController();
    controller.abort();

    expect(await tasks.drain({ signal: controller.signal }).orThrow()).toBe(0);
    expect(service.calls.map(({ fn }) => fn)).toEqual(["claim_due_ai_tasks"]);
  });

  it("fails a run without a runner, and the job throws on errors", async () => {
    const service = fakeTransport({
      start_ai_task_run: (args) =>
        args["id"] === "bad"
          ? Promise.reject(new Error("db down"))
          : { ...runRow(), task: taskRow() },
      finish_ai_task_run: () => true,
    });

    const tasks = createAiSchedules({ transport: service.transport });
    const job = tasks.runJob();
    await job({ run_id: "r1" }, {} as never, new AbortController().signal);

    expect(service.calls.at(-1)?.args).toMatchObject({
      succeeded: false,
      error: "createAiSchedules has no run",
    });
    await expect(
      job({ run_id: "bad" }, {} as never, new AbortController().signal),
    ).rejects.toBeInstanceOf(DbException);
  });

  it("drains every run when one fails and reports each failure", async () => {
    const service = fakeTransport({
      claim_due_ai_tasks: () => ({
        runs: [runRow(), runRow({ id: "r2" }), runRow({ id: "r3" })],
        unscheduled: [],
      }),
      start_ai_task_run: (args) =>
        args["id"] === "r1"
          ? Promise.reject(new Error("db down"))
          : { ...runRow({ id: args["id"] }), task: taskRow() },
      finish_ai_task_run: () => true,
    });

    const result = await createAiSchedules({
      transport: service.transport,
      run: () => Promise.resolve(),
    }).drain();

    expect(
      service.calls
        .filter(({ fn }) => fn === "finish_ai_task_run")
        .map(({ args }) => args["id"]),
    ).toEqual(["r2", "r3"]);
    expect(result.ok ? undefined : result.error.details).toBe(
      "1 of 3 runs failed: r1 (db down)",
    );
  });

  it("schedules a saved task right away with a service transport", async () => {
    const user = fakeTransport({
      upsert_ai_task: () => taskRow({ next_run_at: null }),
    });

    const service = fakeTransport({ schedule_ai_tasks: () => 1 });

    const tasks = createAiSchedules({
      transport: user.transport,
      service: service.transport,
      now: () => NOW,
    });

    const task = await tasks
      .resume({ organizationId: "o1", taskId: "t1" })
      .orThrow();

    expect(task.nextRunAt?.toString()).toBe("2026-01-02T09:00:00Z");
    expect(service.calls[0]?.args).toEqual({
      items: { items: [{ id: "t1", next_run_at: "2026-01-02T09:00:00Z" }] },
    });

    const paused = fakeTransport({
      upsert_ai_task: () => taskRow({ next_run_at: null, enabled: false }),
    });

    await createAiSchedules({
      transport: paused.transport,
      service: service.transport,
    }).pause({ organizationId: "o1", taskId: "t1" });

    expect(service.calls).toHaveLength(1);
  });

  it("returns the finish error", async () => {
    const service = fakeTransport({
      start_ai_task_run: () => ({ ...runRow(), task: taskRow() }),
      finish_ai_task_run: () => Promise.reject(new Error("db down")),
    });

    const result = await createAiSchedules({
      transport: service.transport,
      run: () => Promise.resolve(),
    }).execute({ runId: "r1" });

    expect(result.ok).toBe(false);
  });
});

describe("mirrored tasks", () => {
  const ref = { organizationId: "o1", source: "eve", externalId: "eve:a" };

  it("sends the task, its source and the next run to mirror_ai_task", async () => {
    const service = fakeTransport({
      mirror_ai_task: () => taskRow({ source: "eve", external_id: "eve:a" }),
    });

    const task = await createAiSchedules({ transport: service.transport })
      .mirror({
        ...ref,
        userId: "u1",
        task: { title: "Digest", prompt: "Run", cron: "0 9 * * *" },
        nextRunAt: NOW,
      })
      .orThrow();

    expect(task).toMatchObject({ source: "eve", externalId: "eve:a" });
    expect(service.calls[0]).toEqual({
      fn: "mirror_ai_task",
      args: {
        tenant: "o1",
        user_id: "u1",
        source: "eve",
        external_id: "eve:a",
        fields: {
          title: "Digest",
          prompt: "Run",
          cron: "0 9 * * *",
          enabled: true,
        },
        next_run_at: NOW.toString(),
      },
    });
  });

  it("records a run and maps a missing task to not_found", async () => {
    const found = fakeTransport({
      record_ai_task_run: () => runRow({ status: "completed" }),
    });

    const schedules = createAiSchedules({ transport: found.transport });

    const run = await schedules
      .recordRun({ ...ref, scheduledFor: NOW, status: "completed" })
      .orThrow();

    expect(run.status).toBe("completed");

    const missing = await createAiSchedules({
      transport: fakeTransport({ record_ai_task_run: () => null }).transport,
    }).recordRun({ ...ref, scheduledFor: NOW, status: "running" });

    expect(missing.ok ? undefined : missing.error.kind).toBe("not_found");
  });

  it("removes a mirror", async () => {
    const service = fakeTransport({ delete_mirrored_ai_task: () => true });

    expect(
      await createAiSchedules({ transport: service.transport })
        .unmirror(ref)
        .orThrow(),
    ).toBe(true);
  });
});

describe("aiTaskContext", () => {
  // SAFETY: aiTaskContext reads only the ids and the delegation.
  const task = {
    id: "t1",
    organizationId: "org-1",
    userId: "u1",
  } as Parameters<typeof aiTaskContext>[0];

  it("runs a task the user scheduled as the user", () => {
    expect(aiTaskContext(task)).toEqual({
      actor: { kind: "user", id: "u1" },
      tenant: "org-1",
      claims: { sub: "u1", role: "authenticated" },
    });
  });

  it("keeps the delegation of the agent that scheduled it", () => {
    const delegation = {
      act: { sub: "agent-1", kind: "agent", tools: [] },
      scope: "tasks:read",
      bsb_permission_cap: ["tasks.read"],
    };

    expect(aiTaskContext({ ...task, delegation }).claims).toEqual({
      sub: "u1",
      role: "authenticated",
      ...delegation,
    });
  });
});
