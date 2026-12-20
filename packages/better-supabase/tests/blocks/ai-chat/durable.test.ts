import { describe, expect, it, vi } from "vitest";

import type { BlockTransport } from "../../../src/blocks/ai-chat/index.ts";

import {
  createAiChat,
  createHarnessSessions,
} from "../../../src/blocks/ai-chat/index.ts";

const AT = "2026-01-01T00:00:00Z";

const runRow = {
  id: "r1",
  chat_id: "c1",
  owner_id: "u1",
  assistant_message_id: "m2",
  stream_id: "s1",
  engine: "workflow",
  external_run_id: "wrun_1",
  model: "openai/gpt-5",
  status: "running",
  usage: { inputTokens: 3 },
  cost_micro_usd: "120",
  error: null,
  started_at: AT,
  ended_at: null,
};

const stepRow = {
  id: "st1",
  run_id: "r1",
  chat_id: "c1",
  step_key: "search",
  label: "Search the web",
  status: "done",
  detail: { sources: 4 },
  started_at: AT,
  ended_at: AT,
};

const approvalRow = {
  approval_id: "approval-t1",
  chat_id: "c1",
  run_id: "r1",
  message_id: "m2",
  tool: "sendEmail",
  tool_call_id: "t1",
  input: { to: "a@b.c" },
  decision: null,
  reason: null,
  signature: null,
  decided_by: null,
  decided_at: null,
  created_at: AT,
  chat_title: "Launch",
};

const sessionRow = {
  chat_id: "c1",
  harness_id: "claude-code",
  owner_id: "u1",
  resume_state: { session: "abc" },
  continue_state: null,
  sandbox_id: "sbx_1",
  status: "active",
  lock_holder: null,
  lock_expires_at: null,
  last_active_at: AT,
  created_at: AT,
  updated_at: AT,
};

const ANSWERS: Record<string, unknown> = {
  get_ai_run: runRow,
  list_ai_runs: [
    runRow,
    { ...runRow, id: "r2", status: "weird", cost_micro_usd: null },
  ],
  ai_usage_by_user: [
    {
      user_id: "u1",
      runs: 3,
      failed: 1,
      input_tokens: "120",
      output_tokens: 30,
      cache_read_tokens: 0,
      cost_micro_usd: "3500",
      last_run_at: AT,
    },
    { user_id: "u2", runs: "1", cost_micro_usd: null, last_run_at: null },
  ],
  attach_ai_run: true,
  record_ai_run_step: stepRow,
  list_ai_run_steps: [stepRow],
  list_ai_run_steps_for: [
    stepRow,
    { ...stepRow, id: "s2", run_id: "r2" },
    { ...stepRow, id: "s3", run_id: "r1", step_key: "plan" },
  ],
  list_pending_ai_tool_approvals: [approvalRow],
  get_ai_harness_session: sessionRow,
  upsert_ai_harness_session: sessionRow,
  lock_ai_harness_session: true,
  unlock_ai_harness_session: false,
};

function fake(answers: Record<string, unknown> = ANSWERS) {
  const user = vi.fn(
    async (_schema: string, fn: string, _args: Record<string, unknown>) =>
      answers[fn],
  );

  const server = vi.fn(
    async (_schema: string, fn: string, _args: Record<string, unknown>) =>
      answers[fn],
  );

  const transport: BlockTransport = { call: user };
  const service: BlockTransport = { call: server };

  return {
    user,
    server,
    runs: createAiChat({ transport, service }).runs,
    sessions: createHarnessSessions({ transport, service }),
  };
}

const lastArgs = (mock: ReturnType<typeof vi.fn>): unknown =>
  mock.mock.calls.at(-1)?.[2];

describe("ai-chat runs", () => {
  it("reads a run with its durable engine id", async () => {
    const { runs, user } = fake();
    const run = await runs.get("r1").orThrow();

    expect(run).toMatchObject({
      id: "r1",
      engine: "workflow",
      externalRunId: "wrun_1",
      status: "running",
      costMicroUsd: 120,
      usage: { inputTokens: 3 },
      endedAt: undefined,
    });
    expect(run.startedAt.toString()).toBe("2026-01-01T00:00:00Z");
    expect(user).toHaveBeenCalledWith("better_supabase", "get_ai_run", {
      run: "r1",
    });
  });

  it("lists runs and falls back on unknown states", async () => {
    const { runs, user } = fake();

    const list = await runs
      .list({ chatId: "c1", active: true, limit: 5 })
      .orThrow();

    expect(list.map((run) => run.status)).toEqual(["running", "running"]);
    expect(list[1]?.costMicroUsd).toBeUndefined();
    expect(lastArgs(user)).toEqual({ chat: "c1", active: true, size: 5 });

    await runs.list().orThrow();

    expect(lastArgs(user)).toEqual({
      chat: undefined,
      active: undefined,
      size: undefined,
    });
  });

  it("rolls usage up per user across an organization", async () => {
    const { runs, user } = fake();

    const usage = await runs
      .usageByUser({
        organizationId: "org1",
        since: Temporal.Instant.from("2026-01-01T00:00:00Z"),
        limit: 10,
      })
      .orThrow();

    expect(usage[0]).toMatchObject({
      userId: "u1",
      runs: 3,
      failed: 1,
      inputTokens: 120,
      outputTokens: 30,
      costMicroUsd: 3500,
    });
    expect(usage[0]?.lastRunAt?.toString()).toBe("2026-01-01T00:00:00Z");
    expect(usage[1]).toMatchObject({
      userId: "u2",
      runs: 1,
      failed: 0,
      costMicroUsd: 0,
      lastRunAt: undefined,
    });
    expect(lastArgs(user)).toEqual({
      tenant: "org1",
      since: "2026-01-01T00:00:00Z",
      until: undefined,
      size: 10,
    });
  });

  it("attaches the external run id on the service transport", async () => {
    const { runs, server } = fake();

    expect(
      await runs.attach({ runId: "r1", externalRunId: "wrun_1" }).orThrow(),
    ).toBe(true);
    expect(server).toHaveBeenCalledWith("better_supabase", "attach_ai_run", {
      run: "r1",
      external_run_id: "wrun_1",
    });
  });

  it("records steps by key and lists them", async () => {
    const { runs, server, user } = fake();

    const step = await runs.steps
      .record({
        runId: "r1",
        step: {
          key: "search",
          label: "Search the web",
          status: "done",
          detail: { sources: 4 },
        },
      })
      .orThrow();

    expect(step).toMatchObject({ key: "search", status: "done" });
    expect(step.endedAt?.toString()).toBe("2026-01-01T00:00:00Z");
    expect(lastArgs(server)).toEqual({
      run: "r1",
      step: {
        key: "search",
        label: "Search the web",
        status: "done",
        detail: { sources: 4 },
      },
    });

    await runs.steps.record({ runId: "r1", step: { key: "plan" } }).orThrow();

    expect(lastArgs(server)).toEqual({ run: "r1", step: { key: "plan" } });
    expect(await runs.steps.list("r1").orThrow()).toHaveLength(1);
    expect(lastArgs(user)).toEqual({ run: "r1" });
  });

  it("lists the steps of many runs in one call", async () => {
    const { runs, user } = fake();

    const steps = await runs.steps
      .listFor({ runIds: ["r1", "r2"], limit: 20 })
      .orThrow();

    expect(steps.map((step) => [step.runId, step.key])).toEqual([
      ["r1", stepRow.step_key],
      ["r2", stepRow.step_key],
      ["r1", "plan"],
    ]);
    expect(user).toHaveBeenCalledOnce();

    expect(lastArgs(user)).toEqual({ runs: ["r1", "r2"], per_run: 20 });
  });

  it("reads the approval inbox with chat titles", async () => {
    const { runs, user } = fake();
    const [approval] = await runs.pendingApprovals(10).orThrow();

    expect(approval).toMatchObject({
      approvalId: "approval-t1",
      decision: "pending",
      chatTitle: "Launch",
    });
    expect(lastArgs(user)).toEqual({ size: 10 });

    const untitled = fake({
      list_pending_ai_tool_approvals: [{ ...approvalRow, chat_title: null }],
    });

    const [row] = await untitled.runs.pendingApprovals().orThrow();

    expect(row?.chatTitle).toBe("");
  });
});

describe("createHarnessSessions", () => {
  it("loads a session or nothing", async () => {
    const { sessions, server } = fake();

    const session = await sessions
      .load({ chatId: "c1", harnessId: "claude-code" })
      .orThrow();

    expect(session).toMatchObject({
      harnessId: "claude-code",
      resumeState: { session: "abc" },
      continueState: undefined,
      sandboxId: "sbx_1",
      status: "active",
    });
    expect(lastArgs(server)).toEqual({ chat: "c1", harness: "claude-code" });

    const none = fake({ get_ai_harness_session: null });

    expect(
      await none.sessions.load({ chatId: "c1", harnessId: "x" }).orThrow(),
    ).toBeUndefined();
  });

  it("saves only the fields it is given", async () => {
    const { sessions, server } = fake();
    await sessions
      .upsert({
        chatId: "c1",
        harnessId: "claude-code",
        patch: {
          resumeState: { session: "b" },
          sandboxId: null,
          status: "idle",
        },
        holder: "turn-1",
      })
      .orThrow();

    expect(lastArgs(server)).toEqual({
      chat: "c1",
      harness: "claude-code",
      fields: {
        resume_state: { session: "b" },
        sandbox_id: null,
        status: "idle",
      },
      holder: "turn-1",
    });

    await sessions
      .upsert({
        chatId: "c1",
        harnessId: "claude-code",
        patch: { continueState: undefined },
      })
      .orThrow();

    expect(lastArgs(server)).toMatchObject({
      fields: { continue_state: null },
      holder: undefined,
    });
  });

  it("locks and unlocks by holder", async () => {
    const { sessions, server } = fake();

    expect(
      await sessions
        .lock({
          chatId: "c1",
          harnessId: "claude-code",
          holder: "turn-1",
          ttlSeconds: 60,
        })
        .orThrow(),
    ).toBe(true);
    expect(lastArgs(server)).toEqual({
      chat: "c1",
      harness: "claude-code",
      holder: "turn-1",
      ttl_seconds: 60,
    });
    expect(
      await sessions
        .unlock({ chatId: "c1", harnessId: "claude-code", holder: "turn-1" })
        .orThrow(),
    ).toBe(false);
  });
});
