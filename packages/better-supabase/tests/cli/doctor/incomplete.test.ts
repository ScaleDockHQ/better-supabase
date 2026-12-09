import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import {
  incompleteFinding,
  stoppedProbe,
} from "../../../src/cli/doctor/incomplete.ts";
import { resolveConfig } from "../../../src/config/index.ts";

const config = (strict: boolean): Pick<DoctorContext, "config"> => ({
  config: resolveConfig({ tooling: { doctor: { strict } } }, "/project"),
});

const probe = {
  entries: [],
  settled: 2,
  total: 5,
  trials: 3,
  baseMs: 1500,
  elapsedMs: 20_400,
  verdicts: { equal: 0, differs: 0, unknown: 5 },
};

describe("stoppedProbe", () => {
  it("says nothing when the probe decided every entry", () => {
    expect(stoppedProbe({ ...probe, settled: 5 }, 20_000)).toEqual([]);
  });

  it("names the time limit and the entries it decided", () => {
    const [input] = stoppedProbe({ ...probe, stopped: "time" }, 20_000);

    expect(input?.message).toContain(
      "BS427 decided 2 of the 5 block and record type entries in 3 trial renders (20.4 s, 1.5 s of it on the first render) before its 20.0 s limit",
    );
    expect(input?.incomplete).toEqual({
      check: "BS427",
      reason: "time-limit",
      checked: 2,
      total: 5,
    });
  });

  it("names the render limit", () => {
    const [input] = stoppedProbe(
      { ...probe, trials: 400, stopped: "renders" },
      20_000,
    );

    expect(input?.message).toContain("its limit of 400 trial renders");
    expect(input?.incomplete?.reason).toBe("work-limit");
  });

  it("says when the first render took the whole budget", () => {
    const [input] = stoppedProbe(
      {
        ...probe,
        settled: 0,
        trials: 0,
        baseMs: 64_000,
        elapsedMs: 64_000,
        stopped: "time",
      },
      20_000,
    );

    expect(input?.message).toContain(
      "BS427 spent 64.0 s on the first render of the blocks, past its 20.0 s limit (tooling.doctor.probeBudgetMs), so it tried none of the 5",
    );
    expect(input?.incomplete?.checked).toBe(0);
  });
});

describe("stoppedProbe with entries decided by their fallback", () => {
  const decided = {
    ...probe,
    settled: 3,
    verdicts: { equal: 0, differs: 2, unknown: 3 },
  };

  it("counts them among the decided entries and says how many", () => {
    const [input] = stoppedProbe({ ...decided, stopped: "time" }, 20_000);

    expect(input?.message).toContain(
      "BS427 decided 3 of the 5 block and record type entries (2 of them by the fallback the first render read them with) in 3 trial renders",
    );
    expect(input?.message).toContain(
      "so it does not know whether the other 2 repeat a default",
    );
    expect(input?.incomplete?.checked).toBe(3);
  });

  it("names them when the first render took the whole budget", () => {
    const [input] = stoppedProbe(
      { ...decided, settled: 2, trials: 0, stopped: "time" },
      20_000,
    );

    expect(input?.message).toContain(
      "so it ran no trial render and decided 2 of the 5 block and record type entries by the fallback that render read them with, so it does not know whether the other 3 repeat a default",
    );
    expect(input?.incomplete?.checked).toBe(2);
  });
});

describe("incompleteFinding", () => {
  const input = {
    message: "did not finish",
    incomplete: { check: "BS431", reason: "timeout" as const },
  };

  it("is info with the rule's code as the target", () => {
    expect(
      incompleteFinding({ code: "BS431" }, input, config(false), "https://x"),
    ).toMatchObject({
      code: "BS252",
      severity: "info",
      target: "BS431",
      help: "https://x#bs252",
    });
  });

  it("is an error under strict, after the input's own target", () => {
    expect(
      incompleteFinding(
        { code: "BS431" },
        { ...input, target: ".env:SUPABASE_URL" },
        config(true),
        "https://x",
      ),
    ).toMatchObject({ severity: "error", target: "BS431:.env:SUPABASE_URL" });
  });
});
