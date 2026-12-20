import { describe, expect, it, vi } from "vitest";

import type {
  BlockTransport,
  Rule,
  RuleEmail,
  TimedRunReport,
} from "../../../src/blocks/automations/index.ts";

import {
  createActionRegistry,
  createAutomations,
  createAutomationsAdmin,
  createRuleDispatcher,
  createTimedRules,
  emailAction,
  evaluateRule,
  defineAction,
  defineRuleFields,
  timedRulesTick,
  timedValueRange,
} from "../../../src/blocks/automations/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";

const AT = Temporal.Instant.from("2026-10-14T08:00:00Z");

const rule = (patch: Partial<Rule> = {}): Rule => ({
  id: "r1",
  organizationId: "org-1",
  subjectType: "contract",
  trigger: "contract.due",
  name: "Contract ends in 14 days",
  description: undefined,
  conditions: { id: "root", type: "group", combinator: "and", rules: [] },
  fromConditions: undefined,
  timing: { field: "endDate", offset: -14, unit: "day" },
  activatedAt: Temporal.Instant.from("2026-10-13T10:00:00Z"),
  actions: [{ kind: "email", config: { toField: "owner.email" } }],
  enabled: true,
  stopProcessing: false,
  rank: "a0",
  version: 1,
  createdBy: undefined,
  updatedBy: undefined,
  createdAt: AT,
  updatedAt: AT,
  defaultKey: undefined,
  ...patch,
});

describe("timedValueRange", () => {
  it("is the run's clock and the activation, minus the offset", () => {
    const range = timedValueRange(rule(), AT, "Europe/Amsterdam");

    // The rule was turned on 22 hours ago, so the earlier bound is the activation.
    // Amsterdam leaves summer time on 25 October, so the wall clock moves an hour.
    expect(range.valueTo.toString()).toBe("2026-10-28T09:00:00Z");
    expect(range.valueFrom.toString()).toBe("2026-10-27T11:00:00Z");
  });

  it("goes back at most the catch-up window", () => {
    const range = timedValueRange(
      rule({
        activatedAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
        timing: {
          field: "endDate",
          offset: 2,
          unit: "hour",
          catchUpMinutes: 60,
        },
      }),
      AT,
      "UTC",
    );

    expect(range.valueFrom.toString()).toBe("2026-10-14T05:00:00Z");
    expect(range.valueTo.toString()).toBe("2026-10-14T06:00:00Z");
  });

  it.each([
    ["minute", "2026-10-14T07:58:00Z"],
    ["hour", "2026-10-14T06:00:00Z"],
    ["day", "2026-10-12T08:00:00Z"],
    ["week", "2026-09-30T08:00:00Z"],
    ["month", "2026-08-14T08:00:00Z"],
  ] as const)("subtracts the offset in %ss", (unit, valueTo) => {
    const range = timedValueRange(
      rule({ timing: { field: "endDate", offset: 2, unit } }),
      AT,
      "UTC",
    );

    expect(range.valueTo.toString()).toBe(valueTo);
  });

  it("refuses to run without Temporal", () => {
    const current = rule();

    vi.stubGlobal("Temporal", undefined);

    try {
      expect(() => timedValueRange(current, AT, "UTC")).toThrow(/Temporal/);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("refuses a rule without timing", () => {
    expect(() =>
      timedValueRange(rule({ timing: undefined }), AT, "UTC"),
    ).toThrow(/no timing/);
  });
});

describe("createTimedRules", () => {
  function setup(options: { failLoad?: boolean } = {}) {
    const fired: string[] = [];
    const contexts: unknown[] = [];

    const rules = {
      timedRules: () => AsyncResult.ok([rule(), rule({ id: "r2" })]),
      runTimed: ({
        ruleId,
        records,
      }: {
        ruleId: string;
        records: readonly { id: string }[];
      }) =>
        AsyncResult.ok(
          ruleId === "r1"
            ? records.map((record) => ({
                subjectId: record.id,
                occurrence: "2026-10-13T22:00:00Z",
                due: Temporal.Instant.from("2026-10-13T22:00:00Z"),
                results: {},
              }))
            : [],
        ),
    };

    const registry = createActionRegistry([
      defineAction({
        kind: "email",
        title: "Send an email",
        run: (call) => {
          contexts.push(call.context);
          fired.push(call.key);

          return ok(null);
        },
      }),
    ]);

    const timed = createTimedRules({
      rules,
      dispatcher: createRuleDispatcher({ actions: registry }),
      now: () => AT,
      timeZone: () => "Europe/Amsterdam",
      records: ({ rule: current }) => {
        if (options.failLoad === true && current.id === "r2") {
          throw new Error("table missing");
        }

        return [{ id: "c1", subject: { owner: { email: "a@example.test" } } }];
      },
    });

    return { timed, fired, contexts };
  }

  it("fires each due record's actions with a key per record and due time", async () => {
    const { timed, fired, contexts } = setup();
    const report = await timed.run().orThrow();

    expect(report).toEqual({ rules: 2, fired: 1, failed: [] });
    expect(fired).toEqual(["rule:r1:email:c1@2026-10-13T22:00:00Z"]);
    expect(contexts[0]).toMatchObject({
      organizationId: "org-1",
      subjectType: "contract",
      subjectId: "c1",
      payload: { owner: { email: "a@example.test" } },
    });
  });

  it("keeps going when one rule fails, and the tick reports it", async () => {
    const { timed } = setup({ failLoad: true });
    const report = await timed.run().orThrow();

    expect(report.fired).toBe(1);
    expect(report.failed).toEqual([{ ruleId: "r2", error: "table missing" }]);

    const tick = await timedRulesTick(timed)();

    expect(tick.ok).toBe(false);
    expect(tick.error?.message).toContain("r2: table missing");
  });
});

describe("createTimedRules edge cases", () => {
  const dispatcher = createRuleDispatcher({
    actions: createActionRegistry([]),
  });

  it("skips a rule with no records and reads the default time zone", async () => {
    const queries: { timeZone: string }[] = [];
    let ran = 0;

    const timed = createTimedRules({
      rules: {
        timedRules: () => AsyncResult.ok([rule()]),
        runTimed: () => {
          ran += 1;

          return AsyncResult.ok([]);
        },
      },
      dispatcher,
      now: () => AT,
      records: (query) => {
        queries.push(query);

        return [];
      },
    });

    expect(await timed.run().orThrow()).toEqual({
      rules: 1,
      fired: 0,
      failed: [],
    });
    expect(queries[0]?.timeZone).toBe("UTC");
    expect(ran).toBe(0);
  });

  it("reads the clock when none is given, and reports a missing Temporal per rule", async () => {
    const current = rule();

    const timed = createTimedRules({
      rules: {
        timedRules: () => AsyncResult.ok([current]),
        runTimed: () => AsyncResult.ok([]),
      },
      dispatcher,
      records: () => [],
    });

    expect((await timed.run().orThrow()).failed).toEqual([]);

    vi.stubGlobal("Temporal", undefined);

    try {
      const report = await timed.run().orThrow();

      expect(report.failed).toHaveLength(1);
      expect(report.failed[0]?.error).toContain("Temporal is not available");
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("fires a hit whose record is gone without a payload, and passes the outcomes on", async () => {
    const contexts: unknown[] = [];
    const reported: unknown[] = [];

    const timed = createTimedRules({
      rules: {
        timedRules: () => AsyncResult.ok([rule()]),
        runTimed: () =>
          AsyncResult.ok([
            {
              subjectId: "gone",
              occurrence: "2026-10-13T22:00:00Z",
              due: Temporal.Instant.from("2026-10-13T22:00:00Z"),
              results: {},
            },
          ]),
      },
      dispatcher: createRuleDispatcher({
        actions: createActionRegistry([
          defineAction({
            kind: "email",
            title: "Send an email",
            run: (call) => {
              contexts.push(call.context);

              return ok(null);
            },
          }),
        ]),
      }),
      now: () => AT,
      records: () => [{ id: "c1", subject: {} }],
      onOutcomes: (input) => reported.push(input.subjectId),
    });

    await timed.run().orThrow();

    expect(contexts[0]).not.toHaveProperty("payload");
    expect(contexts[0]).toMatchObject({ eventId: "gone@2026-10-13T22:00:00Z" });
    expect(reported).toEqual(["gone"]);
  });

  it("returns the run's own failure from the tick, and the report when no rule failed", async () => {
    const failure = err(dbError("unexpected", "no rules"));

    const tick = await timedRulesTick({
      run: () =>
        AsyncResult.from<TimedRunReport>(() => Promise.resolve(failure)),
    })();

    expect(tick).toBe(failure);

    const clean = await timedRulesTick({
      run: () => AsyncResult.ok({ rules: 1, fired: 0, failed: [] }),
    })();

    expect(clean.ok && clean.data).toEqual({ rules: 1, fired: 0, failed: [] });
  });
});

describe("emailAction", () => {
  const call = (
    config: Record<string, unknown>,
    payload: Record<string, unknown> = {},
  ) => ({
    action: { kind: "email", config },
    origin: {
      type: "automation" as const,
      id: "r1",
      name: "Renewals",
      trigger: "contract.due",
    },
    context: {
      organizationId: "org-1",
      subjectType: "contract",
      subjectId: "c1",
      payload,
    },
    key: "rule:r1:email:c1@x",
  });

  const run = async (
    config: Record<string, unknown>,
    payload: Record<string, unknown> = {},
    extra: Record<string, unknown> = {},
  ) => {
    const sent: RuleEmail[] = [];

    const action = emailAction({
      mailer: (email) => {
        sent.push(email);

        return ok(null);
      },
      templates: {
        ending: {
          subject: "{{name}} ends soon",
          text: "Hi {{owner.name}}",
          html: "<p>{{name}}</p>",
        },
      },
      render: ({ text, values, escape }) =>
        text.replaceAll(/\{\{([\w.]+)\}\}/g, (_, path: string) => {
          const value = path
            .split(".")
            .reduce<unknown>(
              (acc, key) => (acc as Record<string, unknown>)[key],
              values,
            );

          return escape === "html"
            ? String(value).replaceAll("<", "&lt;")
            : String(value);
        }),
      attachments: {
        contract: (c) => ({
          filename: `${c.context.subjectId}.pdf`,
          contentType: "application/pdf",
          content: "pdf",
        }),
      },
      ...extra,
    });

    return { result: await action.run(call(config, payload)), sent };
  };

  it("sends a templated email with an attachment to the payload's address", async () => {
    const { result, sent } = await run(
      { toField: "owner.email", template: "ending", attachments: ["contract"] },
      { name: "Acme <MSA>", owner: { email: "o@example.test", name: "Olga" } },
    );

    expect(result.ok).toBe(true);
    expect(sent).toEqual([
      {
        to: "o@example.test",
        subject: "Acme <MSA> ends soon",
        text: "Hi Olga",
        html: "<p>Acme &lt;MSA></p>",
        attachments: [
          {
            filename: "c1.pdf",
            contentType: "application/pdf",
            content: "pdf",
          },
        ],
        key: "rule:r1:email:c1@x",
        template: "ending",
      },
    ]);
  });

  it("writes the message in the rule and keys each of several recipients", async () => {
    const { sent } = await run({
      to: ["a@example.test", "b@example.test"],
      subject: "Hello",
      text: "Body",
    });

    expect(sent.map((email) => [email.to, email.key])).toEqual([
      ["a@example.test", "rule:r1:email:c1@x:a@example.test"],
      ["b@example.test", "rule:r1:email:c1@x:b@example.test"],
    ]);
  });

  it.each([
    [{ subject: "x" }, "recipient"],
    [{ to: "a@example.test" }, "config.template or config.subject"],
    [{ to: "a@example.test", template: "nope" }, 'unknown template "nope"'],
    [
      { to: "a@example.test", subject: "x", attachments: ["nope"] },
      'unknown attachment "nope"',
    ],
  ])("refuses %j", async (config, problem) => {
    const { result, sent } = await run(config);

    expect(result.ok).toBe(false);
    expect(result.error?.hint).toBe("ACTION_CONFIG_INVALID");
    expect(result.error?.message).toContain(problem);
    expect(sent).toEqual([]);
  });
});

describe("transitions and the client", () => {
  const fields = defineRuleFields("contract", {
    status: { type: "select", options: ["draft", "sent"] },
  });

  const status = (value: string) => ({
    id: "root",
    type: "group" as const,
    combinator: "and" as const,
    rules: [
      {
        id: "s",
        type: "rule" as const,
        path: ["status"],
        operator: "is",
        value,
      },
    ],
  });

  it("matches a transition only when the old record matches the from tree", () => {
    const transition = {
      conditions: status("sent"),
      fromConditions: status("draft"),
    };

    const check = (previous: unknown, subject: unknown) =>
      evaluateRule(transition, subject, fields.fields, {}, previous).matched;

    expect(check({ status: "draft" }, { status: "sent" })).toBe(true);
    expect(check({ status: "sent" }, { status: "sent" })).toBe(false);
    expect(check(undefined, { status: "sent" })).toBe(false);
    expect(check(null, { status: "sent" })).toBe(false);
  });

  it("prefixes the from results", () => {
    const evaluation = evaluateRule(
      { conditions: status("sent"), fromConditions: status("draft") },
      { status: "sent" },
      fields.fields,
      {},
      { status: "draft" },
    );

    expect(evaluation.results).toEqual({
      root: true,
      s: true,
      "from:root": true,
      "from:s": true,
    });
  });

  function fake(results: Record<string, unknown>) {
    const calls: [string, Record<string, unknown>][] = [];

    const transport: BlockTransport = {
      call(_schema, fn, args) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    };

    return { calls, transport };
  }

  it("previews, runs a timed rule and lists the timed rules through the database", async () => {
    const { calls, transport } = fake({
      preview_rule: [
        {
          subjectId: "c1",
          status: "scheduled",
          due: "2026-10-28T22:00:00Z",
          occurrence: "2026-10-28T22:00:00Z",
          results: { root: true },
        },
      ],
      run_timed_rule: [
        {
          subjectId: "c1",
          occurrence: "2026-10-28T22:00:00Z",
          due: "2026-10-28T22:00:00Z",
          results: {},
        },
      ],
      timed_rules: [],
    });

    const preview = await createAutomations({ transport })
      .preview({
        organizationId: "org-1",
        rule: { id: "r1" },
        records: [
          {
            id: "c1",
            subject: { status: "sent" },
            previous: { status: "draft" },
          },
        ],
        timeZone: "Europe/Amsterdam",
        at: AT,
      })
      .orThrow();

    expect(preview).toEqual([
      {
        subjectId: "c1",
        status: "scheduled",
        due: Temporal.Instant.from("2026-10-28T22:00:00Z"),
        occurrence: "2026-10-28T22:00:00Z",
        results: { root: true },
      },
    ]);
    expect(calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      rule: { id: "r1" },
      items: [
        {
          id: "c1",
          subject: { status: "sent" },
          previous: { status: "draft" },
        },
      ],
      time_zone: "Europe/Amsterdam",
      at: AT.toString(),
    });

    const admin = createAutomationsAdmin({ transport });

    const fired = await admin
      .runTimed({
        ruleId: "r1",
        records: [{ id: "c1", subject: { endDate: "2026-11-11" } }],
        at: AT,
      })
      .orThrow();

    expect(fired[0]?.occurrence).toBe("2026-10-28T22:00:00Z");
    expect(calls[1]).toEqual([
      "run_timed_rule",
      {
        rule: "r1",
        items: [{ id: "c1", subject: { endDate: "2026-11-11" } }],
        time_zone: "UTC",
        at: AT.toString(),
      },
    ]);

    await admin.timedRules({ organizationId: "org-1" }).orThrow();

    expect(calls[2]).toEqual(["timed_rules", { tenant: "org-1" }]);
  });
});
