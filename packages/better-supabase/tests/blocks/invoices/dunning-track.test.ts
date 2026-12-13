import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import {
  defineDunningTrack,
  dunningLevelsOf,
  dunningTrackFromLevels,
  nextDunningStep,
} from "../../../src/blocks/invoices/dunning-track.ts";
import { money } from "../../../src/commerce/money.ts";

const day = (iso: string) => Temporal.PlainDate.from(iso);

const track = defineDunningTrack({
  minIntervalDays: 7,
  locale: "nl-NL",
  steps: [
    {
      daysAfterDue: 3,
      channel: "email",
      paymentTermDays: 7,
      tone: "friendly",
      templateKey: "reminder-1",
    },
    {
      daysAfterDue: 14,
      channel: "registered_email",
      paymentTermDays: 14,
      tone: "firm",
      templateKey: "notice",
      notice: true,
    },
    {
      daysAfterDue: 30,
      channel: "letter",
      paymentTermDays: 7,
      tone: "final",
      templateKey: "final",
      locale: "en-GB",
      collectionCosts: true,
      final: true,
    },
  ],
});

const base = {
  dueOn: day("2026-03-01"),
  level: 0,
  balance: money(250_000n, "EUR"),
  debtor: "business" as const,
};

describe("defineDunningTrack", () => {
  it("refuses steps whose days do not rise", () => {
    expect(() =>
      defineDunningTrack({
        steps: [
          { daysAfterDue: 7, channel: "email", templateKey: "a" },
          { daysAfterDue: 7, channel: "sms", templateKey: "b" },
        ],
      }),
    ).toThrow(RangeError);
  });

  it("refuses a final step before the last and an unknown channel", () => {
    expect(() =>
      defineDunningTrack({
        steps: [
          { daysAfterDue: 7, channel: "email", templateKey: "a", final: true },
          { daysAfterDue: 9, channel: "email", templateKey: "b" },
        ],
      }),
    ).toThrow(RangeError);
    expect(() =>
      defineDunningTrack({
        // @ts-expect-error: not a channel
        steps: [{ daysAfterDue: 7, channel: "fax", templateKey: "a" }],
      }),
    ).toThrow(RangeError);
  });

  it("refuses collection costs without a 14-day notice step before them", () => {
    expect(() =>
      defineDunningTrack({
        steps: [
          {
            daysAfterDue: 14,
            channel: "letter",
            templateKey: "n",
            notice: true,
          },
          {
            daysAfterDue: 28,
            channel: "letter",
            templateKey: "c",
            collectionCosts: true,
          },
        ],
      }),
    ).toThrow(/15 days/);
    expect(() =>
      defineDunningTrack({
        steps: [
          {
            daysAfterDue: 28,
            channel: "letter",
            templateKey: "c",
            collectionCosts: true,
          },
        ],
      }),
    ).toThrow(/notice/);
  });

  it("fills the defaults", () => {
    const [first] = defineDunningTrack({
      steps: [{ daysAfterDue: 7, templateKey: "a" }],
    }).steps;

    expect(first).toMatchObject({
      level: 1,
      channel: "email",
      paymentTermDays: 14,
      tone: "neutral",
      fee: 0n,
      final: false,
      notice: false,
      collectionCosts: false,
    });
  });
});

describe("levels", () => {
  it("round-trips through the stored dunning levels", () => {
    const levels = dunningLevelsOf(track);

    expect(levels[2]).toEqual({
      daysAfterDue: 30,
      templateKey: "final",
      fee: 0n,
      final: true,
    });

    const back = dunningTrackFromLevels(
      levels.map((level, index) => ({
        ...level,
        level: index + 1,
        fee: level.fee ?? 0n,
        final: level.final ?? false,
      })),
    );

    expect(back.steps.map((step) => step.channel)).toEqual([
      "email",
      "email",
      "email",
    ]);
    expect(back.minIntervalDays).toBe(0);
  });
});

describe("nextDunningStep", () => {
  it("waits until the first step is due", () => {
    expect(nextDunningStep(track, base, day("2026-03-03"))).toEqual({
      action: "wait",
      reason: "not_due",
      until: day("2026-03-04"),
    });
  });

  it("sends a step with its channel, payment term and locale", () => {
    expect(nextDunningStep(track, base, day("2026-03-04"))).toMatchObject({
      action: "send",
      level: 1,
      channel: "email",
      tone: "friendly",
      locale: "nl-NL",
      payBy: day("2026-03-11"),
    });
  });

  it("keeps the minimum interval between reminders", () => {
    expect(
      nextDunningStep(
        track,
        { ...base, level: 1, lastReminderOn: day("2026-03-12") },
        day("2026-03-15"),
      ),
    ).toEqual({
      action: "wait",
      reason: "min_interval",
      until: day("2026-03-19"),
    });
  });

  it("never skips the notice step", () => {
    expect(
      nextDunningStep(track, { ...base, level: 1 }, day("2026-04-30")),
    ).toMatchObject({ action: "send", level: 2, step: { notice: true } });
  });

  it("skips plain steps an invoice passed", () => {
    const plain = defineDunningTrack({
      steps: [
        { daysAfterDue: 3, templateKey: "a" },
        { daysAfterDue: 10, templateKey: "b" },
      ],
    });

    expect(nextDunningStep(plain, base, day("2026-04-01"))).toMatchObject({
      level: 2,
    });
  });

  it("charges collection costs once the notice ran", () => {
    const sent = nextDunningStep(
      track,
      {
        ...base,
        debtor: "consumer",
        level: 2,
        noticeReceivedOn: day("2026-03-16"),
        lastReminderOn: day("2026-03-15"),
      },
      day("2026-03-31"),
    );

    expect(sent).toMatchObject({
      action: "send",
      level: 3,
      locale: "en-GB",
      collectionCosts: { amount: money(37_500n, "EUR") },
    });

    const early = nextDunningStep(
      track,
      {
        ...base,
        debtor: "consumer",
        level: 2,
        noticeReceivedOn: day("2026-03-20"),
        lastReminderOn: day("2026-03-15"),
      },
      day("2026-03-31"),
    );

    expect(early).toMatchObject({ action: "send", level: 3 });
    expect(early.action === "send" && early.collectionCosts).toBeUndefined();
  });

  it("waits while paused, excluded or done", () => {
    expect(
      nextDunningStep(
        track,
        { ...base, pause: { reason: "dispute", resumeOn: day("2026-04-01") } },
        day("2026-03-20"),
      ),
    ).toEqual({
      action: "wait",
      reason: "paused",
      pauseReason: "dispute",
      until: day("2026-04-01"),
    });
    expect(
      nextDunningStep(
        track,
        {
          ...base,
          pause: { reason: "payment_plan", resumeOn: day("2026-03-10") },
        },
        day("2026-03-20"),
      ),
    ).toMatchObject({ action: "send" });
    expect(
      nextDunningStep(
        track,
        { ...base, customerExcluded: true },
        day("2026-03-20"),
      ),
    ).toEqual({ action: "wait", reason: "excluded" });
    expect(
      nextDunningStep(track, { ...base, level: 3 }, day("2026-06-01")),
    ).toEqual({ action: "wait", reason: "done" });
  });
});
