import "temporal-polyfill/global";
import { describe, expect, it } from "vitest";

import {
  metricPanelState,
  reportPanelState,
} from "../src/report-empty-states.ts";
import { cannedTransport } from "./helpers.ts";

const RUN = {
  entity: "invoice",
  columns: [],
  cells: [],
  totals: { count: 0 },
  rowCount: 0,
  truncated: false,
};

const definition = { entity: "invoice", measures: [{ agg: "count" }] } as const;

describe("dashboard empty states", () => {
  it("tells no data apart from filters that exclude everything", async () => {
    const answers = ["no_rows", "filtered", null];

    const transport = cannedTransport({
      run_report: () => ({ ...RUN, empty: answers.shift() }),
    });

    const states = [
      await reportPanelState(transport, "org", definition),
      await reportPanelState(transport, "org", definition),
      await reportPanelState(transport, "org", definition),
    ];

    expect(states.map((state) => state.kind)).toEqual([
      "no-data",
      "filtered",
      "ready",
    ]);
  });

  it("shows a pending rollup as preparing and starts the backfill", async () => {
    const transport = cannedTransport({
      metric_status: () => ({
        metric: "orders",
        rolledUp: true,
        oldestRow: "2026-01-01T00:00:00Z",
        oldestPoint: null,
        newestPoint: null,
        pending: true,
      }),
    });

    const service = cannedTransport({
      metrics_backfill: () => ({ rows: 30, complete: true, metrics: [] }),
    });

    const state = await metricPanelState(transport, service, "org", "orders");

    expect(state).toEqual({ kind: "preparing" });
    expect(service.calls[0]?.[1]).toMatchObject({
      p_metric: "orders",
      p_tenant: "org",
    });
  });
});
