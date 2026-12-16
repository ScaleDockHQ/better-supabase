import { describe, expect, it } from "vitest";

import {
  createDocumentLinks,
  documentLinksBlock,
  documentLinksEvents,
} from "../../../src/blocks/document-links/index.ts";

const AT = "2026-10-22T10:00:00Z";

const LINK = {
  id: "k1",
  organizationId: "org-1",
  sourceType: "order",
  sourceId: "o1",
  sourceLineId: "ol1",
  targetType: "invoice",
  targetId: "i1",
  targetLineId: "il1",
  quantity: "6",
  amount: "1200",
  createdBy: "u1",
  createdAt: AT,
  releasedAt: AT,
  releaseReason: "document cancelled",
};

const HEADER_LINK = {
  id: "k2",
  organizationId: "org-1",
  sourceType: "quote",
  sourceId: "q1",
  sourceLineId: null,
  targetType: "order",
  targetId: "o1",
  targetLineId: null,
  quantity: null,
  amount: null,
  createdBy: null,
  createdAt: AT,
  releasedAt: null,
  releaseReason: null,
};

const CLOSURE = {
  organizationId: "org-1",
  documentType: "order",
  documentId: "o1",
  closed: true,
  closedAt: AT,
  closedBy: "u1",
  closeReason: "done",
  reopenedAt: AT,
};

const OPEN_CLOSURE = {
  organizationId: "org-1",
  documentType: "order",
  documentId: "o2",
  closed: false,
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

const ORDER = { type: "order", id: "o1" };

describe("createDocumentLinks", () => {
  it("copies a document with the lines given and without", async () => {
    const fake = fakeTransport({
      copy_document: { targetType: "invoice", targetId: "i1", links: [LINK] },
    });

    const links = createDocumentLinks({
      transport: fake.transport,
      tenant: "org-1",
    });

    const copied = await links
      .copy({
        source: ORDER,
        targetType: "invoice",
        lines: [
          { sourceLineId: "ol1", quantity: 6, targetLineId: "il1", amount: 5n },
          { sourceLineId: "ol2", quantity: "1.5" },
        ],
        params: { dueDays: 14 },
      })
      .orThrow();

    await links.copy({ source: ORDER, targetType: "invoice" }).orThrow();

    expect(copied.target).toEqual({ type: "invoice", id: "i1" });
    expect(copied.links[0]).toMatchObject({
      id: "k1",
      quantity: 6,
      amount: 1200n,
      sourceLineId: "ol1",
      targetLineId: "il1",
      createdBy: "u1",
      releaseReason: "document cancelled",
    });
    expect(copied.links[0]?.releasedAt?.toString()).toBe(
      "2026-10-22T10:00:00Z",
    );
    expect(fake.calls[0]?.[1]).toEqual({
      tenant: "org-1",
      source_type: "order",
      source_id: "o1",
      target_type: "invoice",
      lines: [
        {
          sourceLineId: "ol1",
          quantity: "6",
          targetLineId: "il1",
          amount: "5",
        },
        { sourceLineId: "ol2", quantity: "1.5" },
      ],
      params: { dueDays: 14 },
    });
    expect(fake.calls[1]?.[1]).toMatchObject({ lines: null, params: {} });
  });

  it("links existing documents by line and by header", async () => {
    const fake = fakeTransport({ link_documents: [LINK, HEADER_LINK] });

    const links = createDocumentLinks({
      transport: fake.transport,
      tenant: "org-1",
    });

    const made = await links
      .link({
        source: ORDER,
        target: { type: "invoice", id: "i1" },
        lines: [{ sourceLineId: "ol1", quantity: 1 }],
      })
      .orThrow();

    await links.link({ source: ORDER, target: { type: "invoice", id: "i1" } });

    expect(made[1]).toEqual({
      id: "k2",
      organizationId: "org-1",
      source: { type: "quote", id: "q1" },
      target: { type: "order", id: "o1" },
      kind: "copy",
      createdAt: Temporal.Instant.from(AT),
    });
    expect(fake.calls[1]?.[1]).toMatchObject({ lines: null });
  });

  it("releases, closes, reopens and reads the closure", async () => {
    const fake = fakeTransport({
      release_document_links: 2,
      close_document: CLOSURE,
      reopen_document: OPEN_CLOSURE,
      get_document_closure: OPEN_CLOSURE,
    });

    const links = createDocumentLinks({
      transport: fake.transport,
      tenant: "org-1",
    });

    const released = await links
      .release({ target: { type: "invoice", id: "i1" }, reason: "wrong" })
      .orThrow();

    await links.release({ target: { type: "invoice", id: "i1" } }).orThrow();

    const closed = await links
      .close({ document: ORDER, reason: "done" })
      .orThrow();

    await links.close({ document: ORDER }).orThrow();

    const reopened = await links.reopen(ORDER).orThrow();
    const closure = await links.closure(ORDER).orThrow();

    expect(released).toBe(2);
    expect(closed).toMatchObject({
      closed: true,
      closedBy: "u1",
      closeReason: "done",
      document: ORDER,
    });
    expect(closed.closedAt?.toString()).toBe("2026-10-22T10:00:00Z");
    expect(closed.reopenedAt?.toString()).toBe("2026-10-22T10:00:00Z");
    expect(reopened).toEqual({
      organizationId: "org-1",
      document: { type: "order", id: "o2" },
      closed: false,
    });
    expect(closure.closed).toBe(false);
    expect(fake.calls[0]?.[1]).toMatchObject({ reason: "wrong" });
    expect(fake.calls[1]?.[1]).toMatchObject({ reason: null });
  });

  it("reads the open quantity of each line", async () => {
    const fake = fakeTransport({
      get_document_lines: [
        {
          sourceLineId: "ol1",
          quantity: "10",
          linked: "6",
          open: "4",
          status: "partly",
        },
      ],
    });

    const links = createDocumentLinks({
      transport: fake.transport,
      tenant: "org-1",
    });

    const lines = await links.lines(ORDER).orThrow();

    expect(lines).toEqual([
      {
        sourceLineId: "ol1",
        quantity: 10,
        linked: 6,
        open: 4,
        status: "partly",
      },
    ]);
  });

  it("rejects a quantity that is not a number", async () => {
    const fake = fakeTransport({
      get_document_lines: [
        {
          sourceLineId: "ol1",
          quantity: "many",
          linked: "0",
          open: "0",
          status: "open",
        },
      ],
    });

    const links = createDocumentLinks({
      transport: fake.transport,
      tenant: "org-1",
    });

    const lines = await links.lines(ORDER);

    expect(lines.ok).toBe(false);
  });

  it("lists links with every filter", async () => {
    const fake = fakeTransport({ list_document_links: [LINK] });

    const links = createDocumentLinks({
      transport: fake.transport,
      tenant: "org-1",
    });

    const all = await links.list().orThrow();

    await links
      .list({
        source: ORDER,
        target: { type: "invoice", id: "i1" },
        live: false,
        pageSize: 3,
      })
      .orThrow();

    expect(all).toHaveLength(1);
    expect(fake.calls[0]?.[1]).toEqual({ tenant: "org-1", filters: {} });
    expect(fake.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      filters: {
        sourceType: "order",
        sourceId: "o1",
        targetType: "invoice",
        targetId: "i1",
        live: false,
        limit: 3,
      },
    });
  });

  it("fails without a tenant before calling the database", async () => {
    const fake = fakeTransport({});
    const links = createDocumentLinks({ transport: fake.transport });
    const closed = await links.close({ document: ORDER });

    expect(closed.ok).toBe(false);
    expect(fake.calls).toEqual([]);
  });

  it("exposes its manifest and events", () => {
    expect(documentLinksBlock.name).toBe("document-links");
    expect(documentLinksEvents.types).toEqual([
      "document_link.created",
      "document_link.released",
      "document_closure.closed",
      "document_closure.reopened",
    ]);
  });
});
