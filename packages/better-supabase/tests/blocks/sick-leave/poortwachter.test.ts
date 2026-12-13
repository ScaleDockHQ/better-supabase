import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  POORTWACHTER_MILESTONES,
  poortwachterTasks,
  poortwachterTimeline,
} from "../../../src/blocks/sick-leave/poortwachter.ts";

const day = (iso: string) => Temporal.PlainDate.from(iso);
const start = day("2026-01-05");

describe("poortwachterTimeline", () => {
  it("puts each deadline at the end of its sick week", () => {
    const timeline = poortwachterTimeline({
      episodes: [{ startedOn: "2026-01-05" }],
      asOf: "2026-01-10",
    });

    expect(timeline.firstSickDay).toEqual(start);
    expect(timeline.status).toBe("open");
    expect(
      timeline.milestones.map((milestone) => [
        milestone.key,
        milestone.week,
        milestone.dueOn,
        milestone.status,
      ]),
    ).toEqual([
      ["problem_analysis", 6, start.add({ days: 41 }), "upcoming"],
      ["action_plan", 8, start.add({ days: 55 }), "upcoming"],
      ["uwv_report", 42, start.add({ days: 293 }), "upcoming"],
      ["first_year_evaluation", 52, start.add({ days: 363 }), "upcoming"],
      ["wia_application", 91, start.add({ days: 636 }), "upcoming"],
    ]);
  });

  it("marks passed deadlines and takes a configured WIA week", () => {
    const timeline = poortwachterTimeline({
      episodes: [{ startedOn: start }],
      asOf: "2026-03-01",
      weeks: { wia_application: 93 },
    });

    expect(timeline.milestones.map((milestone) => milestone.status)).toEqual([
      "passed",
      "passed",
      "upcoming",
      "upcoming",
      "upcoming",
    ]);
    expect(timeline.milestones.at(-1)?.dueOn).toEqual(start.add({ days: 650 }));
  });

  it("joins a relapse within 4 weeks and skips the healthy days", () => {
    const timeline = poortwachterTimeline({
      episodes: [
        { startedOn: "2026-01-05", returnedOn: "2026-01-19" },
        { startedOn: "2026-02-02" },
      ],
      asOf: "2026-02-03",
    });

    expect(timeline.firstSickDay).toEqual(start);
    expect(timeline.sickDays).toBe(16);
    expect(timeline.milestones[0]?.dueOn).toEqual(day("2026-03-01"));
  });

  it("starts a new case after 4 healthy weeks", () => {
    const timeline = poortwachterTimeline({
      episodes: [
        { startedOn: "2026-01-05", returnedOn: "2026-01-19" },
        { startedOn: "2026-02-16" },
      ],
      asOf: "2026-02-16",
    });

    expect(timeline.firstSickDay).toEqual(day("2026-02-16"));
    expect(timeline.sickDays).toBe(1);
  });

  it("suspends deadlines for 4 weeks after recovery, then cancels them", () => {
    const episodes = [{ startedOn: "2026-01-05", returnedOn: "2026-01-19" }];
    const suspended = poortwachterTimeline({ episodes, asOf: "2026-01-25" });

    expect(suspended.status).toBe("recovered");
    expect(suspended.closesOn).toEqual(day("2026-02-16"));
    expect(suspended.milestones[0]).toEqual({
      key: "problem_analysis",
      week: 6,
      status: "suspended",
    });

    const closed = poortwachterTimeline({ episodes, asOf: "2026-02-16" });

    expect(closed.status).toBe("closed");
    expect(closed.milestones.every((m) => m.status === "cancelled")).toBe(true);
  });

  it("keeps a deadline passed during the case after recovery", () => {
    const timeline = poortwachterTimeline({
      episodes: [{ startedOn: "2026-01-05", returnedOn: "2026-03-02" }],
      asOf: "2026-03-10",
    });

    expect(timeline.milestones.slice(0, 3).map((m) => m.status)).toEqual([
      "passed",
      "passed",
      "suspended",
    ]);
  });

  it("refuses overlapping or unordered episodes", () => {
    expect(() =>
      poortwachterTimeline({
        episodes: [
          { startedOn: "2026-01-05", returnedOn: "2026-01-19" },
          { startedOn: "2026-01-10" },
        ],
        asOf: "2026-02-01",
      }),
    ).toThrow(RangeError);
    expect(() =>
      poortwachterTimeline({
        episodes: [{ startedOn: "2026-01-05" }, { startedOn: "2026-02-05" }],
        asOf: "2026-02-10",
      }),
    ).toThrow(RangeError);
  });
});

describe("poortwachterTasks", () => {
  it("returns a task per upcoming deadline", () => {
    const tasks = poortwachterTasks(
      poortwachterTimeline({ episodes: [{ startedOn: start }], asOf: start }),
    );

    expect(tasks).toHaveLength(POORTWACHTER_MILESTONES.length);
    expect(tasks[0]).toEqual({
      key: "problem_analysis",
      title: "Problem analysis (probleemanalyse)",
      dueOn: start.add({ days: 41 }),
    });
  });
});
