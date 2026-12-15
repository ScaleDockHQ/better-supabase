import type { PayrollLine, PayrollRun } from "./payroll-export.ts";

import { temporal } from "../../core/temporal-required.ts";
import { enumOrThrow, optionalText, recordOf, recordsOf } from "../shared.ts";

/** Why a source item is not in a run yet. */
export const PAYROLL_OPEN_SOURCES = [
  "running_time",
  "unapproved_time",
  "pending_leave",
] as const;

export type PayrollOpenSource = (typeof PAYROLL_OPEN_SOURCES)[number];

/**
 * Items of the run's period that the run leaves out, for one person: time
 * entries still running, entries of weeks not yet approved, or leave nobody
 * decided on yet.
 */
export interface PayrollOpenItem {
  readonly source: PayrollOpenSource;
  readonly userId?: string;
  readonly employeeId?: string;
  readonly count: number;
}

/** Reads the result of `check_payroll_run_input`. */
export function openItemsOf(value: unknown, fn: string): PayrollOpenItem[] {
  return recordsOf(value, fn).map((entry) => {
    const row = recordOf(entry, fn);
    const userId = optionalText(row["userId"]);
    const employeeId = optionalText(row["employeeId"]);

    return {
      source: enumOrThrow(
        row["source"],
        PAYROLL_OPEN_SOURCES,
        "payroll open item source",
      ),
      ...(userId ? { userId } : {}),
      ...(employeeId ? { employeeId } : {}),
      count: Number(row["count"]),
    };
  });
}

export interface PayrollComparisonOptions {
  /**
   * The share a quantity may move against the previous run before it is
   * flagged, such as `0.25` for 25 percent. Default `0.25`.
   */
  readonly threshold?: number;
  /**
   * A change smaller than this many units is never flagged, so one extra hour
   * on a small line is no finding. Default `1`.
   */
  readonly minimumChange?: number;
}

/** Why a line of the current run differs from the previous run. */
export type PayrollDeviationReason = "new" | "missing" | "changed";

/** One line that moved more than the threshold against the previous run. */
export interface PayrollDeviation {
  /** The person, by employee when the line has one, otherwise by user. */
  readonly person: string;
  readonly employeeName?: string;
  readonly kind: PayrollLine["kind"];
  readonly code?: string;
  readonly unit: PayrollLine["unit"];
  readonly previous: number;
  readonly current: number;
  /** `current - previous`. */
  readonly change: number;
  /** `change / previous`, or `undefined` for a new line. */
  readonly share?: number;
  readonly reason: PayrollDeviationReason;
}

function personOf(line: PayrollLine): string {
  return line.employeeId ?? line.userId ?? line.id;
}

function keyOf(line: PayrollLine): string {
  return [personOf(line), line.kind, line.code ?? "", line.unit].join("|");
}

function totals(run: PayrollRun): Map<string, PayrollLine> {
  const byKey = new Map<string, PayrollLine>();

  for (const line of run.lines) {
    const key = keyOf(line);
    const found = byKey.get(key);

    byKey.set(
      key,
      found === undefined
        ? line
        : { ...found, quantity: found.quantity + line.quantity },
    );
  }

  return byKey;
}

function round(value: number): number {
  return Math.round(value * 100) / 100;
}

function deviationOf(
  current: PayrollLine | undefined,
  previous: PayrollLine | undefined,
  options: Required<PayrollComparisonOptions>,
): PayrollDeviation | undefined {
  const line = current ?? previous;

  if (line === undefined) {
    return undefined;
  }

  const now = current?.quantity ?? 0;
  const before = previous?.quantity ?? 0;
  const change = round(now - before);

  if (Math.abs(change) < options.minimumChange) {
    return undefined;
  }

  const share = before === 0 ? undefined : change / before;

  if (share !== undefined && Math.abs(share) <= options.threshold) {
    return undefined;
  }

  let reason: PayrollDeviationReason = "changed";

  if (previous === undefined) {
    reason = "new";
  } else if (current === undefined) {
    reason = "missing";
  }

  return {
    person: personOf(line),
    ...(line.employeeName ? { employeeName: line.employeeName } : {}),
    kind: line.kind,
    ...(line.code ? { code: line.code } : {}),
    unit: line.unit,
    previous: before,
    current: now,
    change,
    ...(share === undefined ? {} : { share: round(share) }),
    reason,
  };
}

/**
 * The output check of a payroll run: each person's line that moved more than
 * `threshold` against the previous run, and lines that appear or disappear.
 * Lines match by person, kind, code and unit. Pure: pass two runs, for example
 * the current draft and the last exported run.
 */
export function comparePayrollRuns(
  current: PayrollRun,
  previous: PayrollRun,
  options: PayrollComparisonOptions = {},
): PayrollDeviation[] {
  const resolved: Required<PayrollComparisonOptions> = {
    threshold: options.threshold ?? 0.25,
    minimumChange: options.minimumChange ?? 1,
  };

  const now = totals(current);
  const before = totals(previous);
  const keys = new Set([...now.keys(), ...before.keys()]);
  const found: PayrollDeviation[] = [];

  for (const key of keys) {
    const deviation = deviationOf(now.get(key), before.get(key), resolved);

    if (deviation !== undefined) {
      found.push(deviation);
    }
  }

  return found.toSorted(
    (a, b) =>
      Math.abs(b.change) - Math.abs(a.change) ||
      a.person.localeCompare(b.person),
  );
}

/**
 * The exported run that ends last before `run` starts, from a list of
 * summaries, or `undefined` when there is none.
 */
export function previousExportedRun<
  T extends Pick<PayrollRun, "id" | "status" | "periodFrom" | "periodTo">,
>(run: Pick<PayrollRun, "periodFrom">, runs: readonly T[]): T | undefined {
  const { PlainDate } = temporal();
  let best: T | undefined;

  for (const candidate of runs) {
    if (
      candidate.status === "exported" &&
      PlainDate.compare(candidate.periodTo, run.periodFrom) < 0 &&
      (best === undefined ||
        PlainDate.compare(candidate.periodTo, best.periodTo) > 0)
    ) {
      best = candidate;
    }
  }

  return best;
}
