import type { WorkingTimeRuleSets } from "./working-time-cao.ts";
import type { WorkingTimeShift } from "./working-time.ts";

import { temporal } from "../../core/temporal-required.ts";
import { warnPlannedShift } from "./working-time-cao.ts";

/** What the scheduler optimizes for among the employees that can take a shift. */
export type ScheduleStrategy = "cost" | "balanced" | "preference";

/** A shift to fill, in local wall-clock time. */
export interface OpenShift {
  readonly id: string;
  readonly start: Temporal.PlainDateTime | string;
  readonly end: Temporal.PlainDateTime | string;
  /** How many employees the shift needs. Default 1. */
  readonly headcount?: number | undefined;
  /** Qualifications every assigned employee needs. */
  readonly requires?: readonly string[] | undefined;
}

/** A time window, in local wall-clock time. */
export interface ScheduleWindow {
  readonly from: Temporal.PlainDateTime | string;
  readonly to: Temporal.PlainDateTime | string;
}

/** An employee the scheduler may use. */
export interface ScheduleEmployee {
  readonly id: string;
  /** The cost of an hour, in minor units. Default 0. */
  readonly hourlyCost?: number | undefined;
  readonly qualifications?: readonly string[] | undefined;
  readonly contractType?: string | undefined;
  /** The most minutes in a week. */
  readonly maxMinutesPerWeek?: number | undefined;
  readonly unavailable?: readonly ScheduleWindow[] | undefined;
  /** Windows the employee would like to work. */
  readonly preferred?: readonly ScheduleWindow[] | undefined;
}

/** Why a slot stayed empty, or why an employee was left out. */
export type UnassignedReason =
  | "no_qualified_employee"
  | "unavailable"
  | "overlap"
  | "hours_limit"
  | "working_time";

/** What `autoSchedule` needs. */
export interface AutoScheduleInput {
  readonly shifts: readonly OpenShift[];
  readonly employees: readonly ScheduleEmployee[];
  readonly strategy: ScheduleStrategy;
  /** Shifts already on the roster; they count for rest, hours and overlap. */
  readonly existing?: readonly WorkingTimeShift[] | undefined;
  /** Rules a new shift may not break. Without them only overlap is checked. */
  readonly ruleSets?: WorkingTimeRuleSets | undefined;
}

/** One employee proposed for one slot of a shift. */
export interface DraftAssignment {
  readonly shiftId: string;
  readonly employeeId: string;
  readonly minutes: number;
  readonly cost: number;
  /** The employee asked for a window that covers the shift. */
  readonly preferred: boolean;
}

/** A slot nobody could take. */
export interface UnassignedSlot {
  readonly shiftId: string;
  /** The slot number in the shift, from 1. */
  readonly slot: number;
  readonly reason: UnassignedReason;
  /** How many employees each reason ruled out. */
  readonly ruledOut: Readonly<Partial<Record<UnassignedReason, number>>>;
}

/** The numbers a planner compares drafts by. */
export interface ScheduleKpis {
  readonly slots: number;
  readonly filled: number;
  /** `filled` over `slots`, 0 to 1; 1 when there are no slots. */
  readonly fillRate: number;
  readonly totalMinutes: number;
  readonly totalCost: number;
  readonly minutesByEmployee: Readonly<Record<string, number>>;
  /** The gap in minutes between the busiest and the least busy employee. */
  readonly spreadMinutes: number;
  readonly preferenceHits: number;
}

/** A draft roster. It is never published. */
export interface DraftSchedule {
  /** Always `draft`: the scheduler proposes, a planner publishes. */
  readonly status: "draft";
  readonly assignments: readonly DraftAssignment[];
  readonly unassigned: readonly UnassignedSlot[];
  readonly kpis: ScheduleKpis;
}

const minutesBetween = (
  a: Temporal.PlainDateTime,
  b: Temporal.PlainDateTime,
): number => a.until(b, { largestUnit: "hours" }).total({ unit: "minutes" });

interface Placed {
  readonly start: Temporal.PlainDateTime;
  readonly end: Temporal.PlainDateTime;
}

/**
 * Proposes a draft roster. It fills the shifts in order of start time with the
 * employee the strategy prefers among those who are qualified, available, free,
 * within their weekly hours and, with `ruleSets`, within the working-time
 * rules. `cost` takes the cheapest employee, `balanced` the one with the fewest
 * minutes so far and `preference` one who asked for a window that covers the
 * shift. Ties go to the lower employee id, so the result is repeatable. The
 * function reads and writes nothing; create the shifts from the draft yourself
 * as `draft` status, and publish them as a separate step.
 */
export function autoSchedule(input: AutoScheduleInput): DraftSchedule {
  const { PlainDateTime } = temporal();

  const before = (a: Temporal.PlainDateTime, b: Temporal.PlainDateTime) =>
    PlainDateTime.compare(a, b) < 0;

  const sorted = input.shifts
    .map((shift) => ({
      shift,
      start: PlainDateTime.from(shift.start),
      end: PlainDateTime.from(shift.end),
    }))
    .toSorted(
      (a, b) =>
        PlainDateTime.compare(a.start, b.start) ||
        a.shift.id.localeCompare(b.shift.id),
    );

  const employees = input.employees.toSorted((a, b) =>
    a.id.localeCompare(b.id),
  );

  const roster: WorkingTimeShift[] = [...(input.existing ?? [])];
  const placed = new Map<string, Placed[]>();
  const minutesBy = new Map<string, number>();
  const weekMinutes = new Map<string, number>();

  const weekKey = (id: string, start: Temporal.PlainDateTime) => {
    const date = start.toPlainDate();

    return `${id}|${date.subtract({ days: date.dayOfWeek - 1 }).toString()}`;
  };

  const own = (id: string): Placed[] => {
    const list = placed.get(id) ?? [];

    placed.set(id, list);

    return list;
  };

  for (const shift of input.existing ?? []) {
    const start = PlainDateTime.from(shift.start);
    const end = PlainDateTime.from(shift.end);
    const minutes = minutesBetween(start, end);

    own(shift.employeeId).push({ start, end });
    weekMinutes.set(
      weekKey(shift.employeeId, start),
      (weekMinutes.get(weekKey(shift.employeeId, start)) ?? 0) + minutes,
    );
  }

  const covers = (
    windows: readonly ScheduleWindow[] | undefined,
    start: Temporal.PlainDateTime,
    end: Temporal.PlainDateTime,
  ) =>
    (windows ?? []).some(
      (w) =>
        !before(start, PlainDateTime.from(w.from)) &&
        !before(PlainDateTime.from(w.to), end),
    );

  const touches = (
    windows: readonly ScheduleWindow[] | undefined,
    start: Temporal.PlainDateTime,
    end: Temporal.PlainDateTime,
  ) =>
    (windows ?? []).some(
      (w) =>
        before(start, PlainDateTime.from(w.to)) &&
        before(PlainDateTime.from(w.from), end),
    );

  const contractTypes: Record<string, string> = {};

  for (const employee of employees) {
    if (employee.contractType !== undefined) {
      contractTypes[employee.id] = employee.contractType;
    }
  }

  const assignments: DraftAssignment[] = [];
  const unassigned: UnassignedSlot[] = [];
  let slots = 0;

  for (const { shift, start, end } of sorted) {
    const minutes = minutesBetween(start, end);
    const headcount = shift.headcount ?? 1;

    for (let slot = 1; slot <= headcount; slot += 1) {
      slots += 1;

      const counts = new Map<UnassignedReason, number>();

      const rule = (reason: UnassignedReason) => {
        counts.set(reason, (counts.get(reason) ?? 0) + 1);
      };

      const candidates: { employee: ScheduleEmployee; preferred: boolean }[] =
        [];

      for (const employee of employees) {
        const has = new Set(employee.qualifications);

        if ((shift.requires ?? []).some((q) => !has.has(q))) {
          rule("no_qualified_employee");
        } else if (touches(employee.unavailable, start, end)) {
          rule("unavailable");
        } else if (
          own(employee.id).some(
            (p) => before(p.start, end) && before(start, p.end),
          )
        ) {
          rule("overlap");
        } else if (
          employee.maxMinutesPerWeek !== undefined &&
          (weekMinutes.get(weekKey(employee.id, start)) ?? 0) + minutes >
            employee.maxMinutesPerWeek
        ) {
          rule("hours_limit");
        } else if (
          input.ruleSets &&
          warnPlannedShift(
            roster,
            { id: shift.id, employeeId: employee.id, start, end },
            input.ruleSets,
            contractTypes,
          ).warnings.length > 0
        ) {
          rule("working_time");
        } else {
          candidates.push({
            employee,
            preferred: covers(employee.preferred, start, end),
          });
        }
      }

      const cost = (e: ScheduleEmployee) =>
        Math.round(((e.hourlyCost ?? 0) * minutes) / 60);

      const load = (e: ScheduleEmployee) => minutesBy.get(e.id) ?? 0;

      const ranked = candidates.toSorted((a, b) => {
        const byStrategy =
          input.strategy === "cost"
            ? cost(a.employee) - cost(b.employee)
            : input.strategy === "balanced"
              ? load(a.employee) - load(b.employee)
              : Number(b.preferred) - Number(a.preferred) ||
                load(a.employee) - load(b.employee);

        return byStrategy || a.employee.id.localeCompare(b.employee.id);
      });

      const pick = ranked[0];

      if (!pick) {
        const [primary] = [...counts].toSorted(
          (a, b) => b[1] - a[1] || a[0].localeCompare(b[0]),
        );

        const ruledOut = Object.fromEntries(counts);

        unassigned.push({
          shiftId: shift.id,
          slot,
          reason: primary?.[0] ?? "no_qualified_employee",
          ruledOut,
        });

        continue;
      }

      const { employee } = pick;

      assignments.push({
        shiftId: shift.id,
        employeeId: employee.id,
        minutes,
        cost: cost(employee),
        preferred: pick.preferred,
      });
      own(employee.id).push({ start, end });
      roster.push({ id: shift.id, employeeId: employee.id, start, end });
      minutesBy.set(employee.id, load(employee) + minutes);
      weekMinutes.set(
        weekKey(employee.id, start),
        (weekMinutes.get(weekKey(employee.id, start)) ?? 0) + minutes,
      );
    }
  }

  const minutesByEmployee: Record<string, number> = {};

  for (const employee of employees) {
    minutesByEmployee[employee.id] = minutesBy.get(employee.id) ?? 0;
  }

  const loads = Object.values(minutesByEmployee);

  return {
    status: "draft",
    assignments,
    unassigned,
    kpis: {
      slots,
      filled: assignments.length,
      fillRate: slots === 0 ? 1 : assignments.length / slots,
      totalMinutes: assignments.reduce((sum, a) => sum + a.minutes, 0),
      totalCost: assignments.reduce((sum, a) => sum + a.cost, 0),
      minutesByEmployee,
      spreadMinutes:
        loads.length === 0 ? 0 : Math.max(...loads) - Math.min(...loads),
      preferenceHits: assignments.filter((a) => a.preferred).length,
    },
  };
}
