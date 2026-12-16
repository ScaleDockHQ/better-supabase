import { describe, expect, it } from "vitest";

import { createDocumentLinks } from "../../../src/blocks/document-links/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-12-16T10:00:00Z";
const PAYMENT = { type: "payment", id: "p1" };

const TRACE = {
  documents: [
    {
      type: "invoice",
      id: "i1",
      kind: "lineage",
      depth: 1,
      direction: "sources",
      via: PAYMENT,
      releasedAt: null,
    },
    {
      type: "refund",
      id: "r1",
      kind: "copy",
      depth: 1,
      direction: "targets",
      via: PAYMENT,
      releasedAt: AT,
    },
  ],
  truncated: true,
};

const clientOver = (
  results: Parameters<typeof fieldsTransport>[0],
): {
  readonly transport: ReturnType<typeof fieldsTransport>;
  readonly links: ReturnType<typeof createDocumentLinks>;
} => {
  const transport = fieldsTransport(results);

  return {
    transport,
    links: createDocumentLinks({ transport, tenant: "org-1" }),
  };
};

describe("documentLinks.trace", () => {
  it("reads the documents on both sides with how each was reached", async () => {
    const { links, transport } = clientOver({ trace_document: () => TRACE });

    const trace = await links
      .trace({ document: PAYMENT, direction: "both", maxDepth: 3 })
      .orThrow();

    expect(trace).toEqual({
      documents: [
        {
          type: "invoice",
          id: "i1",
          kind: "lineage",
          depth: 1,
          direction: "sources",
          via: PAYMENT,
        },
        {
          type: "refund",
          id: "r1",
          kind: "copy",
          depth: 1,
          direction: "targets",
          via: PAYMENT,
          releasedAt: Temporal.Instant.from(AT),
        },
      ],
      truncated: true,
    });
    expect(transport.calls).toEqual([
      [
        "trace_document",
        {
          tenant: "org-1",
          doc_type: "payment",
          doc_id: "p1",
          direction: "both",
          max_depth: 3,
        },
      ],
    ]);
  });

  it("walks to the sources by default", async () => {
    const { links, transport } = clientOver({
      trace_document: () => ({ documents: [], truncated: false }),
    });

    expect(await links.trace({ document: PAYMENT }).orThrow()).toEqual({
      documents: [],
      truncated: false,
    });
    expect(transport.calls[0]?.[1]).toMatchObject({
      direction: "sources",
      max_depth: 20,
    });
  });
});

describe("link kinds", () => {
  it("passes the kind of a link and reads it back", async () => {
    const { links, transport } = clientOver({
      link_documents: () => [
        {
          id: "k1",
          organizationId: "org-1",
          sourceType: "deal",
          sourceId: "d1",
          targetType: "quote",
          targetId: "q1",
          kind: "lineage",
          createdAt: AT,
        },
      ],
    });

    const [link] = await links
      .link({
        source: { type: "deal", id: "d1" },
        target: { type: "quote", id: "q1" },
        kind: "lineage",
      })
      .orThrow();

    expect(link?.kind).toBe("lineage");
    expect(transport.calls[0]?.[1]).toMatchObject({ kind: "lineage" });
  });

  it("asks for the lines as one target type sees them", async () => {
    const { links, transport } = clientOver({ get_document_lines: () => [] });

    await links
      .lines({ type: "order", id: "o1", targetType: "invoice" })
      .orThrow();
    await links.lines({ type: "order", id: "o1" }).orThrow();

    expect(transport.calls.map(([, args]) => args["target_type"])).toEqual([
      "invoice",
      null,
    ]);
  });
});
