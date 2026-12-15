import "temporal-polyfill/global";
import { money } from "better-supabase/commerce";
import { describe, expect, it } from "vitest";

import { onStorno, paymentsWithMandates } from "../src/mandate-retries.ts";

describe("mandate retries", () => {
  it("asks the database to retry a storno for a short balance", async () => {
    const calls: [string, unknown][] = [];

    const payments = paymentsWithMandates(
      {
        call: (_schema, fn, args) => {
          calls.push([fn, args]);

          return Promise.reject(new Error("stop"));
        },
      },
      "org-1",
    );

    const result = await onStorno(payments, "m1", "i1", money(2500n, "EUR"));

    expect(result.ok).toBe(false);
    expect(calls[0]).toEqual([
      "reverse_payment_mandate_collection",
      { mandate_id: "m1", reversed_on: null, retryable: true },
    ]);
  });
});
