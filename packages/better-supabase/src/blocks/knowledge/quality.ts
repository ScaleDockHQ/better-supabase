import type { AsyncResult } from "../../core/result.ts";
import type { BlockCall } from "../shared.ts";

import {
  isRecord,
  optionalInstant,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

/** Why a reader found a document not helpful. */
export type KnowledgeFeedbackReason =
  | "outdated"
  | "incorrect"
  | "unclear"
  | "incomplete"
  | "not_relevant"
  | "other";

/** The signals a document is scored on. */
export interface KnowledgeQuality {
  readonly documentId: string;
  readonly title: string;
  readonly status: "pending" | "ready" | "failed" | "stale";
  readonly chunkCount: number;
  readonly updatedAt: Temporal.Instant;
  /** None when nobody reviewed it yet; it then counts from `updatedAt`. */
  readonly reviewedAt?: Temporal.Instant;
  readonly reviewEveryDays: number;
  /** When the document should be reviewed again. */
  readonly dueAt: Temporal.Instant;
  /** `dueAt` has passed. */
  readonly stale: boolean;
  readonly helpful: number;
  readonly notHelpful: number;
  /** Not helpful votes per reason. */
  readonly reasons: Readonly<Partial<Record<KnowledgeFeedbackReason, number>>>;
}

/** A document past its review date. */
export interface StaleKnowledgeDocument {
  readonly documentId: string;
  readonly title: string;
  readonly reviewedAt?: Temporal.Instant;
  readonly dueAt: Temporal.Instant;
}

/** One check of the AI readiness score. */
export interface ReadinessCheck {
  readonly key: "embedded" | "title" | "fresh" | "feedback" | "length";
  readonly passed: boolean;
  /** The points it is worth out of 100. */
  readonly weight: number;
}

/** How ready a document is for an assistant to answer from. */
export interface KnowledgeReadiness {
  /** 0 to 100: the weights of the passed checks. */
  readonly score: number;
  readonly checks: readonly ReadinessCheck[];
}

export interface ReadinessOptions {
  /** The fewest votes before the not helpful share counts. Default 3. */
  readonly minimumVotes?: number;
  /** The highest not helpful share that still passes. Default 0.3. */
  readonly maxNotHelpful?: number;
  /** The fewest characters a title needs to describe the document. Default 10. */
  readonly minimumTitle?: number;
}

/** Freshness and feedback on the knowledge client. */
export interface KnowledgeQualityMethods {
  /** The signals of one document the caller can read. */
  quality(input: {
    documentId: string;
    defaultDays?: number;
  }): AsyncResult<KnowledgeQuality>;
  /**
   * The caller's documents of an organization past their review date, oldest
   * first. One without its own interval is due `defaultDays` (default 180)
   * after its last review or change.
   */
  stale(input: {
    organizationId: string;
    defaultDays?: number;
  }): AsyncResult<StaleKnowledgeDocument[]>;
  /**
   * Marks a document reviewed now and optionally sets how often it should be.
   * The owner, a knowledge manager or the service role may review.
   */
  review(input: {
    documentId: string;
    everyDays?: number;
  }): AsyncResult<KnowledgeQuality>;
  /**
   * Records the caller's vote, replacing an earlier one. A not helpful vote
   * needs a reason.
   */
  rate(input: {
    documentId: string;
    helpful: boolean;
    reason?: KnowledgeFeedbackReason;
    comment?: string;
  }): AsyncResult<KnowledgeQuality>;
}

const REASONS: ReadonlySet<string> = new Set<KnowledgeFeedbackReason>([
  "outdated",
  "incorrect",
  "unclear",
  "incomplete",
  "not_relevant",
  "other",
]);

function isReason(value: string): value is KnowledgeFeedbackReason {
  return REASONS.has(value);
}

function reasonsOf(
  value: unknown,
): Partial<Record<KnowledgeFeedbackReason, number>> {
  const counts: Partial<Record<KnowledgeFeedbackReason, number>> = {};

  if (isRecord(value)) {
    for (const [reason, count] of Object.entries(value)) {
      if (isReason(reason)) {
        counts[reason] = Number(count);
      }
    }
  }

  return counts;
}

function qualityOf(value: unknown): KnowledgeQuality {
  const row = recordOf(value, "knowledge_document_quality");
  const status = textOf(row["status"]);
  const reviewedAt = optionalInstant(row["reviewedAt"]);

  return {
    documentId: textOf(row["documentId"]),
    title: textOf(row["title"]),
    status:
      status === "ready" || status === "failed" || status === "stale"
        ? status
        : "pending",
    chunkCount: Number(row["chunkCount"]),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...(reviewedAt ? { reviewedAt } : {}),
    reviewEveryDays: Number(row["reviewEveryDays"]),
    dueAt: requiredInstant(row["dueAt"], "dueAt"),
    stale: row["stale"] === true,
    helpful: Number(row["helpful"]),
    notHelpful: Number(row["notHelpful"]),
    reasons: reasonsOf(row["reasons"]),
  };
}

function staleOf(value: unknown): StaleKnowledgeDocument {
  const row = recordOf(value, "stale_knowledge_documents");
  const reviewedAt = optionalInstant(row["reviewedAt"]);

  return {
    documentId: textOf(row["documentId"]),
    title: textOf(row["title"]),
    ...(reviewedAt ? { reviewedAt } : {}),
    dueAt: requiredInstant(row["dueAt"], "dueAt"),
  };
}

/**
 * Scores how ready a document is for an assistant to answer from, out of 100:
 * embedded (30), reviewed within its interval (25), readers find it helpful
 * (20), it has enough chunks to say something (15) and a title that describes
 * it (10). A document with too few votes passes the feedback check.
 */
export function aiReadiness(
  quality: KnowledgeQuality,
  options: ReadinessOptions = {},
): KnowledgeReadiness {
  const minimumVotes = options.minimumVotes ?? 3;
  const maxNotHelpful = options.maxNotHelpful ?? 0.3;
  const minimumTitle = options.minimumTitle ?? 10;
  const votes = quality.helpful + quality.notHelpful;

  const checks: ReadinessCheck[] = [
    { key: "embedded", passed: quality.status === "ready", weight: 30 },
    { key: "fresh", passed: !quality.stale, weight: 25 },
    {
      key: "feedback",
      passed:
        votes < minimumVotes || quality.notHelpful / votes <= maxNotHelpful,
      weight: 20,
    },
    { key: "length", passed: quality.chunkCount > 0, weight: 15 },
    {
      key: "title",
      passed: quality.title.trim().length >= minimumTitle,
      weight: 10,
    },
  ];

  return {
    score: checks.reduce(
      (total, check) => total + (check.passed ? check.weight : 0),
      0,
    ),
    checks,
  };
}

/** The freshness and feedback methods of the knowledge client, over its `call`. */
export function qualityMethods(call: BlockCall): KnowledgeQualityMethods {
  return {
    quality: ({ documentId, defaultDays }) =>
      call(
        "knowledge_document_quality",
        { document_id: documentId, default_days: defaultDays },
        qualityOf,
      ),
    stale: ({ organizationId, defaultDays }) =>
      call(
        "stale_knowledge_documents",
        { tenant: organizationId, default_days: defaultDays },
        (value) => recordsOf(value, "stale_knowledge_documents").map(staleOf),
      ),
    review: ({ documentId, everyDays }) =>
      call(
        "review_knowledge_document",
        { document_id: documentId, every_days: everyDays },
        qualityOf,
      ),
    rate: ({ documentId, helpful, reason, comment }) =>
      call(
        "rate_knowledge_document",
        { document_id: documentId, helpful, reason, comment },
        qualityOf,
      ),
  };
}
