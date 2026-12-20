import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import {
  additionalDataOf,
  defineOperationHooks,
  startOperation,
} from "../../src/core/block-operations.ts";
import { dbError } from "../../src/core/errors.ts";

interface Hooks {
  readonly stepped: { readonly id: string; readonly tags: string[] };
  readonly done: { readonly id: string };
}

const logger = { debug: vi.fn(), info: vi.fn(), warn: vi.fn(), error: vi.fn() };

const start = (hooks: Parameters<typeof startOperation<Hooks>>[0]) =>
  startOperation<Hooks>(hooks, { block: "demo", operation: "run", logger });

describe("startOperation", () => {
  it("passes when no handler is set", async () => {
    const operation = start(undefined);

    expect((await operation.hook("done", { id: "1" })).ok).toBe(true);
    expect(operation.additionalData).toEqual({});
  });

  it("runs a function handler with a copy of the data and the context", async () => {
    const run = vi.fn((data: Hooks["stepped"], _context: unknown) => {
      data.tags.push("changed");
    });

    const operation = startOperation<Hooks>(
      defineOperationHooks({ stepped: run }),
      { block: "demo", operation: "run", additionalData: { note: "hi" } },
    );

    const data = { id: "1", tags: ["a"] };

    expect((await operation.hook("stepped", data)).ok).toBe(true);
    expect(data.tags).toEqual(["a"]);
    expect(run.mock.calls[0]?.[1]).toEqual({
      additionalData: { note: "hi" },
      info: { block: "demo", operation: "run", hook: "stepped" },
    });
  });

  it("rolls back in reverse order when a hook returns an error, skipping its own compensation", async () => {
    const order: string[] = [];

    const operation = start({
      apiVersion: 1,
      stepped: {
        run: () => {
          order.push("stepped ran");
        },
        compensate: () => {
          order.push("stepped compensated");
        },
      },
      done: {
        run: () => dbError("forbidden", "no"),
        compensate: () => {
          order.push("done compensated");
        },
      },
    });

    operation.compensate("first", () => order.push("first undone"));

    expect((await operation.hook("stepped", { id: "1", tags: [] })).ok).toBe(
      true,
    );

    operation.compensate("second", () => {
      throw new Error("boom");
    });

    const result = await operation.hook("done", { id: "1" });

    expect(!result.ok && result.error.kind).toBe("forbidden");
    expect(order).toEqual([
      "stepped ran",
      "stepped compensated",
      "first undone",
    ]);
    expect(logger.error).toHaveBeenCalledOnce();
  });

  it("turns a throwing hook into an unexpected error and rolls back", async () => {
    const undo = vi.fn();

    const operation = start({
      done: () => {
        throw new Error("bad");
      },
    });

    operation.compensate("step", undo);

    const result = await operation.hook("done", { id: "1" });

    expect(!result.ok && result.error).toMatchObject({
      kind: "unexpected",
      hint: "OPERATION_HOOK_THREW",
      details: "bad",
    });
    expect(undo).toHaveBeenCalledOnce();
  });

  it("describes a thrown non-error", async () => {
    const operation = start({
      done: () => {
        // oxlint-disable-next-line only-throw-error -- the test throws a string on purpose.
        throw "plain";
      },
    });

    const result = await operation.hook("done", { id: "1" });

    expect(!result.ok && result.error.details).toBe("plain");
  });

  it("fail rolls back and returns the error once", async () => {
    const undo = vi.fn();
    const operation = start(undefined);

    operation.compensate("step", undo);

    const first = await operation.fail(dbError("conflict", "x"));
    await operation.fail(dbError("conflict", "y"));

    expect(!first.ok && first.error.kind).toBe("conflict");
    expect(undo).toHaveBeenCalledOnce();
  });

  it("refuses hooks that target another API", () => {
    expect(() =>
      // SAFETY: the test builds a hook set for a future API on purpose.
      start({ apiVersion: 2 } as never),
    ).toThrow("supports 1");
  });
});

describe("additionalDataOf", () => {
  it("passes data through without a schema", async () => {
    expect(await additionalDataOf(undefined, { a: 1 })).toMatchObject({
      ok: true,
      data: { a: 1 },
    });
  });

  it("validates against a schema and defaults to an empty object", async () => {
    const schema = v.object({ note: v.optional(v.string()) });

    expect(await additionalDataOf(schema, undefined)).toMatchObject({
      ok: true,
      data: {},
    });

    const bad = await additionalDataOf(schema, { note: 1 });

    expect(!bad.ok && bad.error.kind).toBe("validation");
  });
});
