import { describe, expect, it } from "vitest";

import type {
  BlockTransport,
  StripeClient,
} from "../../../src/blocks/usage/index.ts";

import {
  createUsage,
  reportUsageToStripe,
} from "../../../src/blocks/usage/index.ts";
import { rawError } from "../../../src/core/block-transport.ts";

function fakeTransport(
  answer: (fn: string, args: Record<string, unknown>) => unknown,
) {
  const calls: [string, string, Record<string, unknown>][] = [];

  const transport: BlockTransport = {
    async call(schemaName, fn, args) {
      calls.push([schemaName, fn, { ...args }]);

      return answer(fn, { ...args });
    },
  };

  return { transport, calls };
}

describe("batches", () => {
  it("sends the entries as JSON with the check flag and maps the usage", async () => {
    const { transport, calls } = fakeTransport(() => ({
      recorded: true,
      used: { a: "10.5", b: 2 },
      today: { a: "1.5", b: 2 },
    }));

    const usage = createUsage({ transport });
    expect(
      await usage
        .consumeMany({
          organizationId: "org",
          entries: [{ meter: "a", quantity: 1.5 }, { meter: "b" }],
          idempotencyKey: "k",
          source: "s",
        })
        .orThrow(),
    ).toEqual({
      recorded: true,
      today: { a: 1.5, b: 2 },
      used: { a: 10.5, b: 2 },
    });
    expect(calls[0]![2]).toMatchObject({
      tenant: "org",
      entries: '[{"meter":"a","quantity":1.5},{"meter":"b","quantity":1}]',
      idempotency_key: "k",
      check: true,
      source: "s",
    });
    await usage
      .recordMany({ organizationId: "org", entries: [{ meter: "a" }] })
      .orThrow();
    expect(calls[1]![2]).toMatchObject({ check: false });
    expect(
      await createUsage(fakeTransport(() => ({ recorded: false })))
        .recordMany({ organizationId: "org", entries: [{ meter: "a" }] })
        .orThrow(),
    ).toEqual({ recorded: false, today: {}, used: {} });
  });
});

describe("usage history", () => {
  it("passes who and what used it, and reads the history and breakdown", async () => {
    const { transport, calls } = fakeTransport((fn) => {
      if (fn === "usage_history") {
        return [
          {
            id: "7",
            meter: "tokens",
            quantity: "1.5",
            actor: "u1",
            source: "feature:summary",
            metadata: { doc: "d1" },
            recorded_at: "2026-01-01T00:00:00Z",
          },
          {
            id: 6,
            meter: "tokens",
            quantity: 2,
            actor: null,
            source: null,
            metadata: null,
            recorded_at: "2026-01-01T00:00:00Z",
          },
        ];
      }

      if (fn === "usage_breakdown") {
        return [{ actor: "u1", source: null, quantity: "3.5" }];
      }

      return { recorded: true, used: 1 };
    });

    const usage = createUsage({ transport });
    await usage
      .record({
        organizationId: "org",
        meter: "tokens",
        quantity: 1.5,
        source: "feature:summary",
        metadata: { doc: "d1" },
        actor: "u1",
      })
      .orThrow();
    expect(calls[0]![2]).toEqual({
      tenant: "org",
      meter: "tokens",
      quantity: 1.5,
      idempotency_key: undefined,
      source: "feature:summary",
      metadata: { doc: "d1" },
      actor: "u1",
    });

    const [first, second] = await usage
      .history({ organizationId: "org", meter: "tokens", limit: 2, cursor: 9 })
      .orThrow();

    expect(calls[1]![2]).toEqual({
      tenant: "org",
      meter: "tokens",
      max_rows: 2,
      before_id: 9,
    });
    expect(first).toMatchObject({
      id: 7,
      quantity: 1.5,
      actor: "u1",
      source: "feature:summary",
      metadata: { doc: "d1" },
    });
    expect(first!.recordedAt.toString()).toBe("2026-01-01T00:00:00Z");
    expect(second).toMatchObject({
      actor: undefined,
      source: undefined,
      metadata: {},
    });
    await usage.history({ organizationId: "org" }).orThrow();
    expect(calls[2]![2]).toMatchObject({ max_rows: 100 });
    expect(
      await usage
        .breakdown({ organizationId: "org", meter: "tokens" })
        .orThrow(),
    ).toEqual([{ actor: "u1", source: undefined, quantity: 3.5 }]);
    const empty = createUsage(fakeTransport(() => null));
    expect(await empty.history({ organizationId: "org" }).orThrow()).toEqual(
      [],
    );
    expect(
      await empty.breakdown({ organizationId: "org", meter: "x" }).orThrow(),
    ).toEqual([]);
  });
});

describe("createUsage", () => {
  it("records and consumes with defaults and idempotency keys", async () => {
    const { transport, calls } = fakeTransport(() => ({
      recorded: true,
      used: "40",
      today: "4",
    }));

    const usage = createUsage({ transport, schema: "app" });
    expect(
      await usage
        .record({ organizationId: "org", meter: "api_calls" })
        .orThrow(),
    ).toEqual({ recorded: true, today: 4, used: 40 });
    await usage
      .consume({
        organizationId: "org",
        meter: "seats",
        quantity: 2,
        idempotencyKey: "k",
      })
      .orThrow();
    expect(calls).toEqual([
      [
        "app",
        "record_usage",
        { tenant: "org", meter: "api_calls", quantity: 1 },
      ],
      [
        "app",
        "consume_quota",
        { tenant: "org", meter: "seats", quantity: 2, idempotency_key: "k" },
      ],
    ]);
  });

  it("reads the status with and without a quota", async () => {
    let limit: number | null = 10;

    const { transport } = fakeTransport(() => ({
      meter: "api_calls",
      used: 4,
      limit,
      remaining: limit === null ? null : limit - 4,
      unlimited: limit === null,
      period: "week",
      resets_at: "2026-10-12T00:00:00+00:00",
    }));

    const usage = createUsage({ transport });

    const status = await usage
      .current({ organizationId: "org", meter: "api_calls" })
      .orThrow();

    expect(status).toMatchObject({
      used: 4,
      limit: 10,
      remaining: 6,
      unlimited: false,
      period: "week",
    });
    expect(status.resetsAt.toString()).toBe("2026-10-12T00:00:00Z");
    limit = null;
    expect(
      await usage
        .remaining({ organizationId: "org", meter: "api_calls" })
        .orThrow(),
    ).toBeUndefined();
    expect(
      await usage
        .current({ organizationId: "org", meter: "api_calls" })
        .orThrow(),
    ).toMatchObject({ limit: undefined, unlimited: true });
  });

  it("reads every meter's status in one call", async () => {
    const { transport, calls } = fakeTransport(() => [
      {
        meter: "api_calls",
        used: 4,
        limit: 10,
        remaining: 6,
        unlimited: false,
        period: "month",
        resets_at: "2026-11-01T00:00:00+00:00",
      },
      {
        meter: "seats",
        used: 2,
        limit: null,
        remaining: null,
        unlimited: true,
        period: "year",
        resets_at: "2027-01-01T00:00:00+00:00",
        unit: "seats",
      },
    ]);

    const overview = await createUsage({ transport }).overview("org").orThrow();
    expect(calls).toEqual([
      ["better_supabase", "usage_overview", { tenant: "org" }],
    ]);
    expect(
      overview.map((status) => [
        status.meter,
        status.remaining,
        status.unlimited,
      ]),
    ).toEqual([
      ["api_calls", 6, false],
      ["seats", undefined, true],
    ]);
    expect(overview[1]).toMatchObject({ unit: "seats", period: "year" });
  });

  it("reads billing periods, catalog fields and the meter catalog", async () => {
    const { transport } = fakeTransport((fn) =>
      fn === "usage_meters"
        ? { "ai.tokens": { unit: "tokens", category: "ai" }, bare: null }
        : {
            meter: "ai.tokens",
            used: 1,
            limit: null,
            remaining: null,
            period: "billing",
            starts_at: "2026-10-01T09:30:00+00:00",
            resets_at: "2026-11-01T09:30:00+00:00",
            unit: "tokens",
            label: "AI tokens",
          },
    );

    const usage = createUsage({ transport });

    const status = await usage
      .current({ organizationId: "org", meter: "ai.tokens" })
      .orThrow();

    expect(status).toMatchObject({
      period: "billing",
      unit: "tokens",
      label: "AI tokens",
    });
    expect(status.startsAt?.toString()).toBe("2026-10-01T09:30:00Z");
    expect(status).not.toHaveProperty("category");
    expect(await usage.meters().orThrow()).toEqual({
      "ai.tokens": { unit: "tokens", category: "ai" },
      bare: {},
    });
  });

  it("falls back to month for an unknown period", async () => {
    const { transport } = fakeTransport(() => ({
      meter: "m",
      used: 0,
      period: "decade",
      resets_at: "2026-11-01T00:00:00Z",
    }));

    const status = await createUsage({ transport })
      .current({ organizationId: "o", meter: "m" })
      .orThrow();

    expect(status.period).toBe("month");
  });

  it("maps a quota error from pg, whose field is detail", async () => {
    const transport: BlockTransport = {
      call: () =>
        Promise.reject(
          Object.assign(new Error("Quota for m exceeded"), {
            code: "BSQ29",
            detail: '{"meter":"m","limit":1,"retry_after":5}',
          }),
        ),
    };

    expect(
      await createUsage({ transport }).consume({
        organizationId: "o",
        meter: "m",
      }),
    ).toMatchObject({
      ok: false,
      error: { kind: "quota_exceeded", meter: "m", limit: 1, retryAfter: 5 },
    });
    expect(rawError({ code: "X", details: "a", detail: "b" })).toEqual({
      code: "X",
      details: "a",
    });
  });
});

describe("reportUsageToStripe", () => {
  const recordingStripe = (
    sent: unknown[],
    fails?: (value: string) => boolean,
  ) =>
    ({
      billing: {
        meterEvents: {
          create: async (
            params: { payload: { value: string } },
            options: unknown,
          ) => {
            if (fails?.(params.payload.value) === true) {
              throw new Error("stripe down");
            }

            sent.push([params, options]);

            return {};
          },
        },
      },
    }) as unknown as StripeClient;

  const report = (
    rows: readonly Record<string, unknown>[],
    rest: Record<string, unknown> = {},
  ) => ({ rows, skipped: 0, skippedMeters: [], skippedTenants: 0, ...rest });

  const markedEntries = (calls: [string, string, Record<string, unknown>][]) =>
    calls
      .filter(([, fn]) => fn === "mark_usage_reported_batch")
      .map(([, , args]) => JSON.parse(String(args["entries"])) as unknown[]);

  it("sends only the overage above the quota with overage", async () => {
    const counter = (
      day: string,
      value: number,
      reported: number,
      before: number,
      included: number | null = 100,
    ) => ({
      organization_id: "org-1",
      meter: "api_calls",
      day,
      value,
      reported_value: reported,
      customer: "cus_1",
      included,
      window_before: before,
    });

    const { transport, calls } = fakeTransport((fn) =>
      fn === "reportable_usage"
        ? report([
            counter("2026-10-01", 60, 0, 0),
            counter("2026-10-02", 70, 0, 60),
            counter("2026-10-03", 20, 10, 130),
            counter("2026-10-04", 5, 0, 0, null),
            { ...counter("2026-10-05", 7, 0, 0, null), unlimited: true },
          ])
        : 1,
    );

    const sent: unknown[] = [];

    expect(
      await reportUsageToStripe({
        transport,
        stripe: recordingStripe(sent),
        overage: true,
      }),
    ).toEqual({
      reported: 3,
      skipped: 0,
      skippedMeters: [],
      skippedTenants: 0,
      expired: 0,
      customerErrors: 0,
    });
    expect(
      sent.map(
        (entry) => (entry as [{ payload: { value: string } }])[0].payload.value,
      ),
    ).toEqual(["30", "10", "5"]);
    expect(calls.map(([, fn]) => fn)).toEqual([
      "reportable_usage",
      "mark_usage_reported_batch",
      "mark_usage_reported_batch",
    ]);
    expect(markedEntries(calls).map((entries) => entries.length)).toEqual([
      2, 3,
    ]);
    expect(calls[0]?.[2]).toEqual({
      max_rows: 500,
      meters: undefined,
      tenants: undefined,
      max_age_days: undefined,
    });
  });

  it("filters the meters in the database and looks up every customer in one call", async () => {
    const { transport, calls } = fakeTransport((fn) => {
      if (fn === "unreported_usage_scope") {
        return {
          meters: ["api_calls", "internal"],
          tenants: ["org-1", "org-2"],
        };
      }

      if (fn === "reportable_usage") {
        return report(
          [
            {
              organization_id: "org-1",
              meter: "api_calls",
              day: "2026-10-05",
              value: 10,
              reported_value: 4,
              customer: null,
            },
          ],
          { skipped: 2, skippedMeters: ["internal"], skippedTenants: 1 },
        );
      }

      return 1;
    });

    const lookups: (readonly string[])[] = [];
    const sent: unknown[] = [];

    const result = await reportUsageToStripe({
      transport,
      stripe: recordingStripe(sent),
      batch: 10,
      maxAgeDays: 30,
      eventNames: { api_calls: "bs_api_calls" },
      customers: async (ids) => {
        lookups.push(ids);

        return new Map([["org-1", "cus_1"]]);
      },
    });

    expect(result).toEqual({
      reported: 1,
      skipped: 2,
      skippedMeters: ["internal"],
      skippedTenants: 1,
      expired: 0,
      customerErrors: 0,
    });
    expect(lookups).toEqual([["org-1", "org-2"]]);
    expect(sent).toEqual([
      [
        {
          event_name: "bs_api_calls",
          payload: { stripe_customer_id: "cus_1", value: "6" },
          identifier: "org-1:api_calls:2026-10-05:10",
          timestamp: Date.parse("2026-10-05T23:59:59Z") / 1000,
        },
        { idempotencyKey: "org-1:api_calls:2026-10-05:10" },
      ],
    ]);
    expect(calls.map(([, fn, args]) => [fn, args])).toEqual([
      ["unreported_usage_scope", { max_age_days: 30 }],
      [
        "reportable_usage",
        {
          max_rows: 10,
          meters: ["api_calls"],
          tenants: ["org-1"],
          max_age_days: 30,
        },
      ],
      [
        "mark_usage_reported_batch",
        {
          entries: JSON.stringify([
            {
              organization_id: "org-1",
              meter: "api_calls",
              day: "2026-10-05",
              value: 10,
            },
          ]),
        },
      ],
    ]);
  });

  it("applies the deprecated eventName and customer callbacks before the database filters", async () => {
    const { transport, calls } = fakeTransport((fn) => {
      if (fn === "unreported_usage_scope") {
        return {
          meters: ["api_calls", "internal"],
          tenants: ["org-1", "org-2", "org-3"],
        };
      }

      if (fn === "reportable_usage") {
        return report(
          ["org-1", "org-3"].map((organizationId) => ({
            organization_id: organizationId,
            meter: "api_calls",
            day: "2026-10-03",
            value: 2,
            reported_value: 0,
          })),
          { skipped: 4, skippedMeters: ["internal"], skippedTenants: 1 },
        );
      }

      return 2;
    });

    const asked: string[] = [];
    const sent: unknown[] = [];

    expect(
      await reportUsageToStripe({
        transport,
        stripe: recordingStripe(sent),
        eventName: (meter) => (meter === "internal" ? undefined : meter),
        customer: async (id) => {
          asked.push(id);

          return id === "org-2" ? undefined : `cus_${id}`;
        },
      }),
    ).toEqual({
      reported: 2,
      skipped: 4,
      skippedMeters: ["internal"],
      skippedTenants: 1,
      expired: 0,
      customerErrors: 0,
    });
    expect(asked.toSorted()).toEqual(["org-1", "org-2", "org-3"]);
    expect(
      sent.map(
        (entry) =>
          (entry as [{ payload: { stripe_customer_id: string } }])[0].payload
            .stripe_customer_id,
      ),
    ).toEqual(["cus_org-1", "cus_org-3"]);
    expect(calls[1]?.[2]).toMatchObject({
      meters: ["api_calls"],
      tenants: ["org-1", "org-3"],
    });
  });

  it("reads the counters once however many tenants have usage, and marks each wave of 8 events", async () => {
    const rows = Array.from({ length: 120 }, (_, index) => ({
      organization_id: `org-${String(index % 60)}`,
      meter: "api_calls",
      day: `2026-10-${String(1 + Math.floor(index / 60)).padStart(2, "0")}`,
      value: 3,
      reported_value: index % 4 === 0 ? 3 : 0,
      customer: `cus_${String(index % 60)}`,
    }));

    const { transport, calls } = fakeTransport((fn) =>
      fn === "reportable_usage" ? report(rows) : 50,
    );

    const sent: unknown[] = [];

    expect(
      await reportUsageToStripe({ transport, stripe: recordingStripe(sent) }),
    ).toMatchObject({ reported: 90, skipped: 0 });
    expect(calls.filter(([, fn]) => fn === "reportable_usage")).toHaveLength(1);
    expect(markedEntries(calls).map((entries) => entries.length)).toEqual([
      30,
      ...Array.from({ length: 11 }, () => 8),
      2,
    ]);
  });

  it("marks a wave before it sends the next, so a failure leaves at most one wave sent and unmarked", async () => {
    const rows = Array.from({ length: 20 }, (_, index) => ({
      organization_id: "org-1",
      meter: "api_calls",
      day: "2026-10-01",
      value: index + 1,
      reported_value: 0,
      customer: "cus_1",
    }));

    const order: string[] = [];

    const { transport } = fakeTransport((fn, args) => {
      if (fn === "reportable_usage") {
        return report(rows);
      }

      order.push(`mark ${String(JSON.parse(String(args["entries"])).length)}`);

      return 8;
    });

    const stripe = {
      billing: {
        meterEvents: {
          create: async (params: { payload: { value: string } }) => {
            if (params.payload.value === "12") {
              throw new Error("stripe down");
            }

            order.push("send");

            return {};
          },
        },
      },
    } as unknown as StripeClient;

    await expect(reportUsageToStripe({ transport, stripe })).rejects.toThrow(
      "stripe down",
    );
    expect(order).toEqual([
      ...Array.from({ length: 8 }, () => "send"),
      "mark 8",
      ...Array.from({ length: 7 }, () => "send"),
      "mark 7",
    ]);
  });

  it("asks the deprecated customer callback only until the batch is full, and counts its errors", async () => {
    const tenants = Array.from(
      { length: 30 },
      (_, index) => `org-${String(index)}`,
    );

    const { transport, calls } = fakeTransport((fn) =>
      fn === "unreported_usage_scope"
        ? { meters: ["api_calls"], tenants }
        : fn === "reportable_usage"
          ? report([], { expired: 3 })
          : 0,
    );

    const asked: string[] = [];

    const result = await reportUsageToStripe({
      transport,
      stripe: recordingStripe([]),
      batch: 4,
      customer: async (id) => {
        asked.push(id);

        if (id === "org-1") {
          throw new Error("lookup failed");
        }

        return `cus_${id}`;
      },
    });

    expect(asked).toHaveLength(8);
    expect(result).toMatchObject({ expired: 3, customerErrors: 1 });
    expect(calls[1]?.[2]["tenants"]).toHaveLength(7);
  });

  it("skips the tenants of a customers lookup that throws and goes on", async () => {
    const { transport, calls } = fakeTransport((fn) =>
      fn === "unreported_usage_scope"
        ? { meters: ["api_calls"], tenants: ["org-1", "org-2", "org-3"] }
        : fn === "reportable_usage"
          ? report([], { expired: 2 })
          : 0,
    );

    const sent: unknown[] = [];

    const result = await reportUsageToStripe({
      transport,
      stripe: recordingStripe(sent),
      customers: async () => {
        throw new Error("lookup failed");
      },
    });

    expect(result).toEqual({
      reported: 0,
      skipped: 0,
      skippedMeters: [],
      skippedTenants: 0,
      expired: 2,
      customerErrors: 3,
    });
    expect(sent).toEqual([]);
    expect(calls[1]?.[1]).toBe("reportable_usage");
    expect(calls[1]?.[2]["tenants"]).toEqual([]);
  });

  it("marks the events Stripe took before it throws for the one it refused", async () => {
    const rows = ["1", "2", "3"].map((value) => ({
      organization_id: "org-1",
      meter: "api_calls",
      day: "2026-10-01",
      value: Number(value),
      reported_value: 0,
      customer: "cus_1",
    }));

    const { transport, calls } = fakeTransport((fn) =>
      fn === "reportable_usage" ? report(rows) : 2,
    );

    const sent: unknown[] = [];

    await expect(
      reportUsageToStripe({
        transport,
        stripe: recordingStripe(sent, (value) => value === "2"),
      }),
    ).rejects.toThrow("stripe down");
    expect(markedEntries(calls)).toEqual([
      [
        {
          organization_id: "org-1",
          meter: "api_calls",
          day: "2026-10-01",
          value: 1,
        },
        {
          organization_id: "org-1",
          meter: "api_calls",
          day: "2026-10-01",
          value: 3,
        },
      ],
    ]);
  });

  it("counts a row without an event name or a customer as skipped", async () => {
    const { transport, calls } = fakeTransport((fn) =>
      fn === "reportable_usage"
        ? report([
            {
              organization_id: "org-1",
              meter: "api_calls",
              day: "2026-10-01",
              value: 1,
              reported_value: 0,
            },
          ])
        : 0,
    );

    expect(
      await reportUsageToStripe({ transport, stripe: recordingStripe([]) }),
    ).toEqual({
      reported: 0,
      skipped: 1,
      skippedMeters: [],
      skippedTenants: 0,
      expired: 0,
      customerErrors: 0,
    });
    expect(calls.map(([, fn]) => fn)).toEqual(["reportable_usage"]);
  });
});

describe("purge", () => {
  it("purges history and idempotency keys, and runs both from purgeJob", async () => {
    const { transport, calls } = fakeTransport((fn) =>
      fn === "purge_usage_history" ? 5 : "2",
    );

    const usage = createUsage({ transport });
    expect(
      await usage.purgeHistory({ olderThan: "90 days", batch: 10 }).orThrow(),
    ).toBe(5);
    expect(await usage.purgeEvents().orThrow()).toBe(2);
    expect(
      await usage.purgeJob({ events: { olderThan: 60 } })(
        {},
        {} as never,
        new AbortController().signal,
      ),
    ).toEqual({ history: 5, events: 2 });
    expect(calls.map(([, fn, args]) => [fn, args])).toEqual([
      ["purge_usage_history", { older_than: "90 days", batch: 10 }],
      ["purge_usage_events", {}],
      ["purge_usage_history", {}],
      ["purge_usage_events", { older_than: "60 seconds" }],
    ]);
  });
});

describe("quotas", () => {
  it("reads the quotas of many organizations and meters in one call", async () => {
    const { transport, calls } = fakeTransport(() => [
      { tenant: "o1", meter: "seats", quota_limit: 5, period: "month" },
      { tenant: "o2", meter: "seats", quota_limit: null, period: "day" },
    ]);

    const usage = createUsage({ transport });

    expect(
      await usage
        .quotas({ organizationIds: ["o1", "o2"], meters: ["seats"] })
        .orThrow(),
    ).toEqual([
      { organizationId: "o1", meter: "seats", limit: 5, period: "month" },
      { organizationId: "o2", meter: "seats", limit: null, period: "day" },
    ]);
    expect(calls.map(([, fn, args]) => [fn, args])).toEqual([
      ["usage_quotas_for", { tenants: ["o1", "o2"], meters: ["seats"] }],
    ]);
  });

  it("sets and removes a tenant or plan quota", async () => {
    const { transport, calls } = fakeTransport((fn) =>
      fn === "delete_usage_quota" ? true : null,
    );

    const usage = createUsage({ transport });

    await usage
      .setQuota({ meter: "ai.input_tokens", organizationId: "o1", limit: 1000 })
      .orThrow();
    await usage
      .setQuota({
        meter: "ai.input_tokens",
        plan: "free",
        limit: null,
        period: "day",
      })
      .orThrow();
    expect(
      await usage
        .removeQuota({ meter: "ai.input_tokens", organizationId: "o1" })
        .orThrow(),
    ).toBe(true);
    expect(calls.map(([, fn, args]) => [fn, args])).toEqual([
      [
        "set_usage_quota",
        {
          tenant: "o1",
          plan: undefined,
          meter: "ai.input_tokens",
          quota_limit: 1000,
          period: "month",
        },
      ],
      [
        "set_usage_quota",
        {
          tenant: undefined,
          plan: "free",
          meter: "ai.input_tokens",
          quota_limit: null,
          period: "day",
        },
      ],
      [
        "delete_usage_quota",
        { tenant: "o1", plan: undefined, meter: "ai.input_tokens" },
      ],
    ]);
  });
});

describe("billing", () => {
  it("sets prices in minor units and bills a period", async () => {
    const { transport, calls } = fakeTransport((fn) =>
      fn === "bill_usage_period"
        ? { invoice_id: "inv", created: true, lines: 2 }
        : null,
    );

    const usage = createUsage({ transport });

    await usage
      .setPrice({
        meter: "api",
        unitAmount: { amount: 12n, currency: "EUR" },
        included: 100,
      })
      .orThrow();

    expect(calls[0]![2]).toMatchObject({
      meter: "api",
      currency: "EUR",
      unit_amount: "12",
      included: 100,
    });

    expect(
      await usage
        .billPeriod({
          organizationId: "org",
          periodStart: Temporal.PlainDate.from("2026-10-01"),
          periodEnd: Temporal.PlainDate.from("2026-11-01"),
        })
        .orThrow(),
    ).toEqual({ invoiceId: "inv", created: true, lines: 2 });
    expect(calls[1]![2]).toMatchObject({
      tenant: "org",
      period_start: "2026-10-01",
      period_end: "2026-11-01",
    });
  });
});

describe("reportUsageToStripe under sql.tenantColumn", () => {
  it("reads the tenant of a counter from tenant_id too", async () => {
    const { transport } = fakeTransport((fn) =>
      fn === "reportable_usage"
        ? {
            rows: [
              {
                tenant_id: "org-1",
                meter: "api_calls",
                day: "2026-10-05",
                value: 10,
                reported_value: 4,
                customer: "cus_1",
              },
            ],
            skipped: 0,
            skippedMeters: [],
            skippedTenants: 0,
          }
        : 1,
    );

    const sent: unknown[] = [];

    const stripe = {
      billing: {
        meterEvents: {
          create: async (params: unknown) => {
            sent.push(params);

            return {};
          },
        },
      },
    } as unknown as StripeClient;

    expect(await reportUsageToStripe({ transport, stripe, batch: 10 })).toEqual(
      {
        reported: 1,
        skipped: 0,
        skippedMeters: [],
        skippedTenants: 0,
        expired: 0,
        customerErrors: 0,
      },
    );
    expect(JSON.stringify(sent)).toContain("org-1:api_calls");
  });
});
