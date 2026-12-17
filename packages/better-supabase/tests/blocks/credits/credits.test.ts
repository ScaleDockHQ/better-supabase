import { describe, expect, it } from "vitest";

import {
  createCredits,
  creditsBlock,
  creditsEvents,
} from "../../../src/blocks/credits/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";
const GRANT_ID = "00000000-0000-4000-8000-0000000000a1";
const TX_ID = "00000000-0000-4000-8000-0000000000b1";

const GRANT = {
  id: GRANT_ID,
  organizationId: "org-1",
  kind: "top_up",
  amount: "100.00",
  remaining: "75.50",
  expiresAt: AT,
  periodStart: null,
  status: "active",
  reason: "pack",
  referenceType: "order",
  referenceId: "o1",
  createdBy: "u1",
  createdAt: AT,
  fields: {},
};

const TX = {
  id: TX_ID,
  organizationId: "org-1",
  kind: "consume",
  amount: "-3.00",
  uncovered: "0",
  grantId: null,
  meter: "ai_tokens",
  quantity: "1500",
  slices: [{ grantId: GRANT_ID, amount: "3.00" }],
  balanceAfter: "72.50",
  reason: null,
  actorId: "u1",
  createdAt: AT,
};

const LINE = {
  meter: "ai_tokens",
  quantity: 1500,
  unit: "token",
  label: "AI tokens",
  rate: 2,
  per: 1000,
  credits: 3,
  priced: true,
};

const ESTIMATE = {
  lines: [LINE],
  total: 3,
  balance: 75.5,
  after: 72.5,
  shortfall: 0,
  threshold: 10,
  status: "ok",
};

const base = (results: Parameters<typeof fieldsTransport>[0]) => {
  const transport = fieldsTransport(results);

  return {
    calls: transport.calls,
    credits: createCredits({ transport, tenant: "org-1" }),
  };
};

describe("createCredits", () => {
  it("estimates actions and defaults the quantity to one", async () => {
    const { calls, credits } = base({ estimate_credits: () => ESTIMATE });

    const estimate = await credits
      .estimate([{ meter: "ai_tokens", quantity: 1500 }, { meter: "exports" }])
      .orThrow();

    expect(estimate.total).toBe(3);
    expect(estimate.lines[0]).toEqual(LINE);
    expect(estimate.status).toBe("ok");
    expect(calls[0]).toEqual([
      "estimate_credits",
      {
        tenant: "org-1",
        actions: [
          { meter: "ai_tokens", quantity: 1500 },
          { meter: "exports", quantity: 1 },
        ],
      },
    ]);
  });

  it("checks with quota_exceeded when the balance is short", async () => {
    const { credits } = base({
      estimate_credits: () => ({
        ...ESTIMATE,
        total: 90,
        after: -14.5,
        shortfall: 14.5,
        status: "insufficient",
      }),
    });

    const result = await credits.check([
      { meter: "ai_tokens", quantity: 45_000 },
    ]);

    expect(result.ok).toBe(false);
    expect(result.ok ? undefined : result.error).toMatchObject({
      kind: "quota_exceeded",
      hint: "CREDITS_INSUFFICIENT",
      meter: "credits",
      limit: 75.5,
    });
  });

  it("passes a low balance through check", async () => {
    const { credits } = base({
      estimate_credits: () => ({ ...ESTIMATE, status: "low" }),
    });

    const estimate = await credits.check([{ meter: "ai_tokens" }]).orThrow();

    expect(estimate.status).toBe("low");
  });

  it("spends with the idempotency key and source", async () => {
    const { calls, credits } = base({
      spend_credits: () => ({
        lines: [LINE],
        total: 3,
        recorded: true,
        balance: 72.5,
      }),
    });

    const spent = await credits
      .spend({
        actions: [{ meter: "ai_tokens", quantity: 1500 }],
        idempotencyKey: "run-1",
        source: "assistant",
      })
      .orThrow();

    expect(spent).toEqual({
      lines: [LINE],
      total: 3,
      recorded: true,
      balance: 72.5,
    });
    expect(calls[0]?.[1]).toEqual({
      tenant: "org-1",
      actions: [{ meter: "ai_tokens", quantity: 1500 }],
      idempotency_key: "run-1",
      source: "assistant",
      metadata: null,
      actor: null,
    });
  });

  it("grants a top-up with its expiry and reference", async () => {
    const { calls, credits } = base({
      grant_credits: () => ({ grant: GRANT, balance: "75.50" }),
    });

    const granted = await credits
      .grant({
        amount: 100,
        expiresAt: Temporal.Instant.from(AT),
        reason: "pack",
        reference: { type: "order", id: "o1" },
        requestKey: "o1",
      })
      .orThrow();

    expect(granted.balance).toBe(75.5);
    expect(granted.grant.remaining).toBe(75.5);
    expect(granted.grant.expiresAt?.toString()).toBe(AT);
    expect(granted.grant.periodStart).toBeUndefined();
    expect(granted.grant.reference).toEqual({ type: "order", id: "o1" });
    expect(calls[0]?.[1]).toEqual({
      tenant: "org-1",
      item: {
        kind: "top_up",
        amount: 100,
        expiresAt: AT,
        reason: "pack",
        referenceType: "order",
        referenceId: "o1",
        requestKey: "o1",
      },
    });
  });

  it("adjusts up with a grant and down with a transaction", async () => {
    const { calls, credits } = base({
      adjust_credits: (args) =>
        Number(args["amount"]) > 0
          ? { grant: { ...GRANT, kind: "adjustment" }, balance: 80 }
          : { transaction: { ...TX, kind: "adjust" }, balance: 70 },
    });

    const up = await credits
      .adjust({ amount: 5, reason: "goodwill" })
      .orThrow();

    const down = await credits
      .adjust({ amount: -5, reason: "correction", requestKey: "c1" })
      .orThrow();

    expect("grant" in up && up.grant.kind).toBe("adjustment");
    expect(up.balance).toBe(80);
    expect("transaction" in down && down.transaction.slices).toEqual([
      { grantId: GRANT_ID, amount: 3 },
    ]);
    expect(calls[1]?.[1]).toEqual({
      tenant: "org-1",
      amount: -5,
      reason: "correction",
      request_key: "c1",
    });
  });

  it("revokes a grant and expires due grants", async () => {
    const { calls, credits } = base({
      revoke_credit_grant: () => ({
        grant: { ...GRANT, status: "revoked", remaining: 0 },
        balance: 0,
      }),
      expire_credits: () => 4,
    });

    const revoked = await credits
      .revoke({ grantId: GRANT_ID, reason: "refund" })
      .orThrow();

    expect(revoked.grant.status).toBe("revoked");
    expect(await credits.expireDue({ limit: 10 }).orThrow()).toBe(4);
    expect(calls[1]).toEqual(["expire_credits", { max_rows: 10 }]);
  });

  it("reads the balance with its breakdown", async () => {
    const { credits } = base({
      credit_balance: () => ({
        organizationId: "org-1",
        balance: "75.50",
        threshold: "10",
        low: false,
        periodStart: AT,
        periodEnd: "2026-11-22T10:00:00Z",
        allowance: { amount: 50, period: "billing", remaining: 20 },
        grants: [
          { id: GRANT_ID, kind: "top_up", amount: 100, remaining: 55.5 },
          { kind: "allowance", amount: 50, remaining: 20 },
        ],
        meters: [{ meter: "ai_tokens", quantity: 1500, credits: 3 }],
        used: 3,
      }),
    });

    const balance = await credits.balance().orThrow();

    expect(balance.balance).toBe(75.5);
    expect(balance.allowance).toEqual({
      amount: 50,
      period: "billing",
      remaining: 20,
    });
    expect(balance.grants[1]?.id).toBeUndefined();
    expect(balance.meters).toEqual([
      { meter: "ai_tokens", quantity: 1500, credits: 3 },
    ]);
  });

  it("lists grants and history", async () => {
    const { calls, credits } = base({
      list_credit_grants: () => [GRANT],
      list_credit_transactions: () => [TX],
    });

    const grants = await credits.grants({ includeClosed: true }).orThrow();

    const history = await credits
      .history({ limit: 20, before: Temporal.Instant.from(AT) })
      .orThrow();

    expect(grants[0]?.id).toBe(GRANT_ID);
    expect(history[0]?.amount).toBe(-3);
    expect(history[0]?.grantId).toBeUndefined();
    expect(calls).toEqual([
      ["list_credit_grants", { tenant: "org-1", include_closed: true }],
      [
        "list_credit_transactions",
        { tenant: "org-1", max_rows: 20, before: AT },
      ],
    ]);
  });

  it("manages the threshold, rates and allowances", async () => {
    const RATE = {
      meter: "ai_tokens",
      credits: 2,
      per: 1000,
      unit: "token",
      label: "AI tokens",
      updatedAt: AT,
    };

    const ALLOWANCE = {
      id: GRANT_ID,
      organizationId: null,
      plan: "pro",
      amount: 500,
      period: "billing",
      createdAt: AT,
      updatedAt: AT,
    };

    const { calls, credits } = base({
      set_credit_threshold: () => ({
        threshold: 10,
        balance: 75.5,
        updatedAt: AT,
      }),
      set_credit_rate: () => RATE,
      list_credit_rates: () => [RATE],
      delete_credit_rate: () => true,
      set_credit_allowance: () => ALLOWANCE,
      list_credit_allowances: () => [ALLOWANCE],
      delete_credit_allowance: () => true,
    });

    expect(
      await credits.setThreshold({ threshold: 10 }).orThrow(),
    ).toMatchObject({ threshold: 10, balance: 75.5 });
    expect(
      (
        await credits
          .setRate({ meter: "ai_tokens", credits: 2, per: 1000 })
          .orThrow()
      ).per,
    ).toBe(1000);
    expect(await credits.rates().orThrow()).toHaveLength(1);
    expect(await credits.deleteRate("ai_tokens").orThrow()).toBe(true);

    const allowance = await credits
      .setAllowance({ plan: "pro", amount: 500 })
      .orThrow();

    expect(allowance.organizationId).toBeUndefined();
    expect((await credits.allowances().orThrow())[0]?.plan).toBe("pro");
    expect(await credits.deleteAllowance({ plan: "pro" }).orThrow()).toBe(true);
    expect(calls[1]?.[1]).toEqual({
      meter: "ai_tokens",
      credits: 2,
      per: 1000,
      unit: null,
      label: null,
      expected_version: null,
    });
    expect(calls[4]?.[1]).toEqual({
      tenant: null,
      plan: "pro",
      amount: 500,
      period: "billing",
      expected_version: null,
    });
  });

  it("sends the expectedVersion of the threshold, a rate and an allowance", async () => {
    const version = Temporal.Instant.from(AT);

    const { calls, credits } = base({
      set_credit_threshold: () => ({
        threshold: 10,
        balance: 75.5,
        updatedAt: AT,
      }),
      set_credit_rate: () => ({
        meter: "ai_tokens",
        credits: 2,
        per: 1,
        updatedAt: AT,
      }),
      set_credit_allowance: () => ({
        id: GRANT_ID,
        plan: "pro",
        amount: 500,
        period: "billing",
        createdAt: AT,
        updatedAt: AT,
      }),
    });

    const account = await credits
      .setThreshold({ threshold: 10, expectedVersion: version })
      .orThrow();

    await credits
      .setRate({ meter: "ai_tokens", credits: 2, expectedVersion: version })
      .orThrow();
    await credits
      .setAllowance({ plan: "pro", amount: 500, expectedVersion: version })
      .orThrow();

    expect(account.updatedAt.equals(version)).toBe(true);
    expect(calls.map(([, args]) => args["expected_version"])).toEqual([
      version.toString(),
      version.toString(),
      version.toString(),
    ]);
  });

  it("needs the idempotency option for an idempotencyKey", async () => {
    const { calls, credits } = base({});

    const result = await credits.setRate({
      meter: "ai_tokens",
      credits: 2,
      idempotencyKey: "rate-1",
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "IDEMPOTENCY_NOT_CONFIGURED",
    );
    expect(calls).toEqual([]);
  });

  it("rejects a malformed row", async () => {
    const { credits } = base({
      credit_balance: () => ({ organizationId: "org-1", balance: "x" }),
    });

    const result = await credits.balance();

    expect(result.ok).toBe(false);
  });

  it("describes the block and its events", () => {
    expect(creditsBlock.name).toBe("credits");
    expect(creditsEvents.types).toContain("credit_account.low_balance_reached");
  });
});
