import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createSubscriptions } from "../../../src/blocks/subscriptions/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-10-22T10:00:00.123456Z";
const PLAN_ID = "00000000-0000-4000-8000-0000000000b1";

const PLAN = {
  id: PLAN_ID,
  organizationId: "org-1",
  code: "gold",
  name: "Gold",
  currency: "EUR",
  price: "2000",
  intervalUnit: "month",
  intervalCount: 1,
  billingMode: "prepaid",
  alignToPeriodStart: true,
  graceDays: 3,
  active: true,
  prices: [],
  metadata: {},
  createdAt: AT,
  updatedAt: AT,
};

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Readonly<Record<string, unknown>>) {
      calls.push([fn, { ...args }]);

      return Promise.resolve(results[fn]);
    },
  };
}

function claims(
  state: "started" | "replay",
  body: unknown = null,
): IdempotencyClaims & { readonly log: string[] } {
  const log: string[] = [];

  return {
    log,
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "holder" }),
    complete: () => {
      log.push("complete");

      return AsyncResult.ok(true);
    },
    release: () => {
      log.push("release");

      return AsyncResult.ok(true);
    },
  };
}

const input = { code: "gold", name: "Gold", price: money(2000n, "EUR") };

function subscriptions(
  t: ReturnType<typeof transport>,
  idempotency?: IdempotencyClaims,
) {
  return createSubscriptions({
    transport: t,
    tenant: "org-1",
    ...(idempotency === undefined ? {} : { idempotency }),
  });
}

describe("subscriptions write safety", () => {
  it("sends the expectedVersion of a plan update", async () => {
    const t = transport({ save_subscription_plan: PLAN });

    const saved = await subscriptions(t)
      .savePlan({ ...input, id: PLAN_ID })
      .orThrow();

    await subscriptions(t)
      .savePlan({ ...input, id: PLAN_ID, expectedVersion: saved.updatedAt })
      .orThrow();

    const items = t.calls.map(
      ([, args]) => args["item"] as Record<string, unknown>,
    );

    expect(items[0]?.["expectedVersion"]).toBeUndefined();
    expect(items[1]?.["expectedVersion"]).toBe(AT);
  });

  it("claims the key of a plan create and stores the raw response", async () => {
    const claimed = claims("started");
    const t = transport({ save_subscription_plan: PLAN });

    await subscriptions(t, claimed)
      .savePlan({ ...input, idempotencyKey: "k1" })
      .orThrow();

    expect(claimed.log).toEqual(["complete"]);
    expect(t.calls).toHaveLength(1);
  });

  it("answers a replayed plan create without calling the database", async () => {
    const t = transport({});

    const replayed = await subscriptions(t, claims("replay", PLAN))
      .savePlan({ ...input, idempotencyKey: "k1" })
      .orThrow();

    expect(replayed.id).toBe(PLAN_ID);
    expect(t.calls).toEqual([]);
  });

  it("answers a replayed subscription create without calling the database", async () => {
    const t = transport({});

    const result = await subscriptions(t, claims("replay", { id: "nope" }))
      .create({
        planId: PLAN_ID,
        party: { type: "company", id: "c1" },
        idempotencyKey: "k1",
      })
      .then((value) => value);

    expect(t.calls).toEqual([]);
    expect(result.ok).toBe(false);
  });

  it("refuses a key without the idempotency option", async () => {
    const t = transport({});

    const result = await subscriptions(t).create({
      planId: PLAN_ID,
      party: { type: "company", id: "c1" },
      idempotencyKey: "k1",
    });

    expect(!result.ok && result.error.hint).toBe("IDEMPOTENCY_NOT_CONFIGURED");
    expect(t.calls).toEqual([]);
  });
});
