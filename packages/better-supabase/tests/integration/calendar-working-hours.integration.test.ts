import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { createCalendar } from "../../src/blocks/calendar/calendar.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const at = (text: string): Temporal.Instant => Temporal.Instant.from(text);

const strings = (
  ranges: readonly { from: Temporal.Instant; until: Temporal.Instant }[],
) =>
  ranges.map((range) => `${range.from.toString()}/${range.until.toString()}`);

describe.skipIf(!live)("calendar working hours by employee", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  it("keeps a two-week rota per employee and falls back to the default week", async () => {
    const s = await BlockSession.open(pool);
    const schema = "working_hours_it";

    try {
      await s.install(["organizations", "employees", "calendar"], {
        modules: {
          calendar: {
            schema,
            options: {
              workingHours: {
                owner: "employee",
                cycleWeeks: 2,
                // 2030-03-04 is a Monday: week 1 runs to 03-10, week 2 from 03-11.
                cycleAnchor: "2030-03-04",
                defaults: true,
              },
            },
          },
        },
      });

      const owner = await s.user("owner");
      const ada = await s.user("ada");
      const bob = await s.user("bob");
      const org = await s.organization(owner, { member: ada, member2: bob });
      await s.service();
      const adaEmployee = await s.value<string>("gen_random_uuid()");
      const bobEmployee = await s.value<string>("gen_random_uuid()");
      const crew = await s.value<string>("gen_random_uuid()");
      await s.client.query(
        `insert into better_supabase.employees (id, tenant_id, user_id, name)
         values ($1, $2, $3, 'Ada'), ($4, $2, $5, 'Bob'), ($6, $2, null, 'Crew')`,
        [adaEmployee, org, ada.id, bobEmployee, bob.id, crew],
      );

      const calendar = createCalendar({
        transport: sqlTransport(s.sql),
        schema,
      });

      await s.as(owner);

      expect(
        await calendar
          .setDefaultWorkingHours({
            organizationId: org,
            tz: "UTC",
            hours: [
              { weekday: 1, start: "08:00", end: "16:00", week: 1 },
              { weekday: 1, start: "10:00", end: "14:00", week: 2 },
            ],
            breaks: [
              { weekday: 1, start: "12:00", end: "12:30", label: "Lunch" },
              { weekday: 1, start: "15:00", end: "15:15", paid: true },
            ],
          })
          .orThrow(),
      ).toBe(4);
      expect(await calendar.defaultWorkingHours(org).orThrow()).toMatchObject({
        tz: "UTC",
        hours: [
          { weekday: 1, start: "08:00", end: "16:00", week: 1 },
          { weekday: 1, start: "10:00", end: "14:00", week: 2 },
        ],
        breaks: [
          {
            weekday: 1,
            start: "12:00",
            end: "12:30",
            paid: false,
            label: "Lunch",
          },
          { weekday: 1, start: "15:00", end: "15:15", paid: true },
        ],
      });
      expect(
        await calendar
          .setWorkingHours({
            organizationId: org,
            input: {
              tz: "UTC",
              hours: [{ weekday: 2, start: "06:00", end: "14:00", week: 2 }],
              employeeId: crew,
            },
          })
          .orThrow(),
      ).toBe(1);
      expect(
        await calendar
          .workingHours({ organizationId: org, employeeIds: [crew] })
          .orThrow(),
      ).toEqual([
        {
          employeeId: crew,
          tz: "UTC",
          hours: [{ weekday: 2, start: "06:00", end: "14:00", week: 2 }],
        },
      ]);

      await s.as(ada);

      expect(
        await calendar
          .setWorkingHours({
            organizationId: org,
            input: {
              tz: "UTC",
              hours: [{ weekday: 1, start: "09:00", end: "17:00", week: 1 }],
            },
          })
          .orThrow(),
      ).toBe(1);

      const refused = await calendar.setWorkingHours({
        organizationId: org,
        input: { tz: "UTC", hours: [], employeeId: crew },
      });

      expect(refused.ok ? undefined : refused.error.hint).toBe(
        "CALENDAR_FORBIDDEN",
      );

      const invalid = await calendar.setWorkingHours({
        organizationId: org,
        input: {
          tz: "UTC",
          hours: [{ weekday: 1, start: "09:00", end: "17:00", week: 3 }],
        },
      });

      expect(invalid.ok ? undefined : invalid.error.hint).toBe(
        "CALENDAR_HOURS_INVALID",
      );

      await s.as(owner);

      const [adaBusy, bobBusy] = await calendar
        .freeBusy({
          organizationId: org,
          userIds: [ada.id, bob.id],
          range: {
            from: at("2030-03-04T00:00:00Z"),
            until: at("2030-03-12T00:00:00Z"),
          },
        })
        .orThrow();

      expect(strings(adaBusy?.workingHours ?? [])).toEqual([
        "2030-03-04T09:00:00Z/2030-03-04T17:00:00Z",
      ]);
      expect(strings(bobBusy?.workingHours ?? [])).toEqual([
        "2030-03-04T08:00:00Z/2030-03-04T12:00:00Z",
        "2030-03-04T12:30:00Z/2030-03-04T16:00:00Z",
        // The lunch break sits in week 1 only.
        "2030-03-11T10:00:00Z/2030-03-11T14:00:00Z",
      ]);
    } finally {
      await s.close();
    }
  });
});
