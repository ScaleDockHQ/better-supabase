import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createDocumentLinks } from "../../../src/blocks/document-links/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);

      return Promise.resolve(results[fn]);
    },
  };
}

function claims(
  state: "started" | "replay",
  body: unknown = null,
): IdempotencyClaims & { readonly log: string[] } {
  const log: string[] = [];

  return {
    log,
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "h" }),
    complete: () => {
      log.push("complete");

      return AsyncResult.ok(true);
    },
    release: () => {
      log.push("release");

      return AsyncResult.ok(true);
    },
  };
}

const LINK = {
  id: "k1",
  organizationId: "org-1",
  sourceType: "order",
  sourceId: "o1",
  sourceLineId: null,
  targetType: "invoice",
  targetId: "i1",
  targetLineId: null,
  quantity: null,
  amount: null,
  createdBy: null,
  createdAt: "2026-10-22T10:00:00Z",
  releasedAt: null,
  releaseReason: null,
};

const COPY = { targetType: "invoice", targetId: "i1", links: [LINK] };

const CLOSURE = {
  organizationId: "org-1",
  documentType: "order",
  documentId: "o1",
  closed: true,
};

const SOURCE = { type: "order", id: "o1" };

describe("document-links write safety", () => {
  it("claims the key of a copy, a link and a close", async () => {
    const claimed = claims("started");

    const t = transport({
      copy_document: COPY,
      link_documents: [LINK],
      close_document: CLOSURE,
    });

    const links = createDocumentLinks({
      transport: t,
      tenant: "org-1",
      idempotency: claimed,
    });

    await links
      .copy({ source: SOURCE, targetType: "invoice", idempotencyKey: "k1" })
      .orThrow();
    await links
      .link({
        source: SOURCE,
        target: { type: "invoice", id: "i1" },
        idempotencyKey: "k2",
      })
      .orThrow();
    await links.close({ document: SOURCE, idempotencyKey: "k3" }).orThrow();

    expect(claimed.log).toEqual(["complete", "complete", "complete"]);
    expect(t.calls).toHaveLength(3);
  });

  it("answers a replay without calling the database", async () => {
    const t = transport({});

    const links = createDocumentLinks({
      transport: t,
      tenant: "org-1",
      idempotency: claims("replay", COPY),
    });

    const copied = await links
      .copy({ source: SOURCE, targetType: "invoice", idempotencyKey: "k1" })
      .orThrow();

    expect(copied.target).toEqual({ type: "invoice", id: "i1" });
    expect(t.calls).toHaveLength(0);
  });

  it("refuses a key without the idempotency option", async () => {
    const links = createDocumentLinks({
      transport: transport({}),
      tenant: "org-1",
    });

    const result = await links.close({
      document: SOURCE,
      idempotencyKey: "k1",
    });

    expect(result.ok).toBe(false);
  });
});
