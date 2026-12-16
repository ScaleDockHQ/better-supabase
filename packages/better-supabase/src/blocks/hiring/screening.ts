import type { AsyncResult } from "../../core/result.ts";
import type { ApplicationDetail, Application } from "./hiring.ts";

import { temporal } from "../../core/temporal-required.ts";
import {
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** One knockout question of a job: an answer outside `accepted` rejects. */
export interface KnockoutQuestion {
  readonly id: string;
  readonly jobId: string;
  readonly position: number;
  readonly question: string;
  /** The answers that pass, such as `["yes"]` or `[2, 3, 4]`. */
  readonly accepted: readonly unknown[];
}

/** The result of answering a job's knockout questions. */
export interface KnockoutResult {
  readonly passed: boolean;
  /** The ids of the questions answered wrong or not at all. */
  readonly failed: readonly string[];
  /** The application, rejected with the reason `knockout` when it failed. */
  readonly application: Readonly<Record<string, unknown>>;
}

/** An active application that stayed in its stage past the stage's limit. */
export interface OverdueApplication {
  readonly applicationId: string;
  readonly jobId: string;
  readonly stageId: string;
  readonly stageName?: string;
  readonly ownerId?: string;
  readonly enteredAt: Temporal.Instant;
  /** The stage's `rottingAfterDays`. */
  readonly maxDays: number;
  readonly overdueDays: number;
}

/** How long a closed application is kept. */
export interface ApplicationRetention {
  readonly applicationId: string;
  readonly retainUntil: Temporal.Instant;
  /** When the candidate consented to a longer term. */
  readonly consentAt?: Temporal.Instant;
  /** When the candidate was asked to consent. */
  readonly askedAt?: Temporal.Instant;
  /** `retainUntil` has passed: `eraseExpired` deletes it. */
  readonly expired: boolean;
}

/** Screening and retention on the hiring client. */
export interface HiringScreening {
  /** A job's knockout questions in order. */
  knockoutQuestions(jobId: string): AsyncResult<KnockoutQuestion[]>;
  /** Replaces a job's knockout questions. Needs `hiring.manage`. */
  saveKnockoutQuestions(input: {
    jobId: string;
    questions: readonly {
      readonly question: string;
      readonly accepted: readonly unknown[];
    }[];
  }): AsyncResult<KnockoutQuestion[]>;
  /**
   * Records the answers, by question id. A wrong or missing answer rejects the
   * application with the reason `knockout`.
   */
  answerKnockout(input: {
    applicationId: string;
    answers: Readonly<Record<string, unknown>>;
  }): AsyncResult<KnockoutResult>;
  /**
   * The active applications past their stage's `rottingAfterDays`, oldest
   * first: the digest to send each morning.
   */
  overdue(organizationId: string): AsyncResult<OverdueApplication[]>;
  /**
   * The closed applications whose retention runs out within `withinDays`
   * (default 7). One without a term is kept `defaultDays` (default 28) after it
   * closed. Ask these candidates for consent before they expire.
   */
  retentionDue(input: {
    organizationId: string;
    defaultDays?: number;
    withinDays?: number;
  }): AsyncResult<ApplicationRetention[]>;
  /**
   * Records that the candidate was asked (`asked`) or consented to keep the
   * application until `until` (at most two years ahead).
   */
  setRetention(input: {
    applicationId: string;
    until?: Temporal.Instant;
    asked?: boolean;
  }): AsyncResult<ApplicationRetention>;
  /** Deletes the closed applications whose retention ran out; returns how many. */
  eraseExpired(organizationId: string): AsyncResult<number>;
}

type Call = <T>(
  fn: string,
  args: Record<string, unknown>,
  map: (value: unknown) => T,
) => AsyncResult<T>;

function recordsOrValues(value: unknown): readonly unknown[] {
  return Array.isArray(value) ? value.map((item: unknown) => item) : [];
}

function questionOf(value: unknown): KnockoutQuestion {
  const row = recordOf(value, "knockout_questions");

  return {
    id: textOf(row["id"]),
    jobId: textOf(row["jobId"]),
    position: Number(row["position"]),
    question: textOf(row["question"]),
    accepted: recordsOrValues(row["accepted"]),
  };
}

function overdueOf(value: unknown): OverdueApplication {
  const row = recordOf(value, "overdue_applications");
  const stageName = optionalText(row["stageName"]);
  const ownerId = optionalText(row["ownerId"]);

  return {
    applicationId: textOf(row["applicationId"]),
    jobId: textOf(row["jobId"]),
    stageId: textOf(row["stageId"]),
    ...(stageName ? { stageName } : {}),
    ...(ownerId ? { ownerId } : {}),
    enteredAt: requiredInstant(row["enteredAt"], "enteredAt"),
    maxDays: Number(row["maxDays"]),
    overdueDays: Number(row["overdueDays"]),
  };
}

function retentionOf(value: unknown): ApplicationRetention {
  const row = recordOf(value, "application_retention");
  const consentAt = optionalInstant(row["consentAt"]);
  const askedAt = optionalInstant(row["askedAt"]);

  return {
    applicationId: textOf(row["applicationId"]),
    retainUntil: requiredInstant(row["retainUntil"], "retainUntil"),
    ...(consentAt ? { consentAt } : {}),
    ...(askedAt ? { askedAt } : {}),
    expired: row["expired"] === true,
  };
}

function knockoutOf(value: unknown): KnockoutResult {
  const row = recordOf(value, "answer_knockout_questions");

  return {
    passed: row["passed"] === true,
    failed: Array.isArray(row["failed"]) ? row["failed"].map(String) : [],
    application: isRecord(row["application"]) ? { ...row["application"] } : {},
  };
}

/** The screening methods of the hiring client, over its `call`. */
export function screeningMethods(call: Call): HiringScreening {
  return {
    knockoutQuestions: (jobId) =>
      call("knockout_questions", { job: jobId }, (value) =>
        recordsOf(value, "knockout_questions").map(questionOf),
      ),
    saveKnockoutQuestions: ({ jobId, questions }) =>
      call(
        "save_knockout_questions",
        {
          job: jobId,
          questions: questions.map((entry) => ({
            question: entry.question,
            accepted: [...entry.accepted],
          })),
        },
        (value) => recordsOf(value, "save_knockout_questions").map(questionOf),
      ),
    answerKnockout: ({ applicationId, answers }) =>
      call(
        "answer_knockout_questions",
        { application: applicationId, answers: { ...answers } },
        knockoutOf,
      ),
    overdue: (organizationId) =>
      call("overdue_applications", { tenant: organizationId }, (value) =>
        recordsOf(value, "overdue_applications").map(overdueOf),
      ),
    retentionDue: ({ organizationId, defaultDays, withinDays }) =>
      call(
        "applications_due_for_retention",
        {
          tenant: organizationId,
          default_days: defaultDays ?? 28,
          within_days: withinDays ?? 7,
        },
        (value) =>
          recordsOf(value, "applications_due_for_retention").map(retentionOf),
      ),
    setRetention: ({ applicationId, until, asked }) =>
      call(
        "set_application_retention",
        {
          application: applicationId,
          until: until?.toString() ?? null,
          asked: asked ?? false,
        },
        retentionOf,
      ),
    eraseExpired: (organizationId) =>
      call("erase_expired_applications", { tenant: organizationId }, Number),
  };
}

/** The keys that identify the candidate, which a blind review leaves out. */
const IDENTITY: ReadonlySet<string> = new Set([
  "candidate",
  "source",
  "ownerId",
]);

/** What a blind review leaves out of an application. */
export interface BlindReviewOptions {
  /**
   * Extra field names to remove from `fields`, such as `["photo", "age"]`. The
   * candidate, its source and its owner are always removed.
   */
  readonly hide?: readonly string[];
}

/** An application as a blind reviewer sees it: no candidate, source or owner. */
export type BlindApplication = Omit<
  Application,
  "candidate" | "source" | "ownerId"
> & { readonly blind: true };

/**
 * Removes what identifies the candidate from an application, so a reviewer
 * scores the work and not the person: the candidate, the source, the owner and
 * the `hide` fields. Show the full application again once the reviewer has
 * submitted a scorecard.
 */
export function blindApplication(
  application: Application | ApplicationDetail,
  options: BlindReviewOptions = {},
): BlindApplication {
  const hidden = new Set(options.hide);
  const { fields } = application;

  const kept = Object.fromEntries(
    Object.entries(application).filter(
      ([key]) => key !== "fields" && !IDENTITY.has(key),
    ),
  );

  return {
    // SAFETY: kept is the application without the IDENTITY keys, which is the
    // Omit that BlindApplication names.
    ...(kept as Omit<BlindApplication, "blind">),
    ...(fields === undefined
      ? {}
      : {
          fields: Object.fromEntries(
            Object.entries(fields).filter(([key]) => !hidden.has(key)),
          ),
        }),
    blind: true,
  };
}

/** A job as a job board publishes it. */
export interface JobPublication {
  readonly jobId: string;
  /** The board's own id for the posting. */
  readonly externalId: string;
  readonly url?: string;
  readonly publishedAt: Temporal.Instant;
}

/**
 * Publishes a job on an external job board, such as Werk.nl. Versioned: a
 * breaking change ships a new `apiVersion`. A board package implements it;
 * `memoryJobPublisher` is the in-memory fake for tests.
 */
export interface JobPublisher {
  readonly apiVersion: 1;
  /** The board's name, such as `werk.nl`. */
  readonly name: string;
  publish(job: {
    readonly id: string;
    readonly title: string;
    readonly description?: string;
    readonly location?: string;
    readonly employmentType?: string;
  }): Promise<JobPublication>;
  /** Takes the posting down; a posting that is already gone is no error. */
  withdraw(publication: JobPublication): Promise<void>;
}

/** An in-memory `JobPublisher` that keeps what it published, for tests. */
export function memoryJobPublisher(
  name = "memory",
): JobPublisher & { readonly published: ReadonlyMap<string, JobPublication> } {
  const published = new Map<string, JobPublication>();

  return {
    apiVersion: 1,
    name,
    published,
    publish: (job) => {
      const publication: JobPublication = {
        jobId: job.id,
        externalId: `${name}-${job.id}`,
        publishedAt: temporal().Now.instant(),
      };

      published.set(job.id, publication);

      return Promise.resolve(publication);
    },
    withdraw: (publication) => {
      published.delete(publication.jobId);

      return Promise.resolve();
    },
  };
}
