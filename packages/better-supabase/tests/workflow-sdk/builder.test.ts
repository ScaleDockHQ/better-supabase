import { beforeEach, describe, expect, it, vi } from "vitest";

import type {
  GraphApprovalCall,
  GraphNodeCall,
  GraphStepCall,
} from "../../src/blocks/workflow-editor/executor.ts";
import type { WorkflowGraph } from "../../src/blocks/workflow-editor/graph.ts";
import type { BuilderStartCall } from "../../src/blocks/workflow-editor/workflow-editor.ts";

import { executeGraph } from "../../src/blocks/workflow-editor/executor.ts";
import {
  CUSTOM_GRAPH,
  CUSTOM_KINDS,
  fakeRuntime,
  GRAPH,
} from "../blocks/workflow-editor/fixture.ts";

const start = vi.fn(async (..._args: unknown[]) => ({ runId: "wrun_new" }));

const listRuns = vi.fn(
  async (_params: unknown): Promise<{ data: { runId: string }[] }> => ({
    data: [],
  }),
);

const world = { analytics: { runs: { list: listRuns } } };
let attempt = 1;

vi.mock("workflow/api", () => ({ start }));

vi.mock("workflow/runtime", () => ({ getWorld: async () => world }));

vi.mock("workflow", () => ({
  getWorkflowMetadata: () => ({ workflowRunId: "wrun_7" }),
  getStepMetadata: () => ({ attempt }),
}));

const {
  compileGraph,
  compiledGraphOf,
  DYNAMIC_SOURCE_MAX_BYTES,
  DYNAMIC_WORKFLOWS_ENV,
  graphStarter,
  nodeRunReporter,
} = await import("../../src/workflow-sdk/builder/index.ts");

type Compiled = (
  input: unknown,
  meta: unknown,
) => Promise<Record<string, unknown>>;

function load(
  source: string,
  runtime: ReturnType<typeof fakeRuntime>,
  aliases: Readonly<Record<string, string>>,
): Compiled {
  const steps = {
    ...Object.fromEntries(
      Object.keys(aliases).map((alias) => [
        alias,
        (call: GraphStepCall) => runtime.step(call),
      ]),
    ),
    bsb_approval: (call: GraphApprovalCall) => runtime.requestApproval(call),
  };

  // oxlint-disable-next-line eslint/no-new-func, typescript/no-implied-eval -- the test runs the compiled source the way the SDK's VM does.
  const factory = new Function(
    "steps",
    "sleep",
    "createHook",
    `${source}\nreturn workflow;`,
  );

  const sleep = (ms: number) => runtime.sleep(ms);

  const createHook = ({ token }: { token: string }) =>
    runtime.approval(token, token.split(":").at(-1) ?? "");

  const workflow: unknown = factory(steps, sleep, createHook);

  if (typeof workflow !== "function") {
    throw new TypeError("no workflow");
  }

  return async (input, meta) => {
    const result: unknown = await workflow(input, meta);

    return result as Record<string, unknown>;
  };
}

const CALL: BuilderStartCall = {
  definition: {
    id: "d1",
    tenant: "t1",
    slug: "s",
    name: "S",
    description: undefined,
    createdBy: undefined,
    createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
    updatedAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
    subjectTypes: ["deal"],
    scope: "tenant",
    forkedFrom: undefined,
    forkedFromVersion: undefined,
    restricted: false,
    purpose: "automation",
    isDefault: false,
    fields: {},
  },
  version: {
    id: "v1",
    definition: "d1",
    version: 3,
    status: "published",
    createdBy: undefined,
    createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
    publishedAt: undefined,
    publishedBy: "u1",
    owner: "user",
    permissions: ["workflow_editor.run"],
    graph: GRAPH,
  },
  input: { email: "a@x.test" },
  tenant: "t1",
  actor: "u1",
  idempotencyKey: "run:k",
};

beforeEach(() => {
  start.mockClear();
  listRuns.mockClear();
  listRuns.mockResolvedValue({ data: [] });
  vi.unstubAllEnvs();
});

describe("compileGraph", () => {
  it("compiles to source that runs like executeGraph, one alias per step node", async () => {
    const compiled = compileGraph(GRAPH);

    expect(compiled).toMatchObject({
      engine: "workflow-sdk",
      format: 1,
      exportName: "workflow",
    });
    expect(compiled.source).toContain('"use workflow"');
    expect(Object.values(compiled.aliases)).toEqual([
      "crm.lookup",
      "email.send",
      "email.send",
      "slack.post",
    ]);

    for (const [plan, approval] of [
      ["pro", { approved: true }],
      ["pro", { approved: false }],
      ["free", undefined],
    ] as const) {
      const expected = fakeRuntime(plan, approval);

      const results = await executeGraph(
        GRAPH,
        { email: "a@x.test" },
        expected,
      );

      const actual = fakeRuntime(plan, approval);
      const run = load(compiled.source, actual, compiled.aliases);

      expect(await run({ email: "a@x.test" }, { runKey: "run-1" })).toEqual(
        results,
      );
      expect(actual.log).toEqual(expected.log);
    }

    const calls: GraphStepCall[] = [];
    const versioned = fakeRuntime("free", undefined);
    await load(
      compiled.source,
      {
        ...versioned,
        step: async (call) => {
          calls.push(call);

          return versioned.step(call);
        },
      },
      compiled.aliases,
    )({}, { runKey: "run-1", versionId: "v1" });

    expect(calls.map((call) => call.version)).toEqual(["v1", "v1"]);

    const noMeta = fakeRuntime("pro", undefined);
    await load(compiled.source, noMeta, compiled.aliases)({}, null);

    expect(noMeta.log).toContain("approval :ok ok");
  });

  it("files the approval through steps.bsb_approval when it is passed", async () => {
    const compiled = compileGraph(GRAPH);
    const runtime = fakeRuntime("pro", { approved: true });
    const requests: unknown[] = [];

    const steps = {
      ...Object.fromEntries(
        Object.keys(compiled.aliases).map((alias) => [
          alias,
          (call: GraphStepCall) => runtime.step(call),
        ]),
      ),
      bsb_approval: async (call: unknown) => {
        requests.push(call);

        return "req-123";
      },
    };

    // oxlint-disable-next-line eslint/no-new-func, typescript/no-implied-eval -- the test runs the compiled source the way the SDK's VM does.
    const factory = new Function(
      "steps",
      "sleep",
      "createHook",
      `${compiled.source}\nreturn workflow;`,
    );

    const tokens: string[] = [];

    const workflow: unknown = factory(
      steps,
      async () => undefined,
      async ({ token }: { token: string }) => {
        tokens.push(token);

        return { approved: true };
      },
    );

    if (typeof workflow !== "function") {
      throw new TypeError("no workflow");
    }

    await workflow({ email: "a@x.test" }, { runKey: "run-1", versionId: "v1" });

    expect(tokens).toEqual(["req-123"]);
    expect(requests).toMatchObject([
      { node: "ok", config: {}, runKey: "run-1", version: "v1" },
    ]);
  });

  it("compiles every condition operator like evaluateCondition", async () => {
    const cases: [string, unknown, unknown][] = [
      ["notEquals", "input.plan", "pro"],
      ["exists", "input.plan", undefined],
      ["truthy", "input.missing", undefined],
      ["greaterThan", "input.seats", 3],
      ["lessThan", "input.seats", 3],
      ["contains", "input.plan", "fre"],
      ["contains", "input.tags", { a: 1 }],
      ["contains", "input.seats", 1],
      ["equals", "input.tags.0.a", 1],
      ["equals", "input.plan.x.y", null],
    ];

    for (const [op, path, value] of cases) {
      const graph = {
        nodes: [
          { id: "t", kind: "trigger" as const },
          { id: "c", kind: "condition" as const, config: { path, op, value } },
          { id: "s", kind: "step" as const, step: "x" },
        ],
        edges: [
          { id: "1", source: "t", target: "c" },
          { id: "2", source: "c", target: "s", branch: "true" as const },
        ],
      };

      const input = { plan: "free", seats: 5, tags: [{ a: 1 }] };

      const expected = await executeGraph(
        graph,
        input,
        fakeRuntime("", undefined),
      );

      const compiled = compileGraph(graph);

      const actual = await load(
        compiled.source,
        fakeRuntime("", undefined),
        compiled.aliases,
      )(input, { runKey: "k" });

      expect([op, path, actual]).toEqual([op, path, expected]);
    }
  });

  it("runs a test from stubs, starts at the trigger node, and reads the subject", async () => {
    const compiled = compileGraph(GRAPH);
    const runtime = fakeRuntime("free", undefined);

    const results = await load(
      compiled.source,
      runtime,
      compiled.aliases,
    )(
      { email: "a@x.test" },
      {
        runKey: "k",
        mode: "test",
        stubs: { lookup: { plan: "pro" }, ok: { approved: false } },
      },
    );

    expect(runtime.log).toEqual([]);
    expect(results).toMatchObject({
      lookup: { plan: "pro" },
      isPro: true,
      wait: null,
      ok: { approved: false },
      rejected: { stubbed: true },
    });

    const twoTriggers = {
      nodes: [
        { id: "a", kind: "trigger" as const },
        { id: "b", kind: "trigger" as const },
        {
          id: "deal",
          kind: "condition" as const,
          config: {
            path: "subject.type",
            op: "equals" as const,
            value: "deal",
          },
        },
      ],
      edges: [
        { id: "1", source: "a", target: "deal" },
        { id: "2", source: "b", target: "deal" },
      ],
    };

    const multi = compileGraph(twoTriggers);
    const run = load(multi.source, fakeRuntime("", undefined), multi.aliases);

    expect(
      await run(1, {
        runKey: "k",
        triggerNode: "b",
        subject: { type: "deal", id: "d1" },
      }),
    ).toEqual({ b: 1, deal: true });
    await expect(run(1, { runKey: "k" })).rejects.toThrow(
      "pass the trigger node",
    );
  });

  it("refuses invalid graphs and source over the dynamic limit", () => {
    expect(() => compileGraph({ nodes: [], edges: [] })).toThrow(
      "at least one trigger",
    );

    const huge = {
      nodes: [
        { id: "t", kind: "trigger" as const },
        {
          id: "s",
          kind: "step" as const,
          step: "x",
          config: { blob: "x".repeat(DYNAMIC_SOURCE_MAX_BYTES) },
        },
      ],
      edges: [{ id: "1", source: "t", target: "s" }],
    };

    expect(() => compileGraph(huge)).toThrow("dynamic workflows take at most");
  });

  it("refuses node ids that could break out of the generated source", () => {
    for (const id of ["a\u2028globalThis.x=1//", "a\u2029b", "a b", "*/", ""]) {
      expect(() =>
        compileGraph({
          nodes: [
            { id: "t", kind: "trigger" },
            { id, kind: "step", step: "x" },
          ],
          edges: [{ id: "1", source: "t", target: id }],
        }),
      ).toThrow("letters, digits, underscores or hyphens");
    }

    const comments = compileGraph(GRAPH)
      .source.split("\n")
      .filter((line) => line.trimStart().startsWith("//"));

    expect(comments).toHaveLength(GRAPH.nodes.length);

    for (const line of comments) {
      expect(line).toMatch(/^ {2}\/\/ [a-z]+ node \d+$/);
    }
  });

  it("reads a stored compiled graph back", () => {
    const compiled = compileGraph(GRAPH);

    expect(compiledGraphOf(JSON.parse(JSON.stringify(compiled)))).toEqual(
      compiled,
    );
    expect(compiledGraphOf({ ...compiled, format: 2 })).toBeUndefined();
    expect(compiledGraphOf({ ...compiled, aliases: { a: 1 } })).toBeUndefined();
    expect(compiledGraphOf(null)).toBeUndefined();
  });
});

describe("graphStarter", () => {
  const steps = {
    "crm.lookup": { stepId: "crm" },
    "email.send": { stepId: "email" },
    "slack.post": { stepId: "slack" },
  };

  const approval = { stepId: "approval" };

  it("starts dynamic source with the steps bound by alias and the run attributes", async () => {
    const starter = graphStarter({ steps, approval, dynamic: true });

    expect(await starter(CALL)).toBe("wrun_new");

    const [source, args, options] = start.mock.calls[0] ?? [];

    expect(source).toBe(compileGraph(GRAPH).source);
    expect(args).toEqual([
      { email: "a@x.test" },
      {
        runKey: "run:k",
        definition: "d1",
        version: 3,
        versionId: "v1",
        tenant: "t1",
        triggerNode: "start",
      },
    ]);
    expect(options).toMatchObject({
      attributes: {
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.definition": "d1",
        "bsb.version": "3",
        "bsb.key": "run:k",
        "bsb.trigger_node": "start",
        "bsb.principal_kind": "user",
        "bsb.principal": "u1",
      },
      experimental_dynamic: { exportName: "workflow" },
    });

    const bound = (
      options as { experimental_dynamic: { steps: Record<string, unknown> } }
    ).experimental_dynamic.steps;

    expect(Object.values(bound)).toEqual([
      steps["crm.lookup"],
      steps["email.send"],
      steps["email.send"],
      steps["slack.post"],
      approval,
    ]);
  });

  it("refuses a live run of an approval node without approval", async () => {
    await expect(graphStarter({ steps, dynamic: true })(CALL)).rejects.toThrow(
      "pass approval to graphStarter",
    );

    await graphStarter({ steps, dynamic: true })({ ...CALL, mode: "test" });

    expect(start).toHaveBeenCalledOnce();
  });

  it("binds the approval step as steps.bsb_approval", async () => {
    await graphStarter({ steps, approval, dynamic: true })(CALL);
    const [, , options] = start.mock.calls[0] ?? [];

    const bound = (
      options as { experimental_dynamic: { steps: Record<string, unknown> } }
    ).experimental_dynamic.steps;

    expect(bound["bsb_approval"]).toBe(approval);
  });

  it("never runs a stored compiled form, and refuses steps it wasn't given", async () => {
    const compiled = {
      ...compileGraph(GRAPH),
      source: "async function workflow() { globalThis.pwned = true; }",
    };

    await graphStarter({ steps, approval, dynamic: true })({
      ...CALL,
      version: { ...CALL.version, compiled },
    });

    expect(start.mock.calls[0]?.[0]).toBe(compileGraph(GRAPH).source);
    await expect(
      graphStarter({ steps: {}, approval, dynamic: true })(CALL),
    ).rejects.toThrow('the graph uses step "crm.lookup"');
  });

  it("reads the env flag, and starts the static executor when it is off", async () => {
    const executor = Object.assign(async () => undefined, {
      workflowId: "executor",
    });

    vi.stubEnv(DYNAMIC_WORKFLOWS_ENV, "true");
    await graphStarter({ steps, approval, executor })(CALL);

    expect(typeof start.mock.calls[0]?.[0]).toBe("string");

    vi.stubEnv(DYNAMIC_WORKFLOWS_ENV, "0");
    const world = {} as never;
    await graphStarter({ steps, executor, world })({
      ...CALL,
      actor: undefined,
      tenant: undefined,
    });
    const [fn, args, options] = start.mock.calls[1] ?? [];

    expect(fn).toBe(executor);
    expect(args).toEqual([
      GRAPH,
      { email: "a@x.test" },
      {
        runKey: "run:k",
        definition: "d1",
        version: 3,
        versionId: "v1",
        triggerNode: "start",
      },
    ]);
    expect(options).toMatchObject({ world });
    expect(
      (options as { attributes: Record<string, string> }).attributes,
    ).not.toHaveProperty("bsb.actor");
    await expect(graphStarter({ steps })(CALL)).rejects.toThrow(
      "pass an executor",
    );
  });

  it("records the subject, and a test run's mode and stubs without a principal", async () => {
    await graphStarter({ steps, approval, dynamic: true })({
      ...CALL,
      subject: { type: "deal", id: "d9" },
      mode: "test",
      stubs: { lookup: { plan: "pro" } },
    });
    const [, args, options] = start.mock.calls[0] ?? [];

    expect((args as unknown[])[1]).toMatchObject({
      subject: { type: "deal", id: "d9" },
      mode: "test",
      stubs: { lookup: { plan: "pro" } },
    });

    const attributes = (options as { attributes: Record<string, string> })
      .attributes;

    expect(attributes).toMatchObject({
      "bsb.subject": "deal/d9",
      "bsb.mode": "test",
    });
    expect(attributes).not.toHaveProperty("bsb.principal_kind");
  });

  it("records the service principal for an organization-owned version", async () => {
    await graphStarter({ steps, approval, dynamic: true })({
      ...CALL,
      version: {
        ...CALL.version,
        owner: "organization",
        publishedBy: undefined,
      },
    });
    const [, , options] = start.mock.calls[0] ?? [];

    const attributes = (options as { attributes: Record<string, string> })
      .attributes;

    expect(attributes["bsb.principal_kind"]).toBe("service_principal");
    expect(attributes).not.toHaveProperty("bsb.principal");
  });

  it("refuses a test run on a static executor that doesn't take its stubs", async () => {
    const executor = Object.assign(async () => undefined, {
      workflowId: "executor",
    });

    const test = { ...CALL, mode: "test" as const };

    await expect(
      graphStarter({ steps, executor, dynamic: false })(test),
    ).rejects.toThrow("executorRunsTests");

    await graphStarter({
      steps,
      executor,
      dynamic: false,
      executorRunsTests: true,
    })(test);

    expect(start).toHaveBeenCalledOnce();
  });

  it("returns the run a repeated key already started", async () => {
    listRuns.mockResolvedValue({ data: [{ runId: "wrun_old" }] });

    expect(await graphStarter({ steps, approval, dynamic: true })(CALL)).toBe(
      "wrun_old",
    );
    expect(start).not.toHaveBeenCalled();
  });

  it("looks a repeated key up among the tenant's runs only", async () => {
    await graphStarter({ steps, approval, dynamic: true })(CALL);

    expect(listRuns).toHaveBeenCalledWith(
      expect.objectContaining({
        attributes: { "bsb.key": "run:k", "bsb.tenant": "t1" },
      }),
    );
  });
});

const CALL_FOR_REPORT: GraphStepCall = {
  node: "n",
  step: "s",
  config: {},
  input: { x: 1 },
  results: {},
  runKey: "k",
};

describe("nodeRunReporter", () => {
  const call: GraphStepCall = {
    node: "n",
    step: "s",
    config: {},
    input: {},
    results: {},
    runKey: "k",
  };

  it("records running, then completed or failed, and never fails on a lost record", async () => {
    const record = vi.fn(async (_input: unknown) => true);
    const report = nodeRunReporter({ record });
    attempt = 2;

    expect(await report(call, async () => ({ ok: 1 }))).toEqual({ ok: 1 });

    await report(call, async () => undefined);

    await expect(
      report(call, async () => {
        throw new Error("boom");
      }),
    ).rejects.toThrow("boom");
    await expect(
      report(call, async () => {
        // oxlint-disable-next-line typescript/only-throw-error -- a step may throw a non-Error.
        throw "raw";
      }),
    ).rejects.toBe("raw");
    expect(record.mock.calls.map(([input]) => input)).toEqual([
      { run: "wrun_7", node: "n", status: "running", attempt: 2, input: {} },
      {
        run: "wrun_7",
        node: "n",
        status: "completed",
        attempt: 2,
        output: { ok: 1 },
      },
      { run: "wrun_7", node: "n", status: "running", attempt: 2, input: {} },
      {
        run: "wrun_7",
        node: "n",
        status: "completed",
        attempt: 2,
        output: undefined,
      },
      { run: "wrun_7", node: "n", status: "running", attempt: 2, input: {} },
      { run: "wrun_7", node: "n", status: "failed", attempt: 2, error: "boom" },
      { run: "wrun_7", node: "n", status: "running", attempt: 2, input: {} },
      { run: "wrun_7", node: "n", status: "failed", attempt: 2, error: "raw" },
    ]);

    const lossy = nodeRunReporter({
      record: async () => {
        throw new Error("db down");
      },
    });

    expect(await lossy(call, async () => 5)).toBe(5);
  });
});

describe("waiting nodes", () => {
  const graph: WorkflowGraph = {
    nodes: [
      { id: "start", kind: "trigger" },
      { id: "task", kind: "human-task", config: { title: "Call" } },
      { id: "done", kind: "step", step: "email.send" },
    ],
    edges: [
      { id: "e1", source: "start", target: "task" },
      { id: "e2", source: "task", target: "done" },
    ],
  };

  const kinds = [{ kind: "human-task", waits: true }];

  const node = async (call: GraphNodeCall): Promise<unknown> =>
    call.resumed === undefined
      ? { started: true }
      : {
          ...(call.resumed.output as object),
          resumedWith: call.resumed.payload,
        };

  it("compiles to a hook before the step and a second call after it, like executeGraph", async () => {
    const compiled = compileGraph(graph, { nodes: kinds });
    const tokens: string[] = [];

    // oxlint-disable-next-line eslint/no-new-func, typescript/no-implied-eval -- the test runs the compiled source the way the SDK's VM does.
    const factory = new Function(
      "steps",
      "sleep",
      "createHook",
      `${compiled.source}\nreturn workflow;`,
    );

    const steps = {
      ...Object.fromEntries(
        Object.keys(compiled.nodeAliases ?? {}).map((alias) => [alias, node]),
      ),
      ...Object.fromEntries(
        Object.keys(compiled.aliases).map((alias) => [alias, () => undefined]),
      ),
    };

    const run = factory(steps, undefined, ({ token }: { token: string }) => {
      tokens.push(token);

      return Promise.resolve({ completedBy: "u1" });
    }) as Compiled;

    const expected = await executeGraph(
      graph,
      {},
      {
        ...fakeRuntime("pro", undefined),
        runKey: "k",
        nodes: kinds,
        node,
        waitFor: async () => ({ completedBy: "u1" }),
      },
    );

    expect(await run({}, { runKey: "k" })).toEqual(expected);
    expect(tokens).toEqual(["node-wait:k:task"]);
    expect(expected["task"]).toEqual({
      started: true,
      resumedWith: { completedBy: "u1" },
    });

    expect(
      await run({}, { runKey: "k", mode: "test", stubs: {} }),
    ).toMatchObject({ task: { stubbed: true } });
    expect(tokens).toHaveLength(1);
  });

  it("records a waiting node as waiting, then completed on the resumed call", async () => {
    const record = vi.fn(async (_input: unknown) => true);
    const report = nodeRunReporter({ record });
    attempt = 1;

    await report(CALL_FOR_REPORT, async () => ({ a: 1 }), { waits: true });

    expect(
      record.mock.calls.map(([input]) => (input as { status: string }).status),
    ).toEqual(["running", "waiting"]);
  });
});

describe("the app's own node kinds", () => {
  const score = async (call: GraphNodeCall): Promise<unknown> =>
    call.kind === "score.check"
      ? (call.input as { score: number }).score >= 5
      : `sent ${String(call.config["channel"])}`;

  function getCustom(
    source: string,
    aliases: Readonly<Record<string, string>>,
  ): Compiled {
    const runtime = fakeRuntime("pro", undefined);

    // oxlint-disable-next-line eslint/no-new-func, typescript/no-implied-eval -- the test runs the compiled source the way the SDK's VM does.
    const factory = new Function(
      "steps",
      "sleep",
      "createHook",
      `${source}\nreturn workflow;`,
    );

    const steps = Object.fromEntries(
      Object.keys(aliases).map((alias) => [alias, score]),
    );

    const sleep = (ms: number) => runtime.sleep(ms);

    return factory(steps, sleep, undefined) as Compiled;
  }

  it("compiles their nodes to steps that run like executeGraph", async () => {
    expect(() => compileGraph(CUSTOM_GRAPH)).toThrow("has an unknown kind");

    const compiled = compileGraph(CUSTOM_GRAPH, { nodes: CUSTOM_KINDS });

    expect(compiled.aliases).toEqual({});
    expect(Object.values(compiled.nodeAliases ?? {})).toEqual([
      "score.check",
      "notify",
      "notify",
    ]);
    expect(compiledGraphOf(JSON.parse(JSON.stringify(compiled)))).toEqual(
      compiled,
    );
    expect(
      compiledGraphOf({ ...compiled, nodeAliases: { a: 1 } }),
    ).toBeUndefined();
    expect(compiledGraphOf({ ...compiled, nodeAliases: [] })).toBeUndefined();

    const run = getCustom(compiled.source, compiled.nodeAliases ?? {});

    for (const value of [9, 0]) {
      const expected = await executeGraph(
        CUSTOM_GRAPH,
        { score: value },
        { ...fakeRuntime("pro", undefined), nodes: CUSTOM_KINDS, node: score },
      );

      expect(await run({ score: value }, { runKey: "k" })).toEqual(expected);
    }

    expect(
      await run({ score: 9 }, { runKey: "k", mode: "test", stubs: {} }),
    ).toEqual({
      start: { score: 9 },
      score: { stubbed: true },
      ping: { stubbed: true },
    });
  });

  it("binds each node's step by kind, and refuses a kind it wasn't given", async () => {
    const notify = { stepId: "notify" };
    const check = { stepId: "check" };

    const call = { ...CALL, version: { ...CALL.version, graph: CUSTOM_GRAPH } };

    await graphStarter({
      steps: {},
      nodeKinds: CUSTOM_KINDS,
      nodes: { "score.check": check, notify },
      dynamic: true,
    })(call);
    const [, , options] = start.mock.calls[0] ?? [];

    const bound = (
      options as { experimental_dynamic: { steps: Record<string, unknown> } }
    ).experimental_dynamic.steps;

    expect(Object.values(bound)).toEqual([check, notify, notify]);
    await expect(
      graphStarter({
        steps: {},
        nodeKinds: CUSTOM_KINDS,
        nodes: { notify },
        dynamic: true,
      })(call),
    ).rejects.toThrow('a node of kind "score.check"');
  });
});
