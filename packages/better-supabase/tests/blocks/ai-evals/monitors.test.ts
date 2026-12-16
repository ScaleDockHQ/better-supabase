import { describe, expect, it } from "vitest";

import type { AiAccessOption } from "../../../src/blocks/ai-access.ts";
import type {
  EvalJudge,
  EvalMonitorScore,
} from "../../../src/blocks/ai-evals/index.ts";
import type { BlockTransport } from "../../../src/core/block-transport.ts";

import {
  createAiEvals,
  createEvalMonitorJob,
  llmJudge,
} from "../../../src/blocks/ai-evals/index.ts";

const AT = "2026-01-01T00:00:00Z";

interface Call {
  readonly fn: string;
  readonly args: Record<string, unknown>;
}

function evalsWith(
  handlers: Record<string, (args: Record<string, unknown>) => unknown>,
  access: AiAccessOption = "trusted",
) {
  const calls: Call[] = [];

  const transport: BlockTransport = {
    call: (_schema, fn, args) => {
      calls.push({ fn, args });

      return Promise.resolve(handlers[fn]?.(args) ?? null);
    },
  };

  return {
    evals: createAiEvals({ transport, access }),
    calls,
    of: (fn: string) =>
      calls.filter((call) => call.fn === fn).map((call) => call.args),
  };
}

/** Passes an answer that says please, and fails when it is told to. */
const judge: EvalJudge = {
  judge: ({ output }) =>
    output === "down"
      ? Promise.reject(new Error("provider down"))
      : Promise.resolve({
          score: output.includes("please") ? 1 : 0,
          reason: `read "${output}"`,
        }),
};

const polite = llmJudge(judge, {
  name: "polite",
  criteria: "Polite",
  judgeModel: "acme/judge-1",
});

const monitorRow = (args: Record<string, unknown> = {}) => ({
  id: "m1",
  tenant_id: args["tenant"] ?? "org-1",
  name: args["name"] ?? "support",
  agent_id: args["agent"] ?? null,
  sample_bps: args["sample_bps"] ?? 500,
  scorers: args["scorers"] ?? [],
  alert_below_bps: args["alert_below_bps"] ?? null,
  window_size: args["window_size"] ?? 100,
  enabled: args["enabled"] ?? true,
  notified_status: "ok",
  created_at: AT,
});

const sampleRow = (runId: string, output: string, model = "acme/chat-1") => ({
  run_id: runId,
  model,
  response_id: `resp-${runId}`,
  ended_at: AT,
  input: "Where is my order?",
  output,
});

const health = (status: string, notified = "ok") => ({
  scored: 40,
  passed: 30,
  errored: 1,
  pass_rate_bps: 7500,
  status,
  notified_status: notified,
});

describe("calibrations", () => {
  it("stores the verdicts next to the labels and returns what differs", async () => {
    const { evals, of } = evalsWith({
      record_eval_calibration: ({ scorer, labels }) => ({
        id: "c1",
        tenant_id: null,
        scorer,
        items: Array.isArray(labels) ? labels.length : 0,
        agreed: 2,
        false_passes: 1,
        false_fails: 0,
        agreement_bps: 6666,
        created_at: AT,
      }),
    });

    const report = await evals.calibrations
      .measure({
        scorer: polite,
        answers: [
          { input: "q", output: "please wait", passed: true },
          { input: "q", output: "no", passed: false },
          { input: "q", output: "please go away", passed: false },
          { input: "q", output: "down", passed: true },
        ],
      })
      .orThrow();

    expect(of("record_eval_calibration")).toEqual([
      {
        scorer: {
          name: "polite",
          kind: "llm_judge",
          criteria: "Polite",
          threshold: 0.7,
          judgeModel: "acme/judge-1",
        },
        labels: [
          { expected: true, actual: true },
          { expected: false, actual: false },
          { expected: false, actual: true },
        ],
      },
    ]);
    expect(report).toMatchObject({
      calibration: { agreementBps: 6666, falsePasses: 1 },
      disagreements: [
        {
          answer: { output: "please go away" },
          score: 1,
          reason: 'read "please go away"',
        },
      ],
      errored: 1,
    });
  });

  it("stores nothing when the scorer gave no verdict", async () => {
    const { evals, calls } = evalsWith({});

    await expect(
      evals.calibrations.measure({
        scorer: polite,
        answers: [{ input: "q", output: "down", passed: true }],
      }),
    ).resolves.toMatchObject({ ok: false, error: { kind: "invalid_input" } });
    expect(calls).toEqual([]);
  });

  it("reads no calibration as undefined", async () => {
    const { evals } = evalsWith({});

    await expect(
      evals.calibrations.latest({ scorer: polite }).orThrow(),
    ).resolves.toBeUndefined();
  });
});

describe("createEvalMonitorJob", () => {
  const declared = {
    name: "support",
    organizationId: "org-1",
    sampleBps: 500,
    alertBelowBps: 8000,
    scorers: [polite],
  };

  it("scores the sample, keeps reasons out of the database and tells once", async () => {
    const { evals, of } = evalsWith({
      upsert_eval_monitor: monitorRow,
      list_eval_monitor_samples: () => [
        sampleRow("r1", "please wait"),
        sampleRow("r2", "no"),
        sampleRow("r3", "down"),
      ],
      get_eval_monitor_health: () => health("failing"),
    });

    const scored: EvalMonitorScore[] = [];
    const told: string[] = [];

    const results = await createEvalMonitorJob({
      evals,
      monitors: [declared],
      onScore: (score) => {
        scored.push(score);
      },
      onStatusChange: ({ monitor, health: now }) => {
        told.push(`${monitor.name} ${now.status} ${now.passRateBps}`);
      },
    })();

    expect(of("record_eval_monitor_score")).toEqual([
      {
        monitor: "m1",
        run: "r1",
        scores: { polite: { score: 1, passed: true } },
      },
      {
        monitor: "m1",
        run: "r2",
        scores: { polite: { score: 0, passed: false } },
      },
      {
        monitor: "m1",
        run: "r3",
        scores: { polite: { score: 0, passed: false } },
        error: "polite: The judge failed: provider down",
      },
    ]);
    expect(scored.map((entry) => entry.scores["polite"]?.reason)).toEqual([
      'read "please wait"',
      'read "no"',
      "The judge failed: provider down",
    ]);
    expect(told).toEqual(["support failing 7500"]);
    expect(of("acknowledge_eval_monitor_status")).toEqual([
      { monitor: "m1", status: "failing" },
    ]);
    expect(results).toMatchObject([{ processed: 3, health: { errored: 1 } }]);
  });

  it("records an answer the judge wrote itself as errored", async () => {
    const { evals, of } = evalsWith({
      upsert_eval_monitor: monitorRow,
      list_eval_monitor_samples: () => [
        sampleRow("r1", "please wait", "acme/judge-1"),
      ],
      get_eval_monitor_health: () => health("pending"),
    });

    await createEvalMonitorJob({ evals, monitors: [declared] })();

    expect(of("record_eval_monitor_score")).toMatchObject([
      { scores: {}, error: expect.stringContaining("the model under test") },
    ]);
    expect(of("acknowledge_eval_monitor_status")).toEqual([]);
  });

  it("does not acknowledge a change it could not report", async () => {
    const { evals, of } = evalsWith({
      upsert_eval_monitor: monitorRow,
      list_eval_monitor_samples: () => [],
      get_eval_monitor_health: () => health("ok", "failing"),
    });

    await expect(
      createEvalMonitorJob({
        evals,
        monitors: [declared],
        onStatusChange: () => Promise.reject(new Error("mail is down")),
      })(),
    ).rejects.toThrow("mail is down");
    expect(of("acknowledge_eval_monitor_status")).toEqual([]);
  });
});

describe("access", () => {
  it("keeps a caller to the monitors of their organization", async () => {
    const { evals, of } = evalsWith(
      { get_eval_monitor: () => ({ ...monitorRow(), tenant_id: "org-2" }) },
      { organizationId: "org-1", allowed: true },
    );

    await expect(
      evals.monitors.samples({ monitorId: "m1" }),
    ).resolves.toMatchObject({ ok: false, error: { kind: "not_found" } });
    await expect(
      evals.monitors.upsert({ name: "all", sampleBps: 100, scorers: [polite] }),
    ).resolves.toMatchObject({ ok: false, error: { kind: "forbidden" } });
    expect(of("list_eval_monitor_samples")).toEqual([]);
    expect(of("upsert_eval_monitor")).toEqual([]);
  });

  const answers = {
    get_eval_monitor: () => monitorRow(),
    list_eval_monitors: () => [monitorRow()],
    list_eval_monitor_samples: () => [
      { run_id: "r1", model: null, output: "Yes", ended_at: null },
    ],
    get_eval_monitor_health: () => ({
      ...health("pending"),
      pass_rate_bps: null,
    }),
    upsert_eval_monitor: (args: Record<string, unknown>) => monitorRow(args),
  };

  it("lets a caller use every method on their own monitor", async () => {
    const { evals, of } = evalsWith(answers, {
      organizationId: "org-1",
      allowed: true,
    });

    const { monitors } = evals;

    await expect(monitors.getMonitor("m1").orThrow()).resolves.toMatchObject({
      id: "m1",
      alertBelowBps: undefined,
      notifiedStatus: "ok",
    });
    await expect(
      monitors.list({ organizationId: "org-1", limit: 5 }).orThrow(),
    ).resolves.toHaveLength(1);
    await expect(
      monitors.samples({ monitorId: "m1" }).orThrow(),
    ).resolves.toEqual([
      {
        runId: "r1",
        model: "",
        responseId: undefined,
        input: undefined,
        output: "Yes",
        endedAt: undefined,
      },
    ]);
    await expect(monitors.health("m1").orThrow()).resolves.toMatchObject({
      status: "pending",
      passRateBps: undefined,
    });
    await monitors.record({ monitorId: "m1", runId: "r1" }).orThrow();
    await monitors
      .acknowledge({ monitorId: "m1", status: "failing" })
      .orThrow();
    await monitors
      .upsert({
        name: "support",
        organizationId: "org-1",
        sampleBps: 100,
        scorers: [polite],
        alertBelowBps: 8000,
      })
      .orThrow();

    expect(of("record_eval_monitor_score")).toEqual([
      expect.objectContaining({ monitor: "m1", run: "r1", scores: {} }),
    ]);
    expect(of("acknowledge_eval_monitor_status")).toEqual([
      { monitor: "m1", status: "failing" },
    ]);
    expect(of("upsert_eval_monitor")).toEqual([
      expect.objectContaining({ tenant: "org-1", alert_below_bps: 8000 }),
    ]);
  });

  it("refuses every method to a caller without the permission", async () => {
    const { evals, calls } = evalsWith(answers, {
      organizationId: "org-1",
      allowed: false,
    });

    const { calibrations, monitors } = evals;
    const own = { organizationId: "org-1" };

    const results = await Promise.all([
      monitors.getMonitor("m1"),
      monitors.list(own),
      monitors.samples({ monitorId: "m1" }),
      monitors.health("m1"),
      monitors.record({ monitorId: "m1", runId: "r1" }),
      monitors.acknowledge({ monitorId: "m1", status: "ok" }),
      monitors.upsert({ ...own, name: "a", sampleBps: 1, scorers: [polite] }),
      calibrations.latest({ ...own, scorer: polite }),
      calibrations.measure({ ...own, scorer: polite, answers: [] }),
    ]);

    expect(results.map((result) => result.error?.kind)).toEqual(
      results.map(() => "forbidden"),
    );
    expect(calls).toEqual([]);
  });
});
