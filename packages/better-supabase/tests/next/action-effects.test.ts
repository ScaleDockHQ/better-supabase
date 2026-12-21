import { describe, expect, it, vi } from "vitest";

import { applyActionEffects } from "../../src/next/action-effects.ts";

const mocks = vi.hoisted(() => ({ refresh: vi.fn<() => void>() }));

vi.mock(import("next/cache.js"), () => ({ refresh: mocks.refresh }));

describe("applyActionEffects", () => {
  it("expires the table tags, the computed tags, then refreshes", async () => {
    const expire = vi.fn<(tags: readonly string[]) => void>();
    mocks.refresh.mockClear();

    await applyActionEffects(
      {
        invalidates: ["customers"],
        tags: ({ tenant, data }) => [`agenda:${tenant}:${String(data)}`],
        refresh: true,
      },
      { tenant: "org-1", input: {}, data: "a1" },
      expire,
    );

    expect(expire.mock.calls[0]?.[0]).toContain("bsb:customers@*");
    expect(expire).toHaveBeenNthCalledWith(2, ["agenda:org-1:a1"]);
    expect(mocks.refresh).toHaveBeenCalledOnce();
  });

  it("awaits async tag expiry before calling refresh", async () => {
    const order: string[] = [];
    const gate = Promise.withResolvers<void>();
    mocks.refresh.mockReset();
    mocks.refresh.mockImplementation(() => {
      order.push("refresh");
    });

    const pending = applyActionEffects(
      { invalidates: ["customers"], refresh: true },
      { tenant: "org-1", input: {}, data: "a1" },
      async () => {
        await gate.promise;
        order.push("expired");
      },
    );

    await Promise.resolve();

    expect(order).toEqual([]);

    gate.resolve();
    await pending;

    expect(order).toEqual(["expired", "refresh"]);
  });

  it("does nothing without options", async () => {
    const expire = vi.fn<(tags: readonly string[]) => void>();
    mocks.refresh.mockClear();
    await applyActionEffects(
      {},
      { tenant: undefined, input: {}, data: 1 },
      expire,
    );

    expect(expire).not.toHaveBeenCalled();
    expect(mocks.refresh).not.toHaveBeenCalled();
  });
});
