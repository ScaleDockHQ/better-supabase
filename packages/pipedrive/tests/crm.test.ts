import { describe, expect, it } from "vitest";

import {
  mapActivity,
  mapDeal,
  mapPipeline,
  mapStage,
  minorUnits,
} from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

describe("mapPipeline and mapStage", () => {
  it("maps a pipeline for deals", () => {
    expect(mapPipeline({ ...fx.pipeline })).toEqual({
      key: "1",
      data: {
        subjectType: "deal",
        key: "pipedrive-1",
        name: "Sales",
        position: 0,
      },
      sourceUpdatedAt: "2026-11-01T10:00:00Z",
    });
  });

  it("maps a stage as open with its probability and rotting", () => {
    expect(mapStage({ ...fx.stage })).toEqual({
      key: "5",
      data: {
        key: "pipedrive-5",
        name: "Qualified",
        category: "open",
        position: 1,
        probability: 20,
        rottingAfterDays: 14,
      },
      refs: { pipeline: "1" },
      sourceUpdatedAt: "2026-11-01T10:00:00Z",
    });
  });

  it("archives a deleted pipeline", () => {
    expect(
      mapPipeline({ ...fx.pipeline, is_deleted: true })?.data,
    ).toMatchObject({ archivedAt: "2026-11-01T10:00:00Z" });
  });
});

describe("mapDeal", () => {
  it("maps a won deal with minor units and refs", () => {
    expect(mapDeal({ ...fx.deal })).toEqual({
      key: "100",
      data: {
        name: "Acme renewal",
        outcome: "won",
        source: "pipedrive",
        currency: "EUR",
        amount: "123450",
        probability: 80,
        closeOn: "2026-12-31",
        openedOn: "2026-10-01",
        closedAt: "2026-12-10T12:00:00Z",
        externalOwnerId: "1",
      },
      refs: {
        pipeline: "1",
        stage: "5",
        company: "organization:10",
        person: "person:20",
      },
      sourceUpdatedAt: "2026-12-10T12:00:00Z",
    });
  });

  it("keeps the lost reason of a lost deal", () => {
    const item = mapDeal({
      ...fx.deal,
      status: "lost",
      lost_reason: "Price",
      lost_time: "2026-12-11T08:00:00Z",
    });

    expect(item?.data).toMatchObject({
      outcome: "lost",
      lostReason: "Price",
      closedAt: "2026-12-11T08:00:00Z",
    });
  });

  it("skips a deleted deal", () => {
    expect(mapDeal({ ...fx.deal, is_deleted: true })).toBeUndefined();
  });

  it("scales by the currency's minor units", () => {
    expect(minorUnits(1500, "JPY")).toBe("1500");
    expect(minorUnits(12.345, "KWD")).toBe("12345");
    expect(minorUnits(0.1 + 0.2, "EUR")).toBe("30");
  });
});

describe("mapActivity", () => {
  it("maps a done call with its due time, duration and participants", () => {
    expect(mapActivity({ ...fx.activity })).toEqual({
      key: "200",
      data: {
        type: "call",
        title: "Kick-off call",
        externalRef: "pipedrive:activity:200",
        body: "Agreed on scope",
        dueAt: "2026-12-12T09:30:00Z",
        durationSeconds: 2700,
        doneAt: "2026-12-12T10:20:00Z",
        externalOwnerId: "1",
        participantKeys: ["person:21"],
      },
      refs: { deal: "100", company: "organization:10", person: "person:20" },
      sourceUpdatedAt: "2026-12-12T10:20:00Z",
    });
  });

  it("maps a custom type to task and keeps the Pipedrive type", () => {
    const item = mapActivity({
      ...fx.activity,
      type: "site_visit",
      done: false,
      due_time: null,
    });

    expect(item?.data).toMatchObject({
      type: "task",
      externalType: "site_visit",
      dueAt: "2026-12-12T00:00:00Z",
    });
    expect(item?.data).not.toHaveProperty("doneAt");
  });
});
