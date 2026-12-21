import { describe, expect, expectTypeOf, it, vi } from "vitest";

import type { Executor } from "../../src/core/executor.ts";
import type { BlockFunctionArguments } from "../../src/sql/block-function-args.generated.ts";

import { createQuotes } from "../../src/blocks/quotes/index.ts";
import { money } from "../../src/commerce/money.ts";
import { dbTransport, rpcTransport } from "../../src/core/block-transport.ts";
import { describeBlockCall } from "../../src/core/describe-block-call.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";

const input = {
  title: "Rollout",
  validUntil: Temporal.PlainDate.from("2026-12-31"),
  depositAmount: money(750n, "EUR"),
  pricesIncludeTax: true,
} as const;

const describeUpdate = () =>
  describeBlockCall({
    build: (options) => createQuotes(options),
    fn: "update_quote",
    run: (quotes) => quotes.update({ quoteId: "q1", input }),
  });

describe("describeBlockCall", () => {
  it("returns the call a block method makes in wire form", async () => {
    expect(await describeUpdate()).toEqual({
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
            pricesIncludeTax: true,
          },
        },
      },
      error: null,
    });
  });

  it("describes what rpcTransport sends over the Data API", async () => {
    const rpc = vi.fn((_fn: string, _args: object) =>
      Promise.resolve({ data: null, error: null }),
    );

    const schema = vi.fn((_name: string) => ({ rpc }));

    // SAFETY: rpcTransport only calls schema(name).rpc(fn, args).
    const client = { schema } as unknown as Parameters<typeof rpcTransport>[0];

    await createQuotes({ transport: rpcTransport(client) }).update({
      quoteId: "q1",
      input,
    });

    const described = await describeUpdate();

    expect({
      schema: schema.mock.calls[0]?.[0],
      fn: rpc.mock.calls[0]?.[0],
      args: rpc.mock.calls[0]?.[1],
    }).toEqual(described.data);
  });

  it("describes what dbTransport sends through a Db's executor", async () => {
    const rpc = vi.fn(
      (_fn: string, _args: object, _options: { schema?: string }) =>
        Promise.resolve({ ok: true as const, data: null }),
    );

    // SAFETY: dbTransport only calls the executor's rpc.
    const executor = { name: "fake", rpc } as unknown as Executor;

    await createQuotes({
      transport: dbTransport({ $executor: executor }),
    }).update({ quoteId: "q1", input });

    const described = await describeUpdate();

    expect({
      schema: rpc.mock.calls[0]?.[2].schema,
      fn: rpc.mock.calls[0]?.[0],
      args: rpc.mock.calls[0]?.[1],
    }).toEqual(described.data);
  });

  it("returns the error of input the method refuses", async () => {
    const described = await describeBlockCall({
      build: (options) => createQuotes(options),
      fn: "update_quote",
      run: (quotes) =>
        quotes.update({ quoteId: "q1", input: { currency: "ZZZ" } }),
    });

    expect(described.ok).toBe(false);
    expect(described.error?.kind).not.toBe("unsupported");
  });

  it("fails with unsupported when the method makes no call", async () => {
    const described = await describeBlockCall({
      build: () => ({ noop: () => AsyncResult.ok(undefined) }),
      fn: "update_quote",
      run: (client) => client.noop(),
    });

    expect(described.error).toMatchObject({ kind: "unsupported" });
  });

  it("fails with unsupported when the method calls another function first", async () => {
    const described = await describeBlockCall({
      build: (options) => createQuotes(options),
      fn: "update_quote",
      run: (quotes) => quotes.get("q1"),
    });

    expect(described.error).toMatchObject({
      kind: "unsupported",
      message: "The block method calls get_quote first, not update_quote",
    });
  });

  it("fails with unsupported when the method makes more than one call", async () => {
    const described = await describeBlockCall({
      build: ({ transport }) => ({
        twice: () =>
          AsyncResult.from(async () => {
            await transport
              .call("s", "get_quote", { quote: "q1" })
              .catch(() => null);
            await transport
              .call("s", "get_quote", { quote: "q2" })
              .catch(() => null);

            return {
              ok: false as const,
              data: null,
              error: dbError("unexpected", "x"),
            };
          }),
      }),
      fn: "get_quote",
      run: (client) => client.twice(),
    });

    expect(described.error).toMatchObject({ kind: "unsupported" });
  });

  it("returns a run that throws as an error instead of rejecting", async () => {
    const described = await describeBlockCall({
      build: () => ({}),
      fn: "update_quote",
      run: () => {
        throw new Error("boom");
      },
    });

    expect(described.error).toMatchObject({
      kind: "unexpected",
      message: "boom",
    });
  });

  it("types the arguments from the function's SQL signature", async () => {
    const described = await describeUpdate();

    expectTypeOf(described.data?.args).toEqualTypeOf<
      BlockFunctionArguments["update_quote"] | undefined
    >();

    expect(described.data?.args.attrs).toMatchObject({ title: "Rollout" });
  });

  it("refuses Storage calls", async () => {
    const described = await describeBlockCall({
      build: ({ storage }) => ({
        upload: () =>
          AsyncResult.from(async () => {
            await storage.from("files").upload("a.txt", "x");

            return { ok: true as const, data: null, error: null };
          }),
      }),
      fn: "get_quote",
      run: (client) => client.upload(),
    });

    expect(described.error).toMatchObject({ kind: "unexpected" });
  });
});
