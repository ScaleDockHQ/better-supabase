import { describe, expect, it } from "vitest";

import {
  createFakeBusinessRegistry,
  createFakeCreditScoreNotifier,
  createFakeCreditScores,
  diffRegistryRecords,
  monitorCreditScore,
  refreshBusinessRegistry,
} from "../../../src/blocks/enrichment/index.ts";

const BEFORE = {
  registrationNumber: "12345678",
  name: "Acme BV",
  address: { street: "Dam 1", postalCode: "1012 JS", city: "Amsterdam" },
  sbiCodes: ["62010"],
  status: "active",
} as const;

describe("business registry refresh", () => {
  it("returns the diff of name, address and SBI code", async () => {
    const registry = createFakeBusinessRegistry([
      {
        ...BEFORE,
        name: "Acme Holding BV",
        address: { ...BEFORE.address, city: "Utrecht" },
        sbiCodes: ["62010", "62020"],
      },
    ]);

    const refreshed = await refreshBusinessRegistry({
      port: registry,
      registrationNumber: "12345678",
      current: BEFORE,
    }).orThrow();

    expect(refreshed.changes.map((each) => each.field)).toEqual([
      "name",
      "address.city",
      "sbiCodes",
    ]);
    expect(refreshed.closed).toBe(false);
    expect(registry.lookups).toEqual(["12345678"]);
  });

  it("flags a business that closed, once", async () => {
    const registry = createFakeBusinessRegistry([
      { ...BEFORE, status: "closed", closedOn: "2026-02-01" },
    ]);

    const first = await refreshBusinessRegistry({
      port: registry,
      registrationNumber: "12345678",
      current: BEFORE,
    }).orThrow();

    const again = await refreshBusinessRegistry({
      port: registry,
      registrationNumber: "12345678",
      current: first.record,
    }).orThrow();

    expect(first.newlyClosed).toBe(true);
    expect(first.changes).toEqual([
      { field: "status", before: "active", after: "closed" },
    ]);
    expect(again.closed).toBe(true);
    expect(again.newlyClosed).toBe(false);
    expect(again.changes).toEqual([]);
  });

  it("fails for a number the registry does not know", async () => {
    const result = await refreshBusinessRegistry({
      port: createFakeBusinessRegistry(),
      registrationNumber: "00000000",
    });

    expect(result.ok).toBe(false);
  });

  it("treats a first record as all new", () => {
    expect(
      diffRegistryRecords(undefined, BEFORE).map((each) => each.field),
    ).toContain("name");
  });
});

describe("credit score monitoring", () => {
  it("notifies when the score drops by the threshold", async () => {
    const scores = createFakeCreditScores({ "12345678": 70 });
    const notifier = createFakeCreditScoreNotifier();

    const small = await monitorCreditScore({
      port: scores,
      notifier,
      registrationNumber: "12345678",
      threshold: 15,
      previous: 80,
    }).orThrow();

    expect(small.alert).toBeUndefined();
    expect(notifier.alerts).toHaveLength(0);

    scores.set({
      registrationNumber: "12345678",
      score: 60,
      scoredAt: "2026-03-01T00:00:00Z",
    });

    const big = await monitorCreditScore({
      port: scores,
      notifier,
      registrationNumber: "12345678",
      threshold: 15,
      previous: 80,
    }).orThrow();

    expect(big.alert).toMatchObject({ previous: 80, current: 60, drop: 20 });
    expect(big.next).toBe(60);
    expect(notifier.alerts).toHaveLength(1);
  });

  it("only reports the score without a previous one, and refuses a bad threshold", async () => {
    const scores = createFakeCreditScores({ a: 50 });
    const notifier = createFakeCreditScoreNotifier();

    const first = await monitorCreditScore({
      port: scores,
      notifier,
      registrationNumber: "a",
      threshold: 5,
    }).orThrow();

    expect(first.next).toBe(50);
    expect(notifier.alerts).toHaveLength(0);
    expect(
      (
        await monitorCreditScore({
          port: scores,
          notifier,
          registrationNumber: "a",
          threshold: 0,
        })
      ).ok,
    ).toBe(false);
  });
});
