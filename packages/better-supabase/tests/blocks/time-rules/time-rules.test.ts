import { describe, expect, it } from "vitest";

import { createTimeRules } from "../../../src/blocks/time-rules/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const PROFILE = {
  id: "p1",
  organizationId: "org-1",
  name: "Care",
  defaultType: "regular",
  breakAfterMinutes: 360,
  breakMinutes: 30,
  timeZone: "UTC",
  country: "DE",
  region: "BY",
  rules: [
    {
      id: "r1",
      position: 1,
      name: "Sunday",
      hourType: "sunday",
      component: "SUN",
      multiplierBps: 15_000,
      conditions: {
        weekdays: [7],
        from: "00:00",
        to: "24:00",
        publicHoliday: false,
        weeklyAfterHours: 8,
      },
    },
    {
      id: "r2",
      position: 2,
      name: "Regular",
      hourType: "regular",
      multiplierBps: 10_000,
      conditions: null,
    },
  ],
  fields: { a: 1 },
  createdAt: AT,
  updatedAt: AT,
};

const BARE = {
  ...PROFILE,
  breakAfterMinutes: null,
  breakMinutes: null,
  country: null,
  region: null,
  rules: [],
  fields: undefined,
};

const LINE = {
  userId: "u1",
  entryId: "e1",
  on: "2026-12-20",
  startsAt: AT,
  endsAt: AT,
  minutes: 240,
  ruleId: "r1",
  ruleName: "Sunday",
  hourType: "sunday",
  component: "SUN",
  multiplierBps: 15_000,
};

const RESULT = {
  dryRun: true,
  runId: null,
  profileId: "p1",
  fromDate: "2026-12-14",
  toDate: "2026-12-20",
  previousRunId: "run0",
  lines: [LINE, { ...LINE, ruleId: null, component: null }],
  totals: [
    {
      userId: "u1",
      hourType: "sunday",
      component: "SUN",
      multiplierBps: 15_000,
      minutes: 240,
    },
    {
      userId: "u1",
      hourType: "regular",
      component: null,
      multiplierBps: 10_000,
      minutes: 600,
    },
  ],
  rules: [
    { ruleId: "r1", name: "Sunday", minutes: 240 },
    { ruleId: null, name: "Regular", minutes: 600 },
  ],
  diff: [
    {
      userId: "u1",
      on: "2026-12-20",
      hourType: "sunday",
      before: 0,
      after: 240,
      delta: 240,
    },
  ],
};

const RUN = {
  id: "run1",
  organizationId: "org-1",
  profileId: "p1",
  userId: "u1",
  fromDate: "2026-12-14",
  toDate: "2026-12-20",
  status: "reversed",
  minutes: 840,
  createdAt: AT,
  reversedAt: AT,
  lines: [LINE],
};

function client() {
  const transport = fieldsTransport({
    save_time_rule_profile: () => PROFILE,
    get_time_rule_profile: () => BARE,
    list_time_rule_profiles: () => [PROFILE, BARE],
    delete_time_rule_profile: () => PROFILE,
    unravel_time: () => RESULT,
    reverse_time_rule_run: () => RUN,
    get_time_rule_run: () => ({
      ...RUN,
      userId: null,
      reversedAt: null,
      lines: undefined,
      status: "applied",
    }),
    list_time_rule_runs: () => [RUN],
    time_rule_totals: () => RESULT.totals,
  });

  return { transport, rules: createTimeRules({ transport, tenant: "org-1" }) };
}

const day = (text: string) => Temporal.PlainDate.from(text);

describe("time rules", () => {
  it("saves a profile with its rules", async () => {
    const { transport, rules } = client();

    const saved = await rules.saveProfile({
      name: "Care",
      defaultType: "regular",
      breakAfterMinutes: 360,
      breakMinutes: 30,
      timeZone: "UTC",
      country: "DE",
      region: "BY",
      rules: [
        {
          name: "Sunday",
          hourType: "sunday",
          component: "SUN",
          multiplierBps: 15_000,
          conditions: { weekdays: [7] },
        },
        { name: "Regular", hourType: "regular" },
      ],
    });

    await rules.saveProfile({ name: "Bare" });

    expect(saved.ok && saved.data.rules[0]?.conditions.weekdays).toEqual([7]);
    expect(saved.ok && saved.data.rules[0]?.conditions.weeklyAfterHours).toBe(
      8,
    );
    expect(saved.ok && saved.data.rules[1]?.conditions).toEqual({});
    expect(saved.ok && saved.data.country).toBe("DE");
    expect(transport.calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      profile: { name: "Care", country: "DE" },
      rules: [{ conditions: { weekdays: [7] } }, { conditions: {} }],
    });
    expect(transport.calls[1]?.[1]).toMatchObject({ rules: null });
  });

  it("reads and deletes profiles", async () => {
    const { rules } = client();
    const found = await rules.profile("p1");
    const listed = await rules.profiles();
    const removed = await rules.deleteProfile("p1");

    expect(found.ok && found.data.breakMinutes).toBeUndefined();
    expect(found.ok && found.data.country).toBeUndefined();
    expect(listed.ok && listed.data).toHaveLength(2);
    expect(removed.ok && removed.data.id).toBe("p1");
  });

  it("unravels a period as a dry run and for real", async () => {
    const { transport, rules } = client();

    const dry = await rules.unravel({
      profileId: "p1",
      from: day("2026-12-14"),
      to: day("2026-12-20"),
    });

    await rules.unravel({
      profileId: "p1",
      from: day("2026-12-14"),
      to: day("2026-12-20"),
      userId: "u1",
      dryRun: false,
    });

    expect(dry.ok && dry.data.dryRun).toBe(true);
    expect(dry.ok && dry.data.runId).toBeUndefined();
    expect(dry.ok && dry.data.previousRunId).toBe("run0");
    expect(dry.ok && dry.data.lines[1]?.ruleId).toBeUndefined();
    expect(dry.ok && dry.data.totals[1]?.component).toBeUndefined();
    expect(dry.ok && dry.data.rules[1]?.ruleId).toBeUndefined();
    expect(dry.ok && dry.data.diff[0]?.delta).toBe(240);
    expect(transport.calls[0]?.[1]).toMatchObject({
      dry_run: true,
      user_id: null,
    });
    expect(transport.calls[1]?.[1]).toMatchObject({
      dry_run: false,
      user_id: "u1",
    });
  });

  it("reverses and reads runs and totals", async () => {
    const { rules } = client();
    const reversed = await rules.reverse("run1");
    const found = await rules.run("run1");
    const listed = await rules.runs();

    const totals = await rules.totals({
      from: day("2026-12-14"),
      to: day("2026-12-20"),
      userId: "u1",
    });

    await rules.totals({ from: day("2026-12-14"), to: day("2026-12-20") });

    expect(reversed.ok && reversed.data.reversedAt?.toString()).toBe(
      "2026-10-22T10:00:00Z",
    );
    expect(reversed.ok && reversed.data.lines).toHaveLength(1);
    expect(found.ok && found.data.reversedAt).toBeUndefined();
    expect(found.ok && found.data.lines).toBeUndefined();
    expect(found.ok && found.data.userId).toBeUndefined();
    expect(listed.ok && listed.data).toHaveLength(1);
    expect(totals.ok && totals.data[0]?.minutes).toBe(240);
  });

  it("needs a tenant", async () => {
    const rules = createTimeRules({ transport: fieldsTransport({}) });
    const result = await rules.profiles();

    expect(!result.ok && result.error.hint).toBe("TENANT_REQUIRED");
  });
});
