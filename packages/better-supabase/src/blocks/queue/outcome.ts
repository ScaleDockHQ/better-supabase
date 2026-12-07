import { isRecord } from "../../core/guards.ts";

export const PERMANENT_JOB_CODE = "JOB_PERMANENT";

const SKIPPED: unique symbol = Symbol.for("better-supabase.job-skipped");

export interface JobOutcome {
  readonly outcome: "skipped";
  readonly reason: string;
}

export interface SkippedJob extends JobOutcome {
  readonly [SKIPPED]: true;
}

export function skipJob(reason: string): SkippedJob {
  return { outcome: "skipped", reason, [SKIPPED]: true };
}

export function skippedOf(value: unknown): JobOutcome | undefined {
  if (
    typeof value !== "object" ||
    value === null ||
    !(SKIPPED in value) ||
    value[SKIPPED] !== true ||
    !("outcome" in value) ||
    value.outcome !== "skipped"
  ) {
    return undefined;
  }

  return {
    outcome: "skipped",
    reason: "reason" in value ? String(value.reason) : "",
  };
}

const PERMANENT: unique symbol = Symbol.for("better-supabase.job-permanent");

export class PermanentJobError extends Error {
  readonly retry = false as const;

  constructor(message: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "PermanentJobError";
    Object.defineProperty(this, PERMANENT, { value: true });
  }
}

export function isPermanent(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    PERMANENT in error &&
    error[PERMANENT] === true
  );
}

export function permanentResultError(error: unknown): boolean {
  return isRecord(error) && error["retry"] === false;
}
