import { describe, expect, it } from "vitest";

import type { KnowledgeQuality } from "../../../src/blocks/knowledge/index.ts";

import {
  aiReadiness,
  createKnowledge,
} from "../../../src/blocks/knowledge/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-12-15T10:00:00Z";
const DUE = "2027-06-13T10:00:00Z";

const ROW = {
  documentId: "d1",
  title: "Opening hours of the workshop",
  status: "ready",
  chunkCount: 3,
  updatedAt: AT,
  reviewedAt: null,
  reviewEveryDays: 180,
  dueAt: DUE,
  stale: false,
  helpful: 4,
  notHelpful: 1,
  reasons: { outdated: 1, unknown: 2 },
};

const QUALITY: KnowledgeQuality = {
  documentId: "d1",
  title: "Opening hours of the workshop",
  status: "ready",
  chunkCount: 3,
  updatedAt: Temporal.Instant.from(AT),
  reviewEveryDays: 180,
  dueAt: Temporal.Instant.from(DUE),
  stale: false,
  helpful: 4,
  notHelpful: 1,
  reasons: { outdated: 1 },
};

describe("aiReadiness", () => {
  it("scores a ready, fresh and helpful document 100", () => {
    expect(aiReadiness(QUALITY).score).toBe(100);
  });

  it("drops the points of each failed check", () => {
    const readiness = aiReadiness({
      ...QUALITY,
      status: "pending",
      stale: true,
      helpful: 1,
      notHelpful: 3,
      chunkCount: 0,
      title: "FAQ",
    });

    expect(readiness.score).toBe(0);
    expect(readiness.checks.every((check) => !check.passed)).toBe(true);
  });

  it("passes the feedback check below the vote minimum", () => {
    const readiness = aiReadiness(
      { ...QUALITY, helpful: 0, notHelpful: 2 },
      { minimumVotes: 3 },
    );

    expect(
      readiness.checks.find((check) => check.key === "feedback")?.passed,
    ).toBe(true);
    expect(
      aiReadiness(
        { ...QUALITY, helpful: 0, notHelpful: 2 },
        { minimumVotes: 2 },
      ).score,
    ).toBe(80);
  });

  it("takes a shorter title and a higher not helpful share as options", () => {
    expect(
      aiReadiness(
        { ...QUALITY, title: "FAQ", helpful: 1, notHelpful: 2 },
        { minimumTitle: 3, maxNotHelpful: 0.7 },
      ).score,
    ).toBe(100);
  });
});

describe("knowledge quality methods", () => {
  it("maps quality, stale, review and rate calls", async () => {
    const transport = fieldsTransport({
      knowledge_document_quality: () => ROW,
      stale_knowledge_documents: () => [
        { documentId: "d1", title: "Old", reviewedAt: AT, dueAt: DUE },
        { documentId: "d2", title: "Never", reviewedAt: null, dueAt: DUE },
      ],
      review_knowledge_document: () => ({
        ...ROW,
        reviewedAt: AT,
        status: "failed",
      }),
      rate_knowledge_document: () => ({ ...ROW, status: "other" }),
    });

    const knowledge = createKnowledge({ transport });

    expect(
      await knowledge.quality({ documentId: "d1", defaultDays: 90 }).orThrow(),
    ).toEqual(QUALITY);

    const stale = await knowledge.stale({ organizationId: "o1" }).orThrow();

    expect(stale).toEqual([
      {
        documentId: "d1",
        title: "Old",
        reviewedAt: Temporal.Instant.from(AT),
        dueAt: Temporal.Instant.from(DUE),
      },
      { documentId: "d2", title: "Never", dueAt: Temporal.Instant.from(DUE) },
    ]);

    const reviewed = await knowledge
      .review({ documentId: "d1", everyDays: 30 })
      .orThrow();

    expect(reviewed.reviewedAt).toEqual(Temporal.Instant.from(AT));
    expect(reviewed.status).toBe("failed");

    const rated = await knowledge
      .rate({ documentId: "d1", helpful: false, reason: "unclear" })
      .orThrow();

    expect(rated.status).toBe("pending");
    expect(transport.calls).toEqual([
      ["knowledge_document_quality", { document_id: "d1", default_days: 90 }],
      ["stale_knowledge_documents", { tenant: "o1", default_days: undefined }],
      ["review_knowledge_document", { document_id: "d1", every_days: 30 }],
      [
        "rate_knowledge_document",
        {
          document_id: "d1",
          helpful: false,
          reason: "unclear",
          comment: undefined,
        },
      ],
    ]);
  });

  it("reads missing reasons as none", async () => {
    const transport = fieldsTransport({
      knowledge_document_quality: () => ({ ...ROW, reasons: null }),
    });

    const quality = await createKnowledge({ transport })
      .quality({ documentId: "d1" })
      .orThrow();

    expect(quality.reasons).toEqual({});
  });
});
