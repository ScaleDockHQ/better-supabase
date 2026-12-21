import { describe, expect, it, vi } from "vitest";

import { createQuotes } from "../../src/blocks/quotes/index.ts";
import { money } from "../../src/commerce/money.ts";
import { planBlockCall } from "../../src/core/block-plan.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";

describe("planBlockCall", () => {
  it("returns the call a block method would make in wire form", async () => {
    const plan = await planBlockCall(
      (transport) => createQuotes({ transport }),
      (quotes) =>
        quotes.update({
          quoteId: "q1",
          input: {
            title: "Rollout",
            validUntil: Temporal.PlainDate.from("2026-12-31"),
            depositAmount: money(750n, "EUR"),
          },
        }),
    );

    expect(plan).toEqual({
      ok: true,
      data: {
        schema: "better_supabase",
        fn: "update_quote",
        args: {
          quote: "q1",
          attrs: {
            title: "Rollout",
            validUntil: "2026-12-31",
            depositAmount: "750",
          },
        },
      },
      error: null,
    });
  });

  it("plans the same arguments the method sends", async () => {
    const sent = vi.fn((_schema: string, _fn: string, _args: object) =>
      Promise.resolve({}),
    );

    const input = {
      currency: "EUR",
      pricesIncludeTax: true,
      depositAmount: null,
    } as const;

    await createQuotes({ transport: { call: sent } }).update({
      quoteId: "q1",
      input,
    });

    const plan = await planBlockCall(
      (transport) => createQuotes({ transport }),
      (quotes) => quotes.update({ quoteId: "q1", input }),
    );

    expect(plan.data?.args).toEqual(sent.mock.calls[0]?.[2]);
  });

  it("returns the error of input the method refuses", async () => {
    const plan = await planBlockCall(
      (transport) => createQuotes({ transport }),
      (quotes) => quotes.update({ quoteId: "q1", input: { currency: "ZZZ" } }),
    );

    expect(plan.ok).toBe(false);
    expect(plan.error?.kind).not.toBe("unsupported");
  });

  it("fails with unsupported when the method makes no call", async () => {
    const plan = await planBlockCall(
      () => ({ noop: () => AsyncResult.ok(undefined) }),
      (client) => client.noop(),
    );

    expect(plan.error).toMatchObject({ kind: "unsupported" });
  });

  it("keeps the first call of a method that makes several", async () => {
    const plan = await planBlockCall(
      (transport) => ({
        twice: () =>
          AsyncResult.from(async () => {
            await transport.call("s", "first", { a: 1 }).catch(() => null);
            await transport.call("s", "second", { b: 2 }).catch(() => null);

            return {
              ok: false as const,
              data: null,
              error: dbError("unexpected", "x"),
            };
          }),
      }),
      (client) => client.twice(),
    );

    expect(plan.data).toEqual({ schema: "s", fn: "first", args: { a: 1 } });
  });
});
