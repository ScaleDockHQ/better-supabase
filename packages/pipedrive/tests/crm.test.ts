import { describe, expect, it } from "vitest";

import {
  mapActivity,
  mapCrm,
  mapDeal,
  mapPipeline,
  mapStage,
  minorUnits,
} from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

describe("mapPipeline and mapStage", () => {
  it("maps a pipeline by name", () => {
    expect(mapPipeline({ ...fx.pipeline })).toEqual({
      key: "1",
      data: { name: "Sales" },
      sourceUpdatedAt: "2026-11-01T10:00:00Z",
    });
  });

  it("maps a stage with its probability and rotting and no category", () => {
    expect(mapStage({ ...fx.stage })).toEqual({
      key: "5",
      data: { name: "Qualified", probability: 20, rottingAfterDays: 14 },
      refs: { pipeline: "1" },
      sourceUpdatedAt: "2026-11-01T10:00:00Z",
    });
  });

  it("archives a deleted pipeline and stage", () => {
    expect(mapPipeline({ ...fx.pipeline, is_deleted: true })?.data).toEqual({
      name: "Sales",
      archived: true,
    });
    expect(mapStage({ ...fx.stage, is_deleted: true })?.data).toMatchObject({
      archived: true,
    });
  });

  it("emits the stages of a pipeline in Pipedrive order", () => {
    const items = mapCrm({
      pipelines: [],
      stages: [
        { ...fx.stage, id: 7, name: "Won soon", order_nr: 3 },
        { ...fx.stage, id: 6, name: "Lead", order_nr: 0 },
        { ...fx.stage, id: 5, order_nr: 1 },
      ],
      deals: [],
      activities: [],
    });

    expect(items.pipeline_stage.map((item) => item.key)).toEqual([
      "6",
      "5",
      "7",
    ]);
  });
});

describe("mapDeal", () => {
  it("maps a won deal with minor units and refs", () => {
    expect(mapDeal({ ...fx.deal })).toEqual({
      key: "100",
      data: {
        name: "Acme renewal",
        status: "won",
        source: "pipedrive",
        currency: "EUR",
        amount: "123450",
        probability: 80,
        closeOn: "2026-12-31",
        openedOn: "2026-10-01",
        closedAt: "2026-12-10T12:00:00Z",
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

  it("sends the owner's email when Pipedrive gives one", () => {
    const item = mapDeal({
      ...fx.deal,
      owner_id: undefined,
      user_id: { id: 1, name: "Sam", email: "sam@acme.test" },
    });

    expect(item?.data).toMatchObject({ ownerEmail: "sam@acme.test" });
  });

  it("keeps the lost reason of a lost deal", () => {
    const item = mapDeal({
      ...fx.deal,
      status: "lost",
      lost_reason: "Price",
      lost_time: "2026-12-11T08:00:00Z",
    });

    expect(item?.data).toMatchObject({
      status: "lost",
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
  it("maps a done call with its due time, duration and refs", () => {
    expect(mapActivity({ ...fx.activity })).toEqual({
      key: "200",
      data: {
        type: "call",
        title: "Kick-off call",
        body: "Agreed on scope",
        dueAt: "2026-12-12T09:30:00Z",
        done: true,
        doneAt: "2026-12-12T10:20:00Z",
        durationSeconds: 2700,
        createdAt: "2026-12-01T08:00:00Z",
      },
      refs: { deal: "100", person: "person:20", company: "organization:10" },
      sourceUpdatedAt: "2026-12-12T10:20:00Z",
    });
  });

  it("maps a custom type to task", () => {
    const item = mapActivity({
      ...fx.activity,
      type: "site_visit",
      done: false,
      due_time: null,
    });

    expect(item?.data).toMatchObject({
      type: "task",
      dueAt: "2026-12-12T00:00:00Z",
    });
    expect(item?.data).not.toHaveProperty("done");
  });

  it("takes the first participant when the activity has no person", () => {
    const item = mapActivity({ ...fx.activity, person_id: null });

    expect(item?.refs).toMatchObject({ person: "person:20" });
  });
});
