import { describe, expect, it } from "vitest";

import { presenceThrottle } from "../../src/realtime/presence-throttle.ts";

function clock() {
  let time = 0;
  const timers: { at: number; run: () => void }[] = [];

  return {
    now: () => time,
    setTimer: (run: () => void, ms: number) => {
      const timer = { at: time + ms, run };
      timers.push(timer);

      return timer;
    },
    clearTimer: (timer: unknown) => {
      const at = timers.indexOf(timer as (typeof timers)[number]);

      if (at !== -1) {
        timers.splice(at, 1);
      }
    },
    advance: (ms: number) => {
      time += ms;

      for (const timer of timers.filter((each) => each.at <= time)) {
        timers.splice(timers.indexOf(timer), 1);
        timer.run();
      }
    },
  };
}

describe("presenceThrottle", () => {
  it("sends five calls at once and folds the rest into one trailing call", async () => {
    const time = clock();
    const throttle = presenceThrottle(time);
    const sent: number[] = [];

    const track = (state: number) =>
      throttle(async () => {
        sent.push(state);

        return `ok ${String(state)}`;
      });

    const first = await Promise.all([1, 2, 3, 4, 5].map(track));

    expect(first).toEqual(["ok 1", "ok 2", "ok 3", "ok 4", "ok 5"]);

    const late = [6, 7, 8].map(track);

    time.advance(29_999);

    expect(sent).toEqual([1, 2, 3, 4, 5]);

    time.advance(1);

    expect(await Promise.all(late)).toEqual(["ok 8", "ok 8", "ok 8"]);
    expect(sent).toEqual([1, 2, 3, 4, 5, 8]);
  });

  it("never sends more than the limit inside any window", async () => {
    const time = clock();
    const throttle = presenceThrottle({ ...time, limit: 2, windowMs: 1000 });
    const at: number[] = [];

    for (let step = 0; step < 40; step += 1) {
      void throttle(async () => {
        at.push(time.now());
      });
      time.advance(100);
    }

    time.advance(2000);

    for (const sentAt of at) {
      expect(
        at.filter((other) => other > sentAt - 1000 && other <= sentAt).length,
      ).toBeLessThanOrEqual(2);
    }

    expect(at.length).toBeGreaterThan(2);
  });

  it("rejects every folded caller when the sent call fails", async () => {
    const time = clock();
    const throttle = presenceThrottle({ ...time, limit: 1 });

    await throttle(async () => "ok");

    const folded = [
      throttle(async () => "first"),
      throttle(async () => {
        throw new Error("closed");
      }),
    ];

    time.advance(30_000);

    await expect(Promise.all(folded)).rejects.toThrow("closed");
  });
});
