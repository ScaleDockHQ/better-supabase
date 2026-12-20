import { describe, expect, it } from "vitest";

import {
  billableTimeBlock,
  billableTimeBinding,
  createBillableTime,
  timeInvoiceSectionInputSchema,
  timeRateInputSchema,
  timeRateSectionInputSchema,
} from "../../../src/blocks/billable-time/index.ts";
import { money } from "../../../src/commerce/money.ts";

const AT = "2026-10-22T10:00:00Z";
const CUSTOMER = { type: "customer", id: "c1" };

const RATE = {
  id: "r1",
  organizationId: "org-1",
  userId: "u1",
  subjectType: "customer",
  subjectId: "c1",
  rate: "12000",
  currency: "EUR",
  effectiveFrom: "2026-09-01",
  createdBy: "u0",
  createdAt: AT,
};

const ORG_RATE = {
  ...RATE,
  id: "r2",
  userId: null,
  subjectType: null,
  subjectId: null,
  createdBy: null,
};

const PREVIEW = {
  lines: [
    {
      description: "Time on customer c1",
      quantity: 2,
      unitAmount: "12000",
      currency: "EUR",
      amount: "24000",
      entryIds: ["e1"],
      subjectType: "customer",
      subjectId: "c1",
      userId: null,
    },
    {
      description: "Time",
      quantity: 1.5,
      unitAmount: "15000",
      currency: "EUR",
      amount: "22500",
      entryIds: ["e2"],
      subjectType: null,
      subjectId: null,
      userId: "u2",
    },
  ],
  totals: [{ amount: "46500", currency: "EUR" }],
  unrated: ["e9"],
};

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

const validate = (
  schema: { "~standard": { validate: (value: unknown) => unknown } },
  value: unknown,
) => schema["~standard"].validate(value) as { issues?: unknown[] };

describe("createBillableTime", () => {
  it("logs a work order's time and bills it with its parts", async () => {
    const fake = fakeTransport({
      time_from_work_order: {
        workOrderId: "w1",
        entryIds: ["e1", "e2"],
        created: true,
      },
      invoice_from_work_order: { id: "i1", total: "37000", currency: "EUR" },
    });

    const time = createBillableTime({ transport: fake.transport });

    expect(await time.logWorkOrder("w1").orThrow()).toEqual({
      workOrderId: "w1",
      entryIds: ["e1", "e2"],
      created: true,
    });
    expect(
      await time
        .invoiceWorkOrder({
          workOrderId: "w1",
          partAmounts: { p1: money(25_000n, "EUR") },
          company: CUSTOMER,
          termsDays: 14,
        })
        .orThrow(),
    ).toEqual({ invoiceId: "i1", total: money(37_000n, "EUR") });

    await time.invoiceWorkOrder({ workOrderId: "w1" }).orThrow();

    expect(fake.calls).toEqual([
      ["time_from_work_order", { work_order_id: "w1" }],
      [
        "invoice_from_work_order",
        {
          work_order_id: "w1",
          attrs: {
            company: CUSTOMER,
            termsDays: 14,
            partAmounts: { p1: "25000" },
          },
        },
      ],
      [
        "invoice_from_work_order",
        { work_order_id: "w1", attrs: { partAmounts: {} } },
      ],
    ]);
  });

  it("sets a member's rate on a record in minor units", async () => {
    const fake = fakeTransport({ set_time_rate: RATE });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const rate = await time
      .setRate({
        rate: money(12_000n, "EUR"),
        userId: "u1",
        subject: CUSTOMER,
        effectiveFrom: Temporal.PlainDate.from("2026-09-01"),
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "set_time_rate",
        {
          tenant: "org-1",
          rate: "12000",
          currency: "EUR",
          user_id: "u1",
          subject_type: "customer",
          subject_id: "c1",
          effective_from: "2026-09-01",
          cost_amount: null,
        },
      ],
    ]);
    expect(rate).toMatchObject({
      id: "r1",
      userId: "u1",
      subject: CUSTOMER,
      rate: money(12_000n, "EUR"),
      createdBy: "u0",
    });
    expect(rate.effectiveFrom.toString()).toBe("2026-09-01");
  });

  it("leaves out what an organization rate doesn't have", async () => {
    const fake = fakeTransport({
      delete_time_rate: ORG_RATE,
      page_time_rates: { items: [ORG_RATE] },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const rate = await time.deleteRate("r2").orThrow();
    const listed = await time.ratePage({ limit: 10 }).orThrow();

    expect(Object.keys(rate).toSorted()).toEqual([
      "createdAt",
      "effectiveFrom",
      "id",
      "organizationId",
      "rate",
    ]);
    expect(listed.items).toHaveLength(1);
    expect(fake.calls).toEqual([
      ["delete_time_rate", { rate_id: "r2" }],
      [
        "page_time_rates",
        { tenant: "org-1", filters: { limit: 10, paged: true } },
      ],
    ]);
  });

  it("looks up the rate that applies, or null", async () => {
    const fake = fakeTransport({ time_rate: null });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect(
      await time
        .rateFor({
          userId: "u1",
          subject: CUSTOMER,
          on: Temporal.PlainDate.from("2026-10-05"),
        })
        .orThrow(),
    ).toBeNull();
    expect(await time.rateFor().orThrow()).toBeNull();
    expect(fake.calls).toEqual([
      [
        "time_rate",
        {
          tenant: "org-1",
          user_id: "u1",
          subject_type: "customer",
          subject_id: "c1",
          on_day: "2026-10-05",
        },
      ],
      [
        "time_rate",
        {
          tenant: "org-1",
          user_id: null,
          subject_type: null,
          subject_id: null,
          on_day: null,
        },
      ],
    ]);
  });

  it("values the unbilled time as work in progress", async () => {
    const fake = fakeTransport({
      wip_valuation: {
        asOf: "2026-10-31",
        hours: 12.5,
        uncostedHours: 2,
        unratedHours: 0,
        totals: [{ currency: "EUR", cost: "50000", billable: "90000" }],
      },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const today = await time.wipValuation().orThrow();

    await time.wipValuation(Temporal.PlainDate.from("2026-10-31")).orThrow();

    expect(fake.calls).toEqual([
      ["wip_valuation", { tenant: "org-1", as_of: null }],
      ["wip_valuation", { tenant: "org-1", as_of: "2026-10-31" }],
    ]);
    expect(today.asOf.toString()).toBe("2026-10-31");
    expect(today.totals).toEqual([
      { currency: "EUR", cost: 50_000n, billable: 90_000n },
    ]);
  });

  it("previews unbilled time with a scope that leaves out absent fields", async () => {
    const fake = fakeTransport({ unbilled_time: PREVIEW });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const preview = await time
      .unbilled({
        subject: CUSTOMER,
        starts: Temporal.Instant.from("2026-10-01T00:00:00Z"),
        groupBy: "member",
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "unbilled_time",
        {
          tenant: "org-1",
          scope: { subject: CUSTOMER, starts: "2026-10-01T00:00:00Z" },
          group_by: "member",
        },
      ],
    ]);
    expect(preview.totals).toEqual([money(46_500n, "EUR")]);
    expect(preview.unrated).toEqual(["e9"]);
    expect(preview.lines[0]).toEqual({
      description: "Time on customer c1",
      quantity: "2",
      unitAmount: money(12_000n, "EUR"),
      amount: money(24_000n, "EUR"),
      entryIds: ["e1"],
      subject: CUSTOMER,
    });
    expect(preview.lines[1]).toMatchObject({ userId: "u2", quantity: "1.5" });
    expect(preview.lines[1]).not.toHaveProperty("subject");
  });

  it("bills time on a draft invoice", async () => {
    const fake = fakeTransport({
      invoice_from_time: {
        invoiceId: "i1",
        currency: "EUR",
        total: "46500",
        entryIds: ["e1", "e2"],
      },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const invoice = await time
      .invoice({
        title: "October",
        company: { type: "companies", id: "co1" },
        termsDays: 14,
        entryIds: ["e1", "e2"],
        ends: Temporal.Instant.from("2026-11-01T00:00:00Z"),
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "invoice_from_time",
        {
          tenant: "org-1",
          attrs: {
            title: "October",
            company: { type: "companies", id: "co1" },
            termsDays: 14,
          },
          scope: { entryIds: ["e1", "e2"], ends: "2026-11-01T00:00:00Z" },
          group_by: "subject",
        },
      ],
    ]);
    expect(invoice).toEqual({
      invoiceId: "i1",
      total: money(46_500n, "EUR"),
      entryIds: ["e1", "e2"],
    });
  });

  it("lists the entries an invoice billed", async () => {
    const fake = fakeTransport({
      list_invoiced_time: [
        {
          entryId: "e1",
          invoiceId: "i1",
          userId: "u1",
          subjectType: "customer",
          subjectId: "c1",
          startedAt: AT,
          seconds: 7200,
          rate: "12000",
          currency: "EUR",
          createdAt: AT,
        },
      ],
    });

    const time = createBillableTime({ transport: fake.transport });

    const [entry] = await time.invoicedEntries({ invoiceId: "i1" }).orThrow();

    expect(entry).toMatchObject({
      entryId: "e1",
      seconds: 7200,
      subject: CUSTOMER,
      rate: money(12_000n, "EUR"),
    });
    expect(fake.calls).toEqual([
      ["list_invoiced_time", { invoice: "i1", page_size: null }],
    ]);
  });

  it("rejects malformed rows", async () => {
    const time = createBillableTime({
      transport: fakeTransport({
        list_invoiced_time: [{ entryId: "e1", seconds: 1.5 }],
        invoice_from_time: { invoiceId: "i1", total: "1", currency: "EUR" },
      }).transport,
      tenant: "org-1",
    });

    expect((await time.invoicedEntries({ invoiceId: "i1" })).ok).toBe(false);
    expect((await time.invoice()).ok).toBe(false);
  });

  it("fails without a tenant", async () => {
    const time = createBillableTime({ transport: fakeTransport({}).transport });

    expect((await time.unbilled()).ok).toBe(false);
  });
});

describe("billable-time block", () => {
  it("loads a record's unbilled time and bills it through the section", async () => {
    const fake = fakeTransport({
      unbilled_time: PREVIEW,
      set_time_rate: RATE,
      invoice_from_time: {
        invoiceId: "i1",
        currency: "EUR",
        total: "1",
        entryIds: [],
      },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    await billableTimeBinding.get(time, CUSTOMER, undefined);
    await billableTimeBinding.writes.setRate.run(time, CUSTOMER, {
      rate: money(1n, "EUR"),
    });
    await billableTimeBinding.writes.invoice.run(time, CUSTOMER, {
      title: "October",
    });

    expect(
      fake.calls.map(([fn, args]) => [
        fn,
        args["subject_id"] ??
          (args["scope"] as { subject?: { id: string } }).subject?.id,
      ]),
    ).toEqual([
      ["unbilled_time", "c1"],
      ["set_time_rate", "c1"],
      ["invoice_from_time", "c1"],
    ]);
    expect(billableTimeBlock.name).toBe("billable-time");
  });

  it("validates the inputs", () => {
    expect(
      validate(timeRateInputSchema, { rate: { amount: 100n, currency: "EUR" } })
        .issues,
    ).toBeUndefined();
    expect(validate(timeRateInputSchema, {}).issues).toBeDefined();
    expect(
      validate(timeRateSectionInputSchema, { rate: "100" }).issues,
    ).toBeDefined();
    expect(
      validate(timeInvoiceSectionInputSchema, { groupBy: "week" }).issues,
    ).toBeDefined();
  });
});

describe("project costing", () => {
  const COSTS = {
    projectId: "p1",
    organizationId: "org-1",
    hours: 5,
    uncostedHours: 0.5,
    budgetAmount: "50000",
    budgetCurrency: "EUR",
    budgetHours: 10,
    totals: [
      {
        currency: "EUR",
        timeCost: "30000",
        billed: "50000",
        expenses: "4000",
        income: "0",
        margin: "16000",
      },
      {
        currency: "USD",
        timeCost: "0",
        billed: "1000",
        expenses: "0",
        income: "0",
        margin: "1000",
      },
    ],
  };

  it("reads a project with no time, no totals and no budget", async () => {
    const fake = fakeTransport({
      project_costs: { projectId: "p1", organizationId: "org-1" },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const costs = await time.projectCosts("p1").orThrow();

    expect(costs).toEqual({
      projectId: "p1",
      organizationId: "org-1",
      hours: 0,
      uncostedHours: 0,
      totals: [],
      budgetUsed: {},
    });
  });

  it("counts no spend when the budget's currency has no totals", async () => {
    const fake = fakeTransport({
      project_costs: { ...COSTS, totals: [COSTS.totals[1]] },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const costs = await time.projectCosts("p1").orThrow();

    expect(costs.budgetUsed).toEqual({ hoursBps: 5000, amountBps: 0 });
  });

  it("sends a rate's cost and reads it back", async () => {
    const fake = fakeTransport({
      set_time_rate: { ...ORG_RATE, cost: "6000" },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const rate = await time
      .setRate({ rate: money(10_000n, "EUR"), cost: money(6000n, "EUR") })
      .orThrow();

    expect(fake.calls[0]?.[1]).toMatchObject({ cost_amount: "6000" });
    expect(rate.cost).toEqual(money(6000n, "EUR"));
  });

  it("refuses a cost in another currency than the rate", async () => {
    const fake = fakeTransport({});
    const time = createBillableTime({ transport: fake.transport });

    const result = await time.setRate({
      rate: money(10_000n, "EUR"),
      cost: money(6000n, "USD"),
    });

    expect(result.ok ? undefined : result.error.hint).toBe("CURRENCY_MISMATCH");
    expect(fake.calls).toEqual([]);
  });

  it("reads a project's totals per currency and works out the budget use", async () => {
    const fake = fakeTransport({ project_costs: COSTS });
    const time = createBillableTime({ transport: fake.transport });

    const costs = await time.projectCosts("p1").orThrow();

    expect(fake.calls).toEqual([["project_costs", { project_id: "p1" }]]);
    expect(costs).toMatchObject({
      projectId: "p1",
      hours: 5,
      uncostedHours: 0.5,
      budget: money(50_000n, "EUR"),
      budgetHours: 10,
      budgetUsed: { hoursBps: 5000, amountBps: 6800 },
    });
    expect(costs.totals[0]?.margin).toEqual(money(16_000n, "EUR"));
    expect(costs.totals[1]?.billed).toEqual(money(1000n, "USD"));
  });

  it("leaves the budget use out without a budget", async () => {
    const fake = fakeTransport({
      project_costs: {
        projectId: "p1",
        organizationId: "org-1",
        hours: 0,
        uncostedHours: 0,
        budgetAmount: null,
        budgetCurrency: null,
        budgetHours: null,
        totals: [],
      },
    });

    const time = createBillableTime({ transport: fake.transport });

    const costs = await time.projectCosts("p1").orThrow();

    expect(costs).toEqual({
      projectId: "p1",
      organizationId: "org-1",
      hours: 0,
      uncostedHours: 0,
      totals: [],
      budgetUsed: {},
    });
  });

  it("counts no spend when no total is in the budget's currency", async () => {
    const fake = fakeTransport({
      project_costs: { ...COSTS, budgetHours: 0, totals: [COSTS.totals[1]] },
    });

    const time = createBillableTime({ transport: fake.transport });

    expect((await time.projectCosts("p1").orThrow()).budgetUsed).toEqual({
      amountBps: 0,
    });
  });
});

describe("billable-time pages", () => {
  it("maps the rows of the rate page and get", async () => {
    const fake = fakeTransport({
      page_time_rates: { items: [ORG_RATE], hasMore: false, nextCursor: null },
      get_time_rate: ORG_RATE,
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const page = await time.ratePage().orThrow();
    const one = await time.getRate(ORG_RATE.id).orThrow();

    expect(page.items.map((row) => row.id)).toEqual([ORG_RATE.id]);
    expect(one.id).toBe(ORG_RATE.id);
  });
});

const RULE = {
  id: "rule-1",
  organizationId: "org-1",
  name: "Kick-off fee",
  kind: "fixed_fee",
  trigger: "date",
  active: true,
  createdAt: AT,
  subjectType: "project",
  subjectId: "p1",
  refType: null,
  refId: null,
  dueOn: "2026-11-01",
  recurrence: "monthly",
  thresholdBps: null,
  amount: "50000",
  currency: "EUR",
  markupBps: null,
  description: "Monthly retainer",
};

const PASS_THROUGH_RULE = {
  id: "rule-2",
  organizationId: "org-1",
  name: "Expenses",
  kind: "expense",
  trigger: "source",
  active: false,
  createdAt: AT,
  subjectType: null,
  subjectId: null,
  refType: "milestone",
  refId: "m1",
  dueOn: null,
  recurrence: null,
  thresholdBps: 2500,
  amount: "100",
  currency: null,
  markupBps: 1500,
  description: null,
};

const CHARGE = {
  id: "ch-1",
  organizationId: "org-1",
  ruleId: "rule-2",
  kind: "expense",
  triggerKey: "expense:x1",
  amount: "11500",
  currency: "EUR",
  description: "Train ticket",
  status: "pending",
  createdAt: AT,
  subjectType: "project",
  subjectId: "p1",
  sourceType: "expense",
  sourceId: "x1",
  cost: "10000",
  invoiceId: null,
};

const FIXED_CHARGE = {
  ...CHARGE,
  id: "ch-2",
  ruleId: "rule-1",
  kind: "fixed_fee",
  triggerKey: "date:2026-11-01",
  amount: "50000",
  status: "invoiced",
  subjectType: null,
  subjectId: null,
  sourceType: null,
  sourceId: null,
  cost: null,
  invoiceId: "inv-1",
};

describe("charge rules and charges", () => {
  it("saves a rule with every field and reads it back", async () => {
    const fake = fakeTransport({ save_charge_rule: RULE });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const rule = await time
      .saveChargeRule({
        input: {
          name: "Kick-off fee",
          kind: "fixed_fee",
          trigger: "date",
          subject: { type: "project", id: "p1" },
          ref: { type: "milestone", id: "m1" },
          dueOn: Temporal.PlainDate.from("2026-11-01"),
          recurrence: "monthly",
          thresholdBps: 2500,
          amount: money(50_000n, "EUR"),
          markupBps: 0,
          description: "Monthly retainer",
          active: true,
        },
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "save_charge_rule",
        {
          tenant: "org-1",
          rule_id: null,
          attrs: {
            name: "Kick-off fee",
            kind: "fixed_fee",
            trigger: "date",
            subjectType: "project",
            subjectId: "p1",
            refType: "milestone",
            refId: "m1",
            dueOn: "2026-11-01",
            recurrence: "monthly",
            thresholdBps: 2500,
            amount: "50000",
            currency: "EUR",
            markupBps: 0,
            description: "Monthly retainer",
            active: true,
          },
        },
      ],
    ]);
    expect(rule).toMatchObject({
      id: "rule-1",
      kind: "fixed_fee",
      trigger: "date",
      active: true,
      subject: { type: "project", id: "p1" },
      recurrence: "monthly",
      amount: money(50_000n, "EUR"),
      description: "Monthly retainer",
    });
    expect(rule.dueOn?.toString()).toBe("2026-11-01");
    expect(rule).not.toHaveProperty("ref");
    expect(rule).not.toHaveProperty("markupBps");
  });

  it("updates part of a rule and sends only the fields it has", async () => {
    const fake = fakeTransport({ save_charge_rule: PASS_THROUGH_RULE });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const rule = await time
      .saveChargeRule({ ruleId: "rule-2", input: { active: false } })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "save_charge_rule",
        { tenant: "org-1", rule_id: "rule-2", attrs: { active: false } },
      ],
    ]);
    expect(rule).toMatchObject({
      active: false,
      ref: { type: "milestone", id: "m1" },
      thresholdBps: 2500,
      markupBps: 1500,
    });
    expect(rule).not.toHaveProperty("amount");
    expect(rule).not.toHaveProperty("subject");
    expect(rule).not.toHaveProperty("dueOn");
    expect(rule).not.toHaveProperty("description");
  });

  it("deletes a rule and lists the rules of a record", async () => {
    const fake = fakeTransport({
      delete_charge_rule: RULE,
      list_charge_rules: [RULE, PASS_THROUGH_RULE],
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect((await time.deleteChargeRule("rule-1").orThrow()).id).toBe("rule-1");

    const rules = await time
      .chargeRules({ subject: { type: "project", id: "p1" }, pageSize: 20 })
      .orThrow();

    await time.chargeRules().orThrow();

    expect(rules.map((rule) => rule.id)).toEqual(["rule-1", "rule-2"]);
    expect(fake.calls).toEqual([
      ["delete_charge_rule", { rule_id: "rule-1" }],
      [
        "list_charge_rules",
        {
          tenant: "org-1",
          subject_type: "project",
          subject_id: "p1",
          page_size: 20,
        },
      ],
      [
        "list_charge_rules",
        {
          tenant: "org-1",
          subject_type: null,
          subject_id: null,
          page_size: null,
        },
      ],
    ]);
  });

  it("fires each kind of trigger with its own arguments", async () => {
    const fake = fakeTransport({ fire_charges: [CHARGE] });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const ref = { type: "milestone", id: "m1" };

    await time.fireCharges({ trigger: "completion", ref }).orThrow();
    await time
      .fireCharges({ trigger: "percent", ref, thresholdBps: 5000 })
      .orThrow();
    await time
      .fireCharges({
        trigger: "date",
        day: Temporal.PlainDate.from("2026-11-01"),
      })
      .orThrow();
    await time.fireCharges({ trigger: "date" }).orThrow();
    await time
      .fireCharges({
        trigger: "source",
        kind: "expense",
        ref: { type: "expense", id: "x1" },
        subject: { type: "project", id: "p1" },
        cost: money(10_000n, "EUR"),
        userId: "u1",
      })
      .orThrow();

    const charges = await time
      .fireCharges({
        trigger: "source",
        kind: "purchase",
        ref: { type: "purchase", id: "po1" },
        cost: money(2500n, "EUR"),
      })
      .orThrow();

    expect(fake.calls.map(([, args]) => args["attrs"])).toEqual([
      { trigger: "completion", refType: "milestone", refId: "m1" },
      {
        trigger: "percent",
        refType: "milestone",
        refId: "m1",
        thresholdBps: 5000,
      },
      { trigger: "date", day: "2026-11-01" },
      { trigger: "date" },
      {
        trigger: "source",
        kind: "expense",
        refType: "expense",
        refId: "x1",
        costAmount: "10000",
        costCurrency: "EUR",
        subjectType: "project",
        subjectId: "p1",
        userId: "u1",
      },
      {
        trigger: "source",
        kind: "purchase",
        refType: "purchase",
        refId: "po1",
        costAmount: "2500",
        costCurrency: "EUR",
      },
    ]);
    expect(charges[0]).toMatchObject({
      id: "ch-1",
      kind: "expense",
      status: "pending",
      amount: money(11_500n, "EUR"),
      cost: money(10_000n, "EUR"),
      subject: { type: "project", id: "p1" },
      source: { type: "expense", id: "x1" },
    });
  });

  it("lists, approves and voids charges", async () => {
    const fake = fakeTransport({
      list_charges: [CHARGE, FIXED_CHARGE],
      approve_charges: [{ ...CHARGE, status: "approved" }],
      void_charges: [{ ...CHARGE, status: "voided" }],
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const listed = await time
      .charges({
        status: "pending",
        subject: { type: "project", id: "p1" },
        pageSize: 5,
      })
      .orThrow();

    await time.charges().orThrow();
    const approved = await time.approveCharges(["ch-1"]).orThrow();
    const voided = await time.voidCharges(["ch-1"]).orThrow();

    expect(listed[1]).toMatchObject({ id: "ch-2", invoiceId: "inv-1" });
    expect(listed[1]).not.toHaveProperty("cost");
    expect(listed[1]).not.toHaveProperty("source");
    expect(approved[0]?.status).toBe("approved");
    expect(voided[0]?.status).toBe("voided");
    expect(fake.calls).toEqual([
      [
        "list_charges",
        {
          tenant: "org-1",
          status: "pending",
          subject_type: "project",
          subject_id: "p1",
          page_size: 5,
        },
      ],
      [
        "list_charges",
        {
          tenant: "org-1",
          status: null,
          subject_type: null,
          subject_id: null,
          page_size: null,
        },
      ],
      ["approve_charges", { tenant: "org-1", charge_ids: ["ch-1"] }],
      ["void_charges", { tenant: "org-1", charge_ids: ["ch-1"] }],
    ]);
  });

  it("invoices approved charges", async () => {
    const fake = fakeTransport({
      invoice_charges: {
        invoiceId: "inv-1",
        total: "61500",
        currency: "EUR",
        chargeIds: ["ch-1", "ch-2"],
      },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const invoice = await time
      .invoiceCharges({
        currency: "EUR",
        title: "October charges",
        company: { type: "company", id: "co1" },
        contact: { type: "contact", id: "ct1" },
        termsDays: 30,
        note: "Thanks",
        subject: { type: "project", id: "p1" },
        chargeIds: ["ch-1", "ch-2"],
      })
      .orThrow();

    await time.invoiceCharges().orThrow();

    expect(invoice).toEqual({
      invoiceId: "inv-1",
      total: money(61_500n, "EUR"),
      chargeIds: ["ch-1", "ch-2"],
    });
    expect(fake.calls).toEqual([
      [
        "invoice_charges",
        {
          tenant: "org-1",
          attrs: {
            currency: "EUR",
            title: "October charges",
            company: { type: "company", id: "co1" },
            contact: { type: "contact", id: "ct1" },
            termsDays: 30,
            note: "Thanks",
          },
          scope: {
            subject: { type: "project", id: "p1" },
            chargeIds: ["ch-1", "ch-2"],
          },
        },
      ],
      ["invoice_charges", { tenant: "org-1", attrs: {}, scope: {} }],
    ]);
  });

  it("fails on a malformed rule or charge and without a tenant", async () => {
    const time = createBillableTime({
      transport: fakeTransport({
        save_charge_rule: "not a row",
        list_charges: [{ ...CHARGE, amount: null }],
      }).transport,
      tenant: "org-1",
    });

    const untenanted = createBillableTime({
      transport: fakeTransport({}).transport,
    });

    expect((await time.saveChargeRule({ input: {} })).ok).toBe(false);
    expect((await time.charges()).ok).toBe(false);
    expect((await untenanted.chargeRules()).ok).toBe(false);
    expect((await untenanted.fireCharges({ trigger: "date" })).ok).toBe(false);
    expect((await untenanted.approveCharges([])).ok).toBe(false);
    expect((await untenanted.voidCharges([])).ok).toBe(false);
    expect((await untenanted.invoiceCharges()).ok).toBe(false);
  });
});
