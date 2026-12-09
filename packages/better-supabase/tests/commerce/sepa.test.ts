import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  sepaPreNotificationDate,
  sepaRefundDeadline,
  sepaRefundRights,
  sepaSequenceType,
} from "../../src/commerce/index.ts";

describe("SEPA mandate rules", () => {
  it("picks the sequence type", () => {
    expect(sepaSequenceType({ collected: 0 })).toBe("FRST");
    expect(sepaSequenceType({ collected: 3 })).toBe("RCUR");
    expect(sepaSequenceType({ collected: 3, final: true })).toBe("FNAL");
    expect(sepaSequenceType({ collected: 0, final: true })).toBe("FRST");
    expect(sepaSequenceType({ collected: 0, oneOff: true })).toBe("OOFF");
  });

  it("counts 14 days of pre-notification by default", () => {
    const day = Temporal.PlainDate.from("2026-11-20");

    expect(sepaPreNotificationDate(day).toString()).toBe("2026-11-06");
    expect(sepaPreNotificationDate(day, 2).toString()).toBe("2026-11-18");
  });

  it("gives Core debits 8 weeks and 13 months and B2B none", () => {
    const day = Temporal.PlainDate.from("2026-11-20");

    expect(sepaRefundRights("sepa_core")).toEqual({
      authorizedWeeks: 8,
      unauthorizedMonths: 13,
    });
    expect(sepaRefundRights("sepa_b2b")).toEqual({
      authorizedWeeks: undefined,
      unauthorizedMonths: undefined,
    });
    expect(sepaRefundDeadline("sepa_core", day, "authorized")?.toString()).toBe(
      "2027-01-15",
    );
    expect(
      sepaRefundDeadline("sepa_core", day, "unauthorized")?.toString(),
    ).toBe("2027-12-20");
    expect(sepaRefundDeadline("sepa_b2b", day, "authorized")).toBeUndefined();
    expect(sepaRefundDeadline("sepa_b2b", day, "unauthorized")).toBeUndefined();
  });
});
