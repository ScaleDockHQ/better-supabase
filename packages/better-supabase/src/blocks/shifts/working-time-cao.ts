import type {
  WorkingTimeReport,
  WorkingTimeRule,
  WorkingTimeRuleSet,
  WorkingTimeShift,
  WorkingTimeViolation,
} from "./working-time.ts";

import { checkWorkingTime } from "./working-time.ts";

/**
 * What a collective agreement (CAO) or a contract type changes on a base rule
 * set. A rule with the id of a base rule replaces it in place, any other rule
 * is added, and `remove` drops base rules by id.
 */
export interface CaoRuleSet {
  readonly name: string;
  readonly night?: WorkingTimeRuleSet["night"] | undefined;
  readonly rules?: readonly WorkingTimeRule[] | undefined;
  readonly remove?: readonly string[] | undefined;
}

/**
 * Builds a rule set from a base set, such as `DUTCH_WORKING_TIME_RULES`, and a
 * CAO's changes. The base is never changed.
 */
export function defineWorkingTimeRuleSet(
  base: WorkingTimeRuleSet,
  cao: CaoRuleSet,
): WorkingTimeRuleSet {
  const removed = new Set(cao.remove);
  const own = new Map((cao.rules ?? []).map((rule) => [rule.id, rule]));
  const used = new Set<string>();

  const rules: WorkingTimeRule[] = [];

  for (const rule of base.rules) {
    if (removed.has(rule.id)) {
      continue;
    }

    const replacement = own.get(rule.id);

    if (replacement) {
      used.add(rule.id);
    }

    rules.push(replacement ?? rule);
  }

  for (const rule of cao.rules ?? []) {
    if (!used.has(rule.id)) {
      rules.push(rule);
    }
  }

  const ids = rules.map((rule) => rule.id);

  if (new Set(ids).size !== ids.length) {
    throw new RangeError(`Rule ids in ${cao.name} must be unique`);
  }

  return Object.freeze({
    name: cao.name,
    night: cao.night ?? base.night,
    rules: Object.freeze(rules),
  });
}

/** The rule set for each contract type, and the one for any other type. */
export interface WorkingTimeRuleSets {
  readonly default: WorkingTimeRuleSet;
  readonly byContractType: Readonly<Record<string, WorkingTimeRuleSet>>;
}

/** The rule set of a contract type, or the default when it has none. */
export function ruleSetForContract(
  sets: WorkingTimeRuleSets,
  contractType: string | undefined,
): WorkingTimeRuleSet {
  return (
    (contractType === undefined
      ? undefined
      : Object.hasOwn(sets.byContractType, contractType)
        ? sets.byContractType[contractType]
        : undefined) ?? sets.default
  );
}

/** A roster check per contract type, plus the combined report. */
export interface ContractWorkingTimeReport extends WorkingTimeReport {
  /** The rule set name that checked each employee id. */
  readonly ruleSetByEmployee: Readonly<Record<string, string>>;
}

/**
 * Checks each employee's shifts against the rule set of that employee's
 * contract type. `contractTypes` maps an employee id to a contract type, such
 * as `"zero_hours"` or `"fixed_term"`; an employee without one uses the default
 * set.
 */
export function checkWorkingTimeByContract(
  roster: readonly WorkingTimeShift[],
  sets: WorkingTimeRuleSets,
  contractTypes: Readonly<Record<string, string>> = {},
): ContractWorkingTimeReport {
  const groups = new Map<WorkingTimeRuleSet, { shifts: WorkingTimeShift[] }>();

  const ruleSetByEmployee: Record<string, string> = {};

  for (const shift of roster) {
    const set = ruleSetForContract(
      sets,
      Object.hasOwn(contractTypes, shift.employeeId)
        ? contractTypes[shift.employeeId]
        : undefined,
    );

    ruleSetByEmployee[shift.employeeId] = set.name;

    const group = groups.get(set) ?? { shifts: [] };

    group.shifts.push(shift);
    groups.set(set, group);
  }

  const violations: WorkingTimeViolation[] = [];
  const byShift: Record<string, number> = {};
  const byEmployee: Record<string, number> = {};

  for (const [set, group] of groups) {
    const report = checkWorkingTime(group.shifts, set);

    violations.push(...report.violations);

    for (const [id, count] of Object.entries(report.byShift)) {
      byShift[id] = count;
    }

    for (const [id, count] of Object.entries(report.byEmployee)) {
      byEmployee[id] = count;
    }
  }

  return {
    violations,
    count: violations.length,
    byShift,
    byEmployee,
    ruleSetByEmployee,
  };
}

/**
 * The warning for one planned shift: the violations the roster has with the
 * shift added, that involve it. A planner can still save the shift; the warning
 * is not a refusal.
 */
export interface PlannedShiftWarning {
  readonly shiftId: string;
  readonly warnings: readonly WorkingTimeViolation[];
  /** Violations in the whole roster with the shift added. */
  readonly count: number;
}

/**
 * Checks a shift a planner is about to add or move against the roster, so the
 * planner sees the broken rules before saving. Pass the roster without the
 * shift; a shift in `roster` with the same id is replaced, which covers a
 * move.
 */
export function warnPlannedShift(
  roster: readonly WorkingTimeShift[],
  planned: WorkingTimeShift,
  sets: WorkingTimeRuleSets,
  contractTypes: Readonly<Record<string, string>> = {},
): PlannedShiftWarning {
  const next = [...roster.filter((shift) => shift.id !== planned.id), planned];
  const report = checkWorkingTimeByContract(next, sets, contractTypes);

  return {
    shiftId: planned.id,
    warnings: report.violations.filter((violation) =>
      violation.shiftIds.includes(planned.id),
    ),
    count: report.count,
  };
}

/** What changed between two reports of the same roster. */
export interface WorkingTimeReportDiff {
  readonly added: readonly WorkingTimeViolation[];
  readonly resolved: readonly WorkingTimeViolation[];
  /** The count after the change, for the live counter. */
  readonly count: number;
  /** The change in the count. */
  readonly delta: number;
}

const violationKey = (violation: WorkingTimeViolation): string =>
  [
    violation.ruleId,
    violation.employeeId,
    violation.week?.toString() ?? "",
    violation.shiftIds.join(","),
  ].join("|");

/**
 * Compares the reports before and after an edit, for a live counter that also
 * says which violations the edit caused or fixed.
 */
export function diffWorkingTimeReports(
  before: WorkingTimeReport,
  after: WorkingTimeReport,
): WorkingTimeReportDiff {
  const old = new Set(before.violations.map(violationKey));
  const current = new Set(after.violations.map(violationKey));

  return {
    added: after.violations.filter((v) => !old.has(violationKey(v))),
    resolved: before.violations.filter((v) => !current.has(violationKey(v))),
    count: after.count,
    delta: after.count - before.count,
  };
}
