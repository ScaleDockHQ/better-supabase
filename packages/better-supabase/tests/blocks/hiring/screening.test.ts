import { describe, expect, it } from "vitest";

import type { Application } from "../../../src/blocks/hiring/index.ts";

import {
  blindApplication,
  createHiring,
  memoryJobPublisher,
} from "../../../src/blocks/hiring/index.ts";
import { temporal } from "../../../src/core/temporal-required.ts";
import { fieldsTransport } from "../fields-transport.ts";

const { Instant } = temporal();
const AT = "2026-12-01T09:00:00Z";

describe("hiring screening on the client", () => {
  it("saves and reads knockout questions and answers them", async () => {
    const question = {
      id: "q1",
      jobId: "j1",
      position: 0,
      question: "Driving licence?",
      accepted: ["yes"],
    };

    const transport = fieldsTransport({
      save_knockout_questions: () => [question],
      knockout_questions: () => [question],
      answer_knockout_questions: () => ({
        passed: false,
        failed: ["q1"],
        application: { id: "a1", state: "rejected" },
      }),
    });

    const hiring = createHiring({ transport });

    const saved = await hiring.saveKnockoutQuestions({
      jobId: "j1",
      questions: [{ question: "Driving licence?", accepted: ["yes"] }],
    });

    expect(saved.ok && saved.data).toEqual([question]);
    expect((await hiring.knockoutQuestions("j1")).ok).toBe(true);

    const answered = await hiring.answerKnockout({
      applicationId: "a1",
      answers: { q1: "no" },
    });

    expect(answered.ok && answered.data).toEqual({
      passed: false,
      failed: ["q1"],
      application: { id: "a1", state: "rejected" },
    });
    expect(transport.calls.map(([fn]) => fn)).toEqual([
      "save_knockout_questions",
      "knockout_questions",
      "answer_knockout_questions",
    ]);
  });

  it("reads overdue applications, retention and erasure", async () => {
    const transport = fieldsTransport({
      overdue_applications: () => [
        {
          applicationId: "a1",
          jobId: "j1",
          stageId: "s1",
          stageName: "Screening",
          ownerId: null,
          enteredAt: AT,
          maxDays: 3,
          overdueDays: 2,
        },
      ],
      applications_due_for_retention: () => [
        {
          applicationId: "a2",
          retainUntil: AT,
          consentAt: null,
          askedAt: AT,
          expired: true,
        },
      ],
      set_application_retention: () => ({
        applicationId: "a2",
        retainUntil: "2027-12-01T09:00:00Z",
        consentAt: AT,
        askedAt: AT,
        expired: false,
      }),
      erase_expired_applications: () => 2,
    });

    const hiring = createHiring({ transport });
    const late = await hiring.overdue("org-1");

    expect(late.ok && late.data).toEqual([
      {
        applicationId: "a1",
        jobId: "j1",
        stageId: "s1",
        stageName: "Screening",
        enteredAt: Instant.from(AT),
        maxDays: 3,
        overdueDays: 2,
      },
    ]);

    const due = await hiring.retentionDue({ organizationId: "org-1" });

    expect(due.ok && due.data[0]?.expired).toBe(true);
    expect(transport.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      default_days: 28,
      within_days: 7,
    });

    const kept = await hiring.setRetention({
      applicationId: "a2",
      until: Instant.from("2027-12-01T09:00:00Z"),
    });

    expect(kept.ok && kept.data.consentAt?.toString()).toBe(AT);
    expect(transport.calls[2]?.[1]).toEqual({
      application: "a2",
      until: "2027-12-01T09:00:00Z",
      asked: false,
    });

    const erased = await hiring.eraseExpired("org-1");

    expect(erased.ok && erased.data).toBe(2);
  });
});

describe("blindApplication", () => {
  it("removes the candidate, source, owner and hidden fields", () => {
    const application: Application = {
      id: "a1",
      jobId: "j1",
      candidate: { type: "person", id: "p1" },
      source: "referral",
      ownerId: "u1",
      stageId: "s1",
      state: "active",
      createdAt: Instant.from(AT),
      fields: { photo: "p.jpg", portfolio: "https://example.com" },
    };

    const blind = blindApplication(application, { hide: ["photo"] });

    expect(blind).toEqual({
      id: "a1",
      jobId: "j1",
      stageId: "s1",
      state: "active",
      createdAt: Instant.from(AT),
      fields: { portfolio: "https://example.com" },
      blind: true,
    });

    const { fields: _fields, ...withoutFields } = application;

    expect(blindApplication(withoutFields)).not.toHaveProperty("fields");
  });
});

describe("memoryJobPublisher", () => {
  it("publishes and withdraws a job", async () => {
    const board = memoryJobPublisher("werk.nl");
    const posted = await board.publish({ id: "j1", title: "Mechanic" });

    expect(board.apiVersion).toBe(1);
    expect(posted.externalId).toBe("werk.nl-j1");
    expect(board.published.has("j1")).toBe(true);

    await board.withdraw(posted);

    expect(board.published.size).toBe(0);
  });
});
