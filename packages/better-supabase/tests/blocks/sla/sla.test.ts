import { describe, expect, it } from "vitest";

import {
  createSla,
  priorityFromMatrix,
} from "../../../src/blocks/sla/index.ts";

function transport(
  results: Record<string, (args: Record<string, unknown>) => unknown>,
) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);
      const result = results[fn];

      if (!result) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(result(args));
    },
  };
}

const CLOCK = {
  id: "c1",
  subject_type: "ticket",
  subject_id: "t1",
  metric: "resolution",
  state: "paused",
  started_at: "2026-10-15T09:00:00Z",
  due_at: "2026-10-16T09:00:00Z",
  secondsLeft: 3600,
  elapsedSeconds: 14_400,
  pausedSeconds: 3600,
  paused_at: "2026-10-15T12:00:00Z",
  warned_at: null,
  breached_at: null,
  met_at: null,
};

describe("sla block", () => {
  it("exposes the actual and the pause-excluded duration", async () => {
    const t = transport({ sla_clocks_of: () => [CLOCK] });

    const [clock] = await createSla({ transport: t })
      .clocks({ type: "ticket", id: "t1" })
      .orThrow();

    expect(clock).toMatchObject({
      elapsedSeconds: 14_400,
      pausedSeconds: 3600,
      activeSeconds: 10_800,
    });
  });

  it("saves a policy with the attributes it names", async () => {
    const t = transport({
      upsert_sla_policy: () => ({
        id: "p1",
        subject_type: "ticket",
        name: "Urgent",
        priority: "urgent",
        first_response_minutes: 30,
        next_response_minutes: null,
        resolution_minutes: 240,
        warn_at_bps: 5000,
        business_hours: true,
      }),
    });

    const policy = await createSla({ transport: t, tenant: "o" })
      .savePolicy({
        subjectType: "ticket",
        name: "Urgent",
        priority: "urgent",
        firstResponseMinutes: 30,
      })
      .orThrow();

    expect(policy).toEqual({
      id: "p1",
      subjectType: "ticket",
      name: "Urgent",
      priority: "urgent",
      firstResponseMinutes: 30,
      resolutionMinutes: 240,
      warnAtBps: 5000,
      businessHours: true,
      escalations: [],
      fields: {},
    });
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      policy: null,
      attrs: {
        subjectType: "ticket",
        name: "Urgent",
        priority: "urgent",
        firstResponseMinutes: 30,
      },
    });
  });

  it("saves and reads criteria, targets and a calendar", async () => {
    const criteria = {
      id: "root",
      type: "group",
      combinator: "and",
      rules: [
        {
          id: "r1",
          type: "rule",
          path: ["plan"],
          operator: "is",
          value: "enterprise",
        },
      ],
    } as const;

    const targets = { urgent: { resolutionMinutes: 30 } };

    const t = transport({
      upsert_sla_policy: () => ({
        id: "p1",
        subject_type: "ticket",
        name: "Enterprise",
        warn_at_bps: 8000,
        business_hours: true,
        criteria,
        targets,
        calendar_id: "cal1",
      }),
    });

    const policy = await createSla({ transport: t, tenant: "o" })
      .savePolicy({
        subjectType: "ticket",
        name: "Enterprise",
        criteria,
        targets,
        calendarId: "cal1",
      })
      .orThrow();

    expect(policy.criteria).toEqual(criteria);
    expect(policy.targets).toEqual(targets);
    expect(policy.calendarId).toBe("cal1");
    expect(t.calls[0]?.[1]).toMatchObject({
      attrs: { criteria, targets, calendarId: "cal1" },
    });
  });

  it("manages holiday calendars and passes holidays to dueAt", async () => {
    const calendar = {
      id: "cal1",
      name: "NL",
      holidays: [{ on: "2027-01-18", name: "Test day" }],
      time_zone: "America/New_York",
    };

    const { time_zone: timeZone, ...rest } = calendar;
    const read = { ...rest, timeZone };

    const t = transport({
      upsert_sla_calendar: () => calendar,
      list_sla_calendars: () => [calendar],
      delete_sla_calendar: () => true,
      sla_due_at: () => "2027-01-19T12:00:00Z",
    });

    const sla = createSla({ transport: t, tenant: "o" });

    expect(
      await sla
        .saveCalendar({ name: "NL", holidays: calendar.holidays, timeZone })
        .orThrow(),
    ).toEqual(read);
    expect(t.calls[0]?.[1]).toEqual({
      tenant: "o",
      calendar: null,
      attrs: { name: "NL", holidays: calendar.holidays, timeZone },
    });
    expect(await sla.calendars().orThrow()).toEqual([read]);
    expect(await sla.removeCalendar("cal1").orThrow()).toBe(true);

    const due = await sla
      .dueAt({
        start: Temporal.Instant.from("2027-01-15T16:00:00Z"),
        minutes: 240,
        businessHours: true,
        holidays: ["2027-01-18"],
        timeZone,
      })
      .orThrow();

    expect(due.toString()).toBe("2027-01-19T12:00:00Z");
    expect(t.calls.at(-1)?.[1]).toMatchObject({
      holidays: ["2027-01-18"],
      time_zone: "America/New_York",
    });
  });

  it("reads the failed flag of a clock", async () => {
    const t = transport({
      sla_clocks_of: () => [
        {
          ...CLOCK,
          state: "met",
          met_at: "2026-10-16T10:00:00Z",
          failed: true,
        },
      ],
    });

    const [clock] = await createSla({ transport: t })
      .clocks({ type: "ticket", id: "t1" })
      .orThrow();

    expect(clock).toMatchObject({ state: "met", failed: true });
  });

  it("saves and reads an escalation ladder", async () => {
    const ladder = [
      { atBps: 5000, action: "notify" },
      { atBps: 10_000, action: "reassign", target: "u2" },
      { atBps: 15_000, action: "page" },
    ] as const;

    const t = transport({
      upsert_sla_policy: () => ({
        id: "p1",
        subject_type: "ticket",
        name: "Urgent",
        warn_at_bps: 8000,
        business_hours: false,
        escalations: ladder,
      }),
    });

    const policy = await createSla({ transport: t, tenant: "o" })
      .savePolicy({
        subjectType: "ticket",
        name: "Urgent",
        escalations: ladder,
      })
      .orThrow();

    expect(policy.escalations).toEqual(ladder);
    expect(t.calls[0]?.[1]).toMatchObject({ attrs: { escalations: ladder } });
  });

  it("starts, records, reads, checks and computes due times", async () => {
    const t = transport({
      start_sla_clocks: () => [CLOCK],
      record_sla_event: () => [
        {
          ...CLOCK,
          state: "met",
          met_at: "2026-10-15T13:00:00Z",
          secondsLeft: null,
        },
      ],
      sla_clocks_of: () => [CLOCK],
      check_sla_clocks: () => 2,
      sla_due_at: () => "2026-10-19T08:00:00Z",
    });

    const sla = createSla({ transport: t });
    const ticket = { type: "ticket", id: "t1" };

    expect(
      (await sla.start({ subject: ticket, priority: "urgent" }).orThrow())[0],
    ).toMatchObject({ subject: ticket, state: "paused", secondsLeft: 3600 });

    const met = await sla
      .record({ subject: ticket, event: "resolved" })
      .orThrow();

    expect(met[0]?.metAt).toBeDefined();
    expect(met[0]?.secondsLeft).toBeUndefined();

    await sla.clocks(ticket).orThrow();

    expect(await sla.check().orThrow()).toBe(2);

    const due = await sla
      .dueAt({
        start: Temporal.Instant.from("2026-10-16T14:00:00Z"),
        minutes: 120,
        businessHours: true,
      })
      .orThrow();

    expect(due.toString()).toBe("2026-10-19T08:00:00Z");
    expect(t.calls.map(([, args]) => args)).toEqual([
      { subject_type: "ticket", subject_id: "t1", priority: "urgent" },
      { subject_type: "ticket", subject_id: "t1", event: "resolved" },
      { subject_type: "ticket", subject_id: "t1" },
      {},
      { start: "2026-10-16T14:00:00Z", minutes: 120, business: true },
    ]);

    await sla.start({ subject: ticket }).orThrow();

    expect(t.calls[5]?.[1]).toMatchObject({ priority: null });
  });

  it("reports a clock that used up its warning share as at risk", async () => {
    const t = transport({
      sla_clocks_of: () => [{ ...CLOCK, state: "running", atRisk: true }],
    });

    const [clock] = await createSla({ transport: t })
      .clocks({ type: "ticket", id: "t1" })
      .orThrow();

    expect(clock?.atRisk).toBe(true);
  });

  it("takes the priority from the matrix when only impact and urgency are given", async () => {
    const t = transport({
      sla_priority_of: () => "p2",
      start_sla_clocks: () => [CLOCK],
    });

    const sla = createSla({ transport: t, tenant: "org-1" });

    await sla
      .start({
        subject: { type: "ticket", id: "t1" },
        impact: "high",
        urgency: "low",
        policyId: "p9",
      })
      .orThrow();

    expect(t.calls[0]).toEqual([
      "sla_priority_of",
      {
        tenant: "org-1",
        subject_type: "ticket",
        impact: "high",
        urgency: "low",
      },
    ]);
    expect(t.calls[1]?.[1]).toMatchObject({ priority: "p2", policy: "p9" });
    expect(
      await sla
        .priorityFor({ subjectType: "ticket", impact: "high", urgency: "low" })
        .orThrow(),
    ).toBe("p2");
  });

  it("lists the policies that fit a record", async () => {
    const t = transport({
      sla_matching_policies: () => [
        { id: "a", name: "Urgent", priority: "p1" },
        { id: "b", name: "Any" },
      ],
    });

    expect(
      await createSla({ transport: t })
        .matchingPolicies({
          subject: { type: "ticket", id: "t1" },
          priority: "p1",
        })
        .orThrow(),
    ).toEqual([
      { id: "a", name: "Urgent", priority: "p1" },
      { id: "b", name: "Any" },
    ]);
  });

  it("looks a priority up in a matrix", () => {
    const matrix = { high: { high: "p1", low: "p3" } };

    expect(priorityFromMatrix(matrix, "high", "low")).toBe("p3");
    expect(priorityFromMatrix(matrix, "low", "low")).toBeUndefined();
    expect(priorityFromMatrix(matrix, "high", "constructor")).toBeUndefined();
  });

  it("fails to save a policy without a tenant", async () => {
    const t = transport({});

    expect(
      await createSla({ transport: t }).savePolicy({ name: "x" }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_request", hint: "TENANT_REQUIRED" },
    });
    expect(t.calls).toHaveLength(0);
  });
});
