import { describe, expect, it } from "vitest";

import { mapLimit } from "../../src/core/map-limit.ts";

const tick = (ms = 1): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

describe("mapLimit", () => {
  it("keeps at most `limit` calls in flight and the results in input order", async () => {
    let inFlight = 0;
    let peak = 0;

    const results = await mapLimit([5, 1, 4, 2, 3, 0], 2, async (ms, index) => {
      inFlight += 1;
      peak = Math.max(peak, inFlight);
      await tick(ms);
      inFlight -= 1;

      return `${String(index)}:${String(ms)}`;
    });

    expect(peak).toBe(2);
    expect(results).toEqual(["0:5", "1:1", "2:4", "3:2", "4:3", "5:0"]);
  });

  it("rejects with the first rejection and starts no further item", async () => {
    const started: number[] = [];

    const run = mapLimit([0, 1, 2, 3, 4], 2, async (item) => {
      started.push(item);
      await tick();

      if (item === 1) {
        throw new Error("one");
      }

      return item;
    });

    await expect(run).rejects.toThrow("one");

    await tick(5);

    expect(started).toEqual([0, 1, 2]);
  });

  it("returns an empty array without calling `fn`", async () => {
    await expect(
      mapLimit([], 3, () => Promise.reject(new Error("called"))),
    ).resolves.toEqual([]);
  });

  it("treats a limit below one as one", async () => {
    let inFlight = 0;
    let peak = 0;

    await mapLimit([1, 2, 3], 0, async () => {
      inFlight += 1;
      peak = Math.max(peak, inFlight);
      await tick();
      inFlight -= 1;
    });

    expect(peak).toBe(1);
  });
});
