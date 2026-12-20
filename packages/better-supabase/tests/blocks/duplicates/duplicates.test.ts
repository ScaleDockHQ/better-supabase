import { describe, expect, it } from "vitest";

import {
  createDuplicates,
  duplicatesBlock,
  duplicatesEvents,
} from "../../../src/blocks/duplicates/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-01T00:00:00Z";

const CANDIDATE = {
  id: "c1",
  organizationId: "o",
  subjectType: "customer",
  recordA: "a",
  recordB: "b",
  reasons: ["email", "name"],
  status: "open",
  decidedBy: null,
  decidedAt: null,
  createdAt: AT,
};

const MERGE = {
  id: "m1",
  organizationId: "o",
  subjectType: "customer",
  survivorId: "a",
  mergedId: "b",
  snapshot: { name: "Piet" },
  mergedBy: "u1",
  mergedAt: AT,
};

describe("duplicates client", () => {
  it("scans, lists, dismisses, merges and resolves", async () => {
    const fake = fieldsTransport({
      scan_duplicates: () => ({ added: 4 }),
      list_duplicate_candidates: () => ({
        items: [CANDIDATE],
        nextCursor: `${AT}|c1`,
      }),
      dismiss_duplicate: () => ({
        ...CANDIDATE,
        status: "rejected",
        decidedBy: "u1",
        decidedAt: AT,
      }),
      merge_duplicates: () => MERGE,
      merge_duplicate_candidate: () => ({
        ...MERGE,
        snapshot: null,
        mergedBy: null,
      }),
      resolve_merged_record: () => ({
        subjectType: "customer",
        subjectId: "a",
        merged: true,
        requestedId: "b",
      }),
      list_duplicate_merges: () => ({ items: [MERGE], nextCursor: null }),
    });

    const duplicates = createDuplicates({ transport: fake });

    expect(
      await duplicates
        .scan({ organizationId: "o", subjectType: "customer", maxPairs: 10 })
        .orThrow(),
    ).toBe(4);

    await duplicates.scan({ organizationId: "o" });

    const page = await duplicates
      .candidates({
        organizationId: "o",
        subjectType: "customer",
        status: "open",
        limit: 5,
        cursor: "previous",
      })
      .orThrow();

    expect(page.nextCursor).toBe(`${AT}|c1`);
    expect(page.items[0]).toEqual({
      id: "c1",
      organizationId: "o",
      subjectType: "customer",
      recordA: "a",
      recordB: "b",
      reasons: ["email", "name"],
      status: "open",
      createdAt: Temporal.Instant.from(AT),
    });

    await duplicates.candidates({ organizationId: "o" });

    const dismissed = await duplicates.dismiss("c1").orThrow();

    expect(dismissed.status).toBe("rejected");
    expect(dismissed.decidedBy).toBe("u1");
    expect(dismissed.decidedAt?.toString()).toBe("2026-10-01T00:00:00Z");

    const merged = await duplicates
      .merge({
        organizationId: "o",
        keep: { type: "customer", id: "a" },
        drop: "b",
      })
      .orThrow();

    expect(merged).toEqual({
      id: "m1",
      organizationId: "o",
      subjectType: "customer",
      survivorId: "a",
      mergedId: "b",
      snapshot: { name: "Piet" },
      mergedBy: "u1",
      mergedAt: Temporal.Instant.from(AT),
    });

    const plain = await duplicates
      .mergeCandidate({ candidateId: "c1", keep: "a" })
      .orThrow();

    expect(plain.snapshot).toBeUndefined();
    expect(plain.mergedBy).toBeUndefined();

    expect(
      await duplicates
        .resolve({ organizationId: "o", record: { type: "customer", id: "b" } })
        .orThrow(),
    ).toEqual({
      record: { type: "customer", id: "a" },
      merged: true,
      requestedId: "b",
    });

    const merges = await duplicates
      .merges({
        organizationId: "o",
        subjectType: "customer",
        limit: 5,
        cursor: "previous",
      })
      .orThrow();

    expect(merges.items).toHaveLength(1);
    expect(merges.nextCursor).toBeNull();

    await duplicates.merges({ organizationId: "o" });

    expect(fake.calls).toEqual([
      [
        "scan_duplicates",
        { tenant: "o", subject_type: "customer", max_pairs: 10 },
      ],
      ["scan_duplicates", { tenant: "o", subject_type: null, max_pairs: null }],
      [
        "list_duplicate_candidates",
        {
          tenant: "o",
          subject_type: "customer",
          status: "open",
          page_size: 5,
          cursor: "previous",
        },
      ],
      [
        "list_duplicate_candidates",
        {
          tenant: "o",
          subject_type: null,
          status: null,
          page_size: null,
          cursor: null,
        },
      ],
      ["dismiss_duplicate", { candidate_id: "c1" }],
      [
        "merge_duplicates",
        { tenant: "o", subject_type: "customer", keep: "a", drop: "b" },
      ],
      ["merge_duplicate_candidate", { candidate_id: "c1", keep: "a" }],
      [
        "resolve_merged_record",
        { tenant: "o", subject_type: "customer", subject_id: "b" },
      ],
      [
        "list_duplicate_merges",
        {
          tenant: "o",
          subject_type: "customer",
          page_size: 5,
          cursor: "previous",
        },
      ],
      [
        "list_duplicate_merges",
        { tenant: "o", subject_type: null, page_size: null, cursor: null },
      ],
    ]);
  });

  it("reads a numeric count as text and a count that is not one fails", async () => {
    const duplicates = createDuplicates({
      transport: fieldsTransport({
        scan_duplicates: () => ({ added: "7" }),
        list_duplicate_candidates: () => ({
          items: [{ ...CANDIDATE, status: "gone" }],
          nextCursor: null,
        }),
      }),
    });

    expect(await duplicates.scan({ organizationId: "o" }).orThrow()).toBe(7);
    expect((await duplicates.candidates({ organizationId: "o" })).ok).toBe(
      false,
    );
  });

  it("declares its manifest and events", () => {
    expect(duplicatesBlock.name).toBe("duplicates");
    expect([...duplicatesEvents.types].toSorted()).toEqual([
      "duplicate_candidate.rejected",
      "duplicate_merge.created",
      "subject.merged",
    ]);
  });
});
