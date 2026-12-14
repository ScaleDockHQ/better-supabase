import { Temporal } from "temporal-polyfill";
import { describe, expect, it, vi } from "vitest";

import {
  createTimeSuggestions,
  historySource,
  planningSource,
} from "../../../src/blocks/time-entries/suggestions.ts";

// 2026-04-13 is a Monday.
const on = Temporal.PlainDate.from("2026-04-13");
const project = { type: "project", id: "p1" };

describe("planningSource", () => {
  it("suggests the planned work of that user and day with high confidence", async () => {
    const source = planningSource([
      { userId: "u1", on: "2026-04-13", minutes: 480, subject: project },
      { userId: "u1", on: "2026-04-14", minutes: 60 },
      { userId: "u2", on: "2026-04-13", minutes: 60 },
    ]);

    expect(await source.suggest({ userId: "u1", on })).toEqual([
      expect.objectContaining({
        minutes: 480,
        confidence: "high",
        subject: project,
      }),
    ]);
  });
});

describe("historySource", () => {
  const past = (date: string, minutes: number) => ({
    userId: "u1",
    on: date,
    minutes,
    subject: project,
  });

  it("suggests what is usually logged on this weekday, with a confidence", async () => {
    const mondays = ["2026-03-16", "2026-03-23", "2026-03-30", "2026-04-06"];

    const result = await historySource(
      [...mondays.map((d, i) => past(d, 420 + i * 30)), past("2026-04-07", 60)],
      { weeks: 6 },
    ).suggest({ userId: "u1", on });

    // 4 of 6 weeks is a share of 0.67: medium. The median of 4 values is the 3rd.
    expect(result).toEqual([
      expect.objectContaining({ minutes: 480, confidence: "medium" }),
    ]);
  });

  it("needs enough occurrences", async () => {
    expect(
      await historySource([past("2026-04-06", 60)]).suggest({
        userId: "u1",
        on,
      }),
    ).toEqual([]);
  });
});

describe("createTimeSuggestions", () => {
  const sources = [
    {
      name: "calendar",
      suggest: () => [
        {
          source: "x",
          minutes: 60,
          subject: project,
          confidence: "low" as const,
          reason: "Meeting",
        },
      ],
    },
    planningSource([
      { userId: "u1", on: "2026-04-13", minutes: 480, subject: project },
    ]),
    {
      name: "broken",
      suggest: () => {
        throw new Error("down");
      },
    },
  ];

  it("keeps the most confident suggestion per subject and reports failing sources", async () => {
    const write = vi.fn(async () => "ok");
    const port = createTimeSuggestions({ sources, write });
    const result = await port.suggest({ userId: "u1", on });

    expect(result.suggestions.map((s) => [s.source, s.confidence])).toEqual([
      ["planning", "high"],
    ]);
    expect(result.errors.map((e) => e.source)).toEqual(["broken"]);
    expect(write).not.toHaveBeenCalled();
  });

  it("writes only on approval, once, with the edits", async () => {
    const write = vi.fn(async (entry: { minutes: number }) => entry.minutes);
    const port = createTimeSuggestions({ sources, write });
    const [first] = (await port.suggest({ userId: "u1", on })).suggestions;

    expect(first).toBeDefined();
    expect(
      await port.approve({
        suggestionId: first?.id ?? "",
        approvedBy: "boss",
        minutes: 450,
      }),
    ).toBe(450);
    expect(write).toHaveBeenCalledWith(
      expect.objectContaining({
        approvedBy: "boss",
        source: "planning",
        minutes: 450,
      }),
    );
    await expect(
      port.approve({ suggestionId: first?.id ?? "", approvedBy: "boss" }),
    ).rejects.toThrow(RangeError);
    await expect(
      port.approve({ suggestionId: "made-up", approvedBy: "boss" }),
    ).rejects.toThrow(RangeError);
  });

  it("lets a failed write be approved again", async () => {
    const write = vi
      .fn()
      .mockRejectedValueOnce(new Error("no"))
      .mockResolvedValue("ok");

    const port = createTimeSuggestions({ sources, write });
    const [first] = (await port.suggest({ userId: "u1", on })).suggestions;

    await expect(
      port.approve({ suggestionId: first?.id ?? "", approvedBy: "boss" }),
    ).rejects.toThrow("no");
    expect(
      await port.approve({ suggestionId: first?.id ?? "", approvedBy: "boss" }),
    ).toBe("ok");
  });

  it("drops suggestions that already logged minutes cover", async () => {
    const port = createTimeSuggestions({
      sources,
      write: async () => 1,
      loggedMinutes: () => 480,
    });

    expect((await port.suggest({ userId: "u1", on })).suggestions).toEqual([]);
  });

  it("refuses a bad edit", async () => {
    const port = createTimeSuggestions({ sources, write: async () => 1 });
    const [first] = (await port.suggest({ userId: "u1", on })).suggestions;

    await expect(
      port.approve({
        suggestionId: first?.id ?? "",
        approvedBy: "b",
        minutes: 0,
      }),
    ).rejects.toThrow(RangeError);
  });
});
