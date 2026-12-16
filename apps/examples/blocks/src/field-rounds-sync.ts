import type { FormAnswers, Forms } from "better-supabase/blocks/forms";
import type { Inspections } from "better-supabase/blocks/inspections";
import type {
  Maintenance,
  MaintenanceCalibrationResult,
} from "better-supabase/blocks/maintenance";
import type { CrudEntryLike, PackTableRoute } from "better-supabase/powersync";

import { dbError, err, ok } from "better-supabase";
import { Temporal } from "temporal-polyfill";

const RESULTS: readonly MaintenanceCalibrationResult[] = [
  "pass",
  "fail",
  "adjusted",
];

const isResult = (value: unknown): value is MaintenanceCalibrationResult =>
  RESULTS.some((each) => each === value);

const text = (entry: CrudEntryLike, column: string): string | undefined => {
  const value = entry.opData?.[column];

  return value === null || value === undefined ? undefined : String(value);
};

const instant = (value: string | undefined): Temporal.Instant | undefined => {
  try {
    return value === undefined ? undefined : Temporal.Instant.from(value);
  } catch {
    return undefined;
  }
};

/** PowerSync keeps a `jsonb` column as JSON text. */
const answersOf = (value: string): FormAnswers | undefined => {
  try {
    // SAFETY: the column holds the form's answers, and `saveChecklist` checks
    // them against the form's schema.
    return JSON.parse(value) as FormAnswers;
  } catch {
    return undefined;
  }
};

const incomplete = (what: string) =>
  Promise.resolve(err(dbError("invalid_request", what)));

/** The writable tables of `maintenanceRound`. */
export interface MaintenanceRoundRoutes {
  readonly readings: PackTableRoute;
  readonly calibrations: PackTableRoute;
}

/** The writable tables of `inspectionVisit`. */
export interface InspectionVisitRoutes {
  readonly findings: PackTableRoute;
  readonly checklists: PackTableRoute;
}

/**
 * The upload routes of `maintenanceRound`. A reading carries the time it was
 * read, so one that is sent twice counts once.
 */
export function maintenanceRoundRoutes(
  maintenance: Pick<Maintenance, "recordCalibration" | "recordReading">,
): MaintenanceRoundRoutes {
  return {
    readings: {
      write: (entry) => {
        const meterId = text(entry, "meter_id");
        const value = text(entry, "value");
        const readAt = instant(text(entry, "read_at"));

        return meterId === undefined ||
          value === undefined ||
          readAt === undefined
          ? incomplete("a reading needs a meter, a value and a time")
          : maintenance.recordReading({ meterId, value, readAt });
      },
    },
    calibrations: {
      write: (entry) => {
        const instrument = text(entry, "instrument");
        const performedAt = instant(text(entry, "performed_at"));
        const dueAt = instant(text(entry, "due_at"));
        const result = entry.opData?.["result"];

        return instrument === undefined ||
          performedAt === undefined ||
          dueAt === undefined ||
          !isResult(result)
          ? incomplete("a calibration needs an instrument, times and a result")
          : maintenance.recordCalibration({
              instrument,
              performedAt,
              dueAt,
              result,
              assetId: text(entry, "asset_id") ?? null,
              reference: text(entry, "reference") ?? null,
            });
      },
    },
  };
}

/**
 * The upload routes of `inspectionVisit`. The checklist's submission names its
 * inspection, and `saveChecklist` checks the user may fill it in.
 */
export function inspectionVisitRoutes(
  inspections: Pick<Inspections, "addFinding" | "saveChecklist">,
  forms: Pick<Forms, "getSubmission">,
): InspectionVisitRoutes {
  return {
    findings: {
      write: (entry) => {
        const inspectionId = text(entry, "inspection_id");
        const type = text(entry, "type");
        const title = text(entry, "title");

        return inspectionId === undefined ||
          type === undefined ||
          title === undefined
          ? incomplete("a finding needs an inspection, a type and a title")
          : inspections.addFinding({
              inspectionId,
              input: {
                type,
                title,
                description: text(entry, "description") ?? null,
                clause: text(entry, "clause") ?? null,
                evidence: text(entry, "evidence") ?? null,
              },
            });
      },
    },
    checklists: {
      read: async (id) => {
        const submission = await forms.getSubmission(id);

        if (!submission.ok) {
          return submission.error.kind === "not_found" ? ok(null) : submission;
        }

        return ok({ status: submission.data.status });
      },
      write: async (entry) => {
        const submission = await forms.getSubmission(entry.id);

        if (!submission.ok) {
          return submission;
        }

        const inspectionId = submission.data.subjectId;

        if (entry.op !== "PATCH" || inspectionId === undefined) {
          return err(
            dbError("unsupported", "the device only fills in a checklist"),
          );
        }

        const answers = text(entry, "answers");

        return inspections.saveChecklist({
          inspectionId,
          answers:
            (answers === undefined ? undefined : answersOf(answers)) ??
            submission.data.answers,
          draft: text(entry, "status") !== "submitted",
        });
      },
    },
  };
}
