import { describe, expect, it } from "vitest";

import {
  createDocumentLifecycle,
  documentLifecycleBlock,
  documentLifecycleEvents,
} from "../../../src/blocks/document-lifecycle/index.ts";

const AT = "2026-10-22T10:00:00Z";

const FULL = {
  id: "l1",
  organizationId: "org-1",
  documentType: "invoice",
  documentId: "d1",
  docstatus: 2,
  name: "INV-1-1",
  rootName: "INV-1",
  amendment: 1,
  amendedFrom: "l0",
  amendedTo: "l2",
  submittedAt: AT,
  submittedBy: "u1",
  cancelledAt: AT,
  cancelledBy: "u2",
  cancelReason: "wrong customer",
  createdAt: AT,
  updatedAt: AT,
};

const DRAFT = {
  organizationId: "org-1",
  documentType: "invoice",
  documentId: "d9",
  docstatus: 0,
};

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        const found = results[fn];

        // SAFETY: a function result in the table is a `Handler`.
        return Promise.resolve(
          typeof found === "function" ? (found as Handler)({ ...args }) : found,
        );
      },
    },
  };
}

const REF = { type: "invoice", id: "d1" };

describe("createDocumentLifecycle", () => {
  it("submits, cancels, amends and reads a document", async () => {
    const fake = fakeTransport({
      submit_document: { ...FULL, docstatus: 1 },
      cancel_document: FULL,
      amend_document: { ...FULL, documentId: "d2", docstatus: 0 },
      get_lifecycle_document: DRAFT,
    });

    const lifecycle = createDocumentLifecycle({
      transport: fake.transport,
      tenant: "org-1",
    });

    const submitted = await lifecycle.submit(REF).orThrow();

    const cancelled = await lifecycle
      .cancel({ document: REF, reason: "x" })
      .orThrow();

    const noReason = await lifecycle.cancel({ document: REF }).orThrow();

    const amended = await lifecycle.amend(REF).orThrow();
    const draft = await lifecycle.get({ type: "invoice", id: "d9" }).orThrow();

    expect(submitted.docstatus).toBe(1);
    expect(submitted.submittedAt?.toString()).toBe("2026-10-22T10:00:00Z");
    expect(cancelled).toMatchObject({
      cancelReason: "wrong customer",
      amendedFrom: "l0",
      amendedTo: "l2",
      amendment: 1,
      rootName: "INV-1",
    });
    expect(noReason.id).toBe("l1");
    expect(amended.documentId).toBe("d2");
    expect(draft).toEqual({ ...DRAFT, amendment: 0 });
    expect(fake.calls.map(([fn]) => fn)).toEqual([
      "submit_document",
      "cancel_document",
      "cancel_document",
      "amend_document",
      "get_lifecycle_document",
    ]);
    expect(fake.calls[1]?.[1]).toEqual({
      doc_type: "invoice",
      doc_id: "d1",
      reason: "x",
    });
    expect(fake.calls[2]?.[1]).toMatchObject({ reason: null });
  });

  it("lists lifecycle rows with its filters", async () => {
    const fake = fakeTransport({ list_lifecycle_documents: [FULL] });

    const lifecycle = createDocumentLifecycle({
      transport: fake.transport,
      tenant: "org-1",
    });

    const all = await lifecycle.list().orThrow();

    const some = await lifecycle
      .list({
        documentType: "invoice",
        docstatus: 2,
        amendedFrom: "l0",
        pageSize: 5,
      })
      .orThrow();

    expect(all).toHaveLength(1);
    expect(some[0]?.name).toBe("INV-1-1");
    expect(fake.calls[0]?.[1]).toEqual({ tenant: "org-1", filters: {} });
    expect(fake.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      filters: {
        documentType: "invoice",
        docstatus: "2",
        amendedFrom: "l0",
        limit: 5,
      },
    });
  });

  it("fails a list without a tenant before calling the database", async () => {
    const fake = fakeTransport({});

    const lifecycle = createDocumentLifecycle({ transport: fake.transport });
    const listed = await lifecycle.list();

    expect(listed.ok).toBe(false);
    expect(fake.calls).toEqual([]);
  });

  it("exposes its manifest and events", () => {
    expect(documentLifecycleBlock.name).toBe("document-lifecycle");
    expect(documentLifecycleEvents.types).toEqual([
      "lifecycle_document.submitted",
      "lifecycle_document.cancelled",
      "lifecycle_document.amended",
    ]);
  });
});
