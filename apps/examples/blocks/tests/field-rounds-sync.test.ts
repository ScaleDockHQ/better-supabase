import type { Inspections } from "better-supabase/blocks/inspections";
import type { Maintenance } from "better-supabase/blocks/maintenance";
import type { CrudEntryLike } from "better-supabase/powersync";

import { dbError, err, ok } from "better-supabase";
import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  inspectionVisitRoutes,
  maintenanceRoundRoutes,
} from "../src/field-rounds-sync.ts";

type RoundInput = Parameters<
  Maintenance["recordCalibration" | "recordReading"]
>[0];

type VisitInput = Parameters<Inspections["addFinding" | "saveChecklist"]>[0];

type Row = NonNullable<CrudEntryLike["opData"]>;

const put = (opData: Row): CrudEntryLike => ({
  op: "PUT",
  table: "t",
  id: "local",
  opData,
});

describe("the maintenance round", () => {
  const calls: RoundInput[] = [];

  const record = (input: RoundInput) => {
    calls.push(input);

    return Promise.resolve(ok({}));
  };

  // SAFETY: the routes await the results; a promise stands in for AsyncResult.
  const routes = maintenanceRoundRoutes({
    recordReading: record,
    recordCalibration: record,
  } as never);

  it("records a reading at the time it was read", async () => {
    await routes.readings.write(
      put({ meter_id: "m", value: "1650", read_at: "2026-12-09T10:00:00Z" }),
    );

    expect(calls.pop()).toStrictEqual({
      meterId: "m",
      value: "1650",
      readAt: Temporal.Instant.from("2026-12-09T10:00:00Z"),
    });
  });

  it("records a calibration", async () => {
    await routes.calibrations.write(
      put({
        instrument: "Scale",
        asset_id: "a",
        performed_at: "2026-12-09T10:00:00Z",
        due_at: "2027-12-09T10:00:00Z",
        result: "pass",
      }),
    );

    expect(calls.pop()).toMatchObject({
      instrument: "Scale",
      assetId: "a",
      result: "pass",
      reference: null,
    });
  });

  it.each([
    ["readings", { meter_id: "m", value: "1" }],
    ["readings", { meter_id: "m", value: "1", read_at: "yesterday" }],
    ["calibrations", { instrument: "Scale", result: "maybe" }],
  ] as const)("refuses incomplete %s", async (key, row) => {
    expect(await routes[key].write(put(row))).toMatchObject({
      ok: false,
      error: { kind: "invalid_request" },
    });
    expect(calls).toStrictEqual([]);
  });
});

describe("the inspection visit", () => {
  const calls: VisitInput[] = [];

  const record = (input: VisitInput) => {
    calls.push(input);

    return Promise.resolve(ok({}));
  };

  // SAFETY: the routes await the results; a promise stands in for AsyncResult.
  const routes = inspectionVisitRoutes(
    { addFinding: record, saveChecklist: record } as never,
    {
      getSubmission: (id: string) =>
        Promise.resolve(
          id === "gone"
            ? err(dbError("not_found", "gone"))
            : ok({ status: "draft", subjectId: "i", answers: { old: true } }),
        ),
    } as never,
  );

  it("adds a finding to its inspection", async () => {
    await routes.findings.write(
      put({ inspection_id: "i", type: "minor", title: "Blocked exit" }),
    );

    expect(calls.pop()).toMatchObject({
      inspectionId: "i",
      input: { type: "minor", title: "Blocked exit", evidence: null },
    });
    expect(
      await routes.findings.write(put({ title: "Blocked exit" })),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });
  });

  it("saves the checklist as a draft, and submits it", async () => {
    const patch = (opData: Row): CrudEntryLike => ({
      ...put(opData),
      op: "PATCH",
    });

    await routes.checklists.write(patch({ answers: '{"exit":"clear"}' }));
    await routes.checklists.write(patch({ status: "submitted" }));

    expect(calls).toStrictEqual([
      { inspectionId: "i", answers: { exit: "clear" }, draft: true },
      { inspectionId: "i", answers: { old: true }, draft: false },
    ]);
    expect(await routes.checklists.write(put({}))).toMatchObject({
      ok: false,
      error: { kind: "unsupported" },
    });
  });

  it("reads the server's status", async () => {
    expect(await routes.checklists.read!("s")).toStrictEqual(
      ok({ status: "draft" }),
    );
    expect(await routes.checklists.read!("gone")).toStrictEqual(ok(null));
  });
});
