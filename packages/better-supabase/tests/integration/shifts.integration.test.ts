import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";

import { createQualifications } from "../../src/blocks/qualifications/index.ts";
import { createShifts } from "../../src/blocks/shifts/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = [
  "organizations",
  "outbox",
  "notifications",
  "leave",
  "time-entries",
  "shifts",
];

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

const today = (): Temporal.PlainDate => Temporal.Now.plainDateISO("UTC");

const at = (date: Temporal.PlainDate, time: string): Temporal.Instant =>
  Temporal.Instant.from(`${date.toString()}T${time}:00Z`);

describe.skipIf(!live)("shifts", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("plans, checks, swaps and books shifts", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const driver = await s.user("driver");
      const colleague = await s.user("colleague");
      const outsider = await s.user("outsider");
      await s.install(MODULES);

      const org = await s.organization(owner, {
        member: driver,
        member2: colleague,
      });

      const shifts = createShifts({ transport: sqlTransport(s.sql) });

      await s.as(owner);

      const template = await shifts
        .saveTemplate({
          organizationId: org,
          input: {
            name: "Early",
            startsTime: "06:00",
            endsTime: "14:00",
            weekdays: [1, 2, 3, 4, 5, 6, 7],
            breakMinutes: 30,
          },
        })
        .orThrow();

      const [first, second] = await shifts
        .generate({
          organizationId: org,
          templateId: template.id,
          from: today().add({ days: 3 }),
          until: today().add({ days: 4 }),
        })
        .orThrow();

      expect(first?.startsAt.toString()).toBe(
        at(today().add({ days: 3 }), "06:00").toString(),
      );
      expect(first?.status).toBe("draft");

      const assigned = await shifts
        .assign({ shiftId: first?.id ?? "", userId: driver.id })
        .orThrow();

      expect(assigned).toMatchObject({ status: "assigned", userId: driver.id });
      expect(
        await shifts
          .publish({
            organizationId: org,
            from: today().add({ days: 3 }),
            until: today().add({ days: 4 }),
          })
          .orThrow(),
      ).toBe(2);

      await s.as(colleague);

      expect(
        await shifts
          .upsert({
            organizationId: org,
            input: {
              startsAt: at(today().add({ days: 5 }), "06:00"),
              endsAt: at(today().add({ days: 5 }), "14:00"),
            },
          })
          .then(hint),
      ).toBe("SHIFT_FORBIDDEN");

      const requested = await shifts
        .requestOpenShift(second?.id ?? "")
        .orThrow();

      expect(requested.status).toBe("requested");

      await s.as(owner);

      expect(
        (
          await shifts
            .decideRequest({ assignmentId: requested.id, approve: true })
            .orThrow()
        ).status,
      ).toBe("assigned");

      const onLeaveDay = today().add({ days: 6 });

      const leaveShift = await shifts
        .upsert({
          organizationId: org,
          input: {
            startsAt: at(onLeaveDay, "08:00"),
            endsAt: at(onLeaveDay, "16:00"),
          },
        })
        .orThrow();

      await s.service();
      await s.rows(
        `with t as (
           insert into better_supabase.leave_types (tenant_id, key, name)
           values ($1, 'holiday', 'Holiday') returning id
         )
         insert into better_supabase.leave_requests
           (tenant_id, user_id, type_id, starts_on, ends_on, amount, approved_at)
         select $1, $2, t.id, $3::date, $3::date, 1, now() from t`,
        [org, driver.id, onLeaveDay.toString()],
      );

      await s.as(owner);

      expect(
        await shifts
          .assign({ shiftId: leaveShift.id, userId: driver.id })
          .then(hint),
      ).toBe("SHIFT_ASSIGNMENT_ON_LEAVE");

      const yesterday = today().subtract({ days: 1 });

      const worked = await shifts
        .upsert({
          organizationId: org,
          input: {
            startsAt: at(yesterday, "08:00"),
            endsAt: at(yesterday, "12:00"),
          },
        })
        .orThrow();

      await shifts.assign({ shiftId: worked.id, userId: driver.id }).orThrow();

      const hours = await shifts
        .hours({ organizationId: org, weekStart: yesterday })
        .orThrow();

      expect(hours.find((row) => row.userId === driver.id)).toMatchObject({
        shifts: 2,
        plannedHours: 11.5,
      });

      await s.as(driver);

      const swap = await shifts
        .requestSwap({
          assignmentId: assigned.id,
          toUserId: colleague.id,
          note: "Doctor's appointment",
        })
        .orThrow();

      expect(swap.status).toBe("pending");

      await s.as(owner);

      expect(
        (await shifts.decideSwap({ swapId: swap.id, approve: true }).orThrow())
          .status,
      ).toBe("approved");

      await s.as(colleague);

      expect(await shifts.myShifts().orThrow()).toHaveLength(2);

      await s.service();

      expect(
        await shifts.toTimeEntries({ organizationId: org }).orThrow(),
      ).toBe(1);
      expect(
        await shifts.toTimeEntries({ organizationId: org }).orThrow(),
      ).toBe(0);

      await s.asRole(outsider);

      expect(
        await shifts
          .roster({
            organizationId: org,
            from: today(),
            until: today().add({ days: 7 }),
          })
          .orThrow(),
      ).toEqual([]);

      await s.service();

      const events = await s.rows<{ type: string }>(
        "select type from better_supabase.outbox_events where type like 'shift%'",
      );

      expect(new Set(events.map((row) => row.type))).toEqual(
        new Set([
          "shift.created",
          "shift.status_changed",
          "shift_assignment.status_changed",
          "shift_swap.status_changed",
          "shift.published",
          "shift_assignment.created",
          "shift_assignment.released",
          "shift_swap.requested",
          "shift_swap.decided",
        ]),
      );
    } finally {
      await s.close();
    }
  });

  it("plans employees without an account with owner employee", async () => {
    const s = await BlockSession.open(pool);
    const schema = "sh_employee_it";

    try {
      await s.install(
        [
          "organizations",
          "outbox",
          "notifications",
          "employees",
          "time-entries",
          "qualifications",
          "shifts",
        ],
        {
          // Teams and approvals render before employees and point at its table,
          // so employees stay in the stack's schema.
          modules: {
            "time-entries": { schema },
            qualifications: {
              schema,
              options: { holderTypes: ["member", "employee"] },
            },
            shifts: { schema, options: { owner: "employee" } },
          },
        },
      );

      const owner = await s.user("owner");
      const ada = await s.user("ada");
      const org = await s.organization(owner, { member: ada });
      await s.service();
      const adaEmployee = await s.value<string>("gen_random_uuid()");
      const crew = await s.value<string>("gen_random_uuid()");
      await s.client.query(
        `insert into better_supabase.employees (id, tenant_id, user_id, name) values ($1, $2, $3, 'Ada'), ($4, $2, null, 'Crew')`,
        [adaEmployee, org, ada.id, crew],
      );

      const shifts = createShifts({ transport: sqlTransport(s.sql), schema });

      const qualifications = createQualifications({
        transport: sqlTransport(s.sql),
        schema,
      });

      await s.as(owner);
      await qualifications
        .saveType({
          organizationId: org,
          input: {
            key: "forklift",
            name: "Forklift",
            holderTypes: ["employee"],
          },
        })
        .orThrow();

      const day = today().add({ days: 3 });

      const shift = await shifts
        .upsert({
          organizationId: org,
          input: {
            startsAt: at(day, "06:00"),
            endsAt: at(day, "14:00"),
            requiredQualifications: ["forklift"],
          },
        })
        .orThrow();

      expect(
        await shifts.assign({ shiftId: shift.id, employeeId: crew }).then(hint),
      ).toBe("SHIFT_ASSIGNMENT_UNQUALIFIED");

      await qualifications
        .grant({
          organizationId: org,
          input: {
            typeKey: "forklift",
            holderType: "employee",
            holderId: crew,
          },
        })
        .orThrow();

      const crewShift = await shifts
        .assign({ shiftId: shift.id, employeeId: crew })
        .orThrow();

      expect(crewShift).toMatchObject({ status: "assigned", employeeId: crew });
      expect(crewShift.userId).toBeUndefined();

      const late = await shifts
        .upsert({
          organizationId: org,
          input: { startsAt: at(day, "14:00"), endsAt: at(day, "22:00") },
        })
        .orThrow();

      expect(
        await shifts.assign({ shiftId: late.id, userId: ada.id }).orThrow(),
      ).toMatchObject({ employeeId: adaEmployee, userId: ada.id });

      expect(
        await shifts
          .setAvailability({
            organizationId: org,
            input: {
              onDate: day.add({ days: 1 }),
              kind: "unavailable",
              employeeId: crew,
            },
          })
          .orThrow(),
      ).toMatchObject({ employeeId: crew, kind: "unavailable" });

      const hours = await shifts
        .hours({ organizationId: org, weekStart: day })
        .orThrow();

      expect(hours.find((row) => row.employeeId === crew)).toMatchObject({
        shifts: 1,
        plannedHours: 8,
      });

      await shifts
        .publish({ organizationId: org, from: day, until: day })
        .orThrow();
      await s.as(ada);

      const mine = await shifts.myShifts().orThrow();

      expect(mine.map((row) => row.id)).toEqual([late.id]);
      expect(
        await shifts
          .setAvailability({
            organizationId: org,
            input: { onDate: day, kind: "unavailable", employeeId: crew },
          })
          .then(hint),
      ).toBe("SHIFT_FORBIDDEN");
      expect(
        await shifts
          .setAvailability({
            organizationId: org,
            input: { onDate: day.add({ days: 2 }), kind: "preferred" },
          })
          .orThrow(),
      ).toMatchObject({ employeeId: adaEmployee, userId: ada.id });

      const swap = await shifts
        .requestSwap({
          assignmentId: mine[0]?.assignment.id ?? "",
          toEmployeeId: crew,
        })
        .orThrow();

      expect(swap).toMatchObject({
        fromEmployeeId: adaEmployee,
        toEmployeeId: crew,
        fromUserId: ada.id,
      });
      expect(swap.toUserId).toBeUndefined();
    } finally {
      await s.close();
    }
  });
});
