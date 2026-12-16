import { describe, expect, it } from "vitest";

import { createObservations } from "../../../src/blocks/observations/index.ts";

function client(answer: unknown) {
  const calls: [string, unknown][] = [];

  return {
    calls,
    telemetry: createObservations({
      transport: {
        async call(_schema, fn, args) {
          calls.push([fn, args]);

          return answer;
        },
      },
    }).telemetry,
  };
}

const SERIES = {
  organizationId: "org-1",
  device: "pump-1",
  metric: "temperature",
  since: Temporal.Instant.from("2026-01-01T00:00:00Z"),
} as const;

describe("observations.telemetry", () => {
  it("ingests a batch", async () => {
    const { telemetry, calls } = client({
      inserted: 1,
      duplicates: 2,
      skipped: 3,
      replayed: false,
    });

    const result = await telemetry
      .ingest({
        organizationId: "org-1",
        batchKey: "b-1",
        points: [
          {
            device: "pump-1",
            metric: "temperature",
            value: 1.5,
            at: new Date(0),
          },
        ],
      })
      .orThrow();

    expect(result).toStrictEqual({
      inserted: 1,
      duplicates: 2,
      skipped: 3,
      replayed: false,
    });
    expect(calls).toStrictEqual([
      [
        "ingest_telemetry",
        {
          tenant: "org-1",
          batch_key: "b-1",
          points: [
            {
              device: "pump-1",
              metric: "temperature",
              value: 1.5,
              at: "1970-01-01T00:00:00.000Z",
            },
          ],
        },
      ],
    ]);
  });

  it("reads the latest values, the points and the buckets", async () => {
    const at = "2026-01-01T10:00:00+00:00";

    const latest = client([
      { device: "pump-1", metric: "temperature", value: 2, at },
    ]);

    const values = await latest.telemetry
      .latest({ organizationId: "org-1" })
      .orThrow();

    expect(values[0]?.at.toString()).toBe("2026-01-01T10:00:00Z");

    const series = client([{ at, value: 2 }]);

    expect((await series.telemetry.series(SERIES).orThrow())[0]?.value).toBe(2);
    expect(series.calls[0]?.[1]).toStrictEqual({
      tenant: "org-1",
      device: "pump-1",
      metric: "temperature",
      since: "2026-01-01T00:00:00Z",
      bucket: null,
      limit: 1000,
    });

    const buckets = client([{ bucket: at, count: 2, min: 1, max: 3, avg: 2 }]);

    expect(
      (
        await buckets.telemetry
          .buckets({ ...SERIES, until: SERIES.since, bucket: "hour", limit: 5 })
          .orThrow()
      )[0],
    ).toMatchObject({ count: 2, min: 1, max: 3, avg: 2 });
    expect(buckets.calls[0]?.[1]).toMatchObject({
      bucket: "hour",
      limit: 5,
      until: "2026-01-01T00:00:00Z",
    });
  });
});
