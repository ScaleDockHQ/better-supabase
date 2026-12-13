import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import { resolutionMinutes } from "../src/sla-durations.ts";
import { cannedTransport } from "./helpers.ts";

describe("resolutionMinutes", () => {
  it("reports the actual and the adjusted time", async () => {
    const transport = cannedTransport({
      sla_clocks_of: () => [
        {
          id: "c1",
          subject_type: "ticket",
          subject_id: "t1",
          metric: "resolution",
          state: "met",
          started_at: "2026-10-15T09:00:00Z",
          due_at: "2026-10-16T09:00:00Z",
          met_at: "2026-10-15T13:00:00Z",
          elapsedSeconds: 14_400,
          pausedSeconds: 3600,
        },
      ],
    });

    expect(await resolutionMinutes(transport, "t1")).toEqual({
      actual: 240,
      adjusted: 180,
    });
  });
});
