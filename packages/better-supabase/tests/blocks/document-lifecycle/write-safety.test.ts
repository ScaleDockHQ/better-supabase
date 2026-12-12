import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createDocumentLifecycle } from "../../../src/blocks/document-lifecycle/index.ts";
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

const ROW = {
  organizationId: "org-1",
  documentType: "invoice",
  documentId: "d2",
  docstatus: 0,
};

const REF = { type: "invoice", id: "d1" };

describe("document-lifecycle write safety", () => {
  it("claims the key of an amendment", async () => {
    const claimed = claims("started");
    const t = transport({ amend_document: ROW });

    const lifecycle = createDocumentLifecycle({
      transport: t,
      idempotency: claimed,
    });

    await lifecycle.amend({ ...REF, idempotencyKey: "k1" }).orThrow();

    expect(claimed.log).toEqual(["complete"]);
    expect(t.calls).toEqual([
      ["amend_document", { doc_type: "invoice", doc_id: "d1" }],
    ]);
  });

  it("answers a replay without calling the database", async () => {
    const t = transport({});

    const lifecycle = createDocumentLifecycle({
      transport: t,
      idempotency: claims("replay", ROW),
    });

    const replayed = await lifecycle
      .amend({ ...REF, idempotencyKey: "k1" })
      .orThrow();

    expect(replayed.documentId).toBe("d2");
    expect(t.calls).toHaveLength(0);
  });

  it("amends without a key as before", async () => {
    const t = transport({ amend_document: ROW });
    const lifecycle = createDocumentLifecycle({ transport: t });

    await lifecycle.amend(REF).orThrow();

    expect(t.calls).toHaveLength(1);
  });

  it("refuses a key without the idempotency option", async () => {
    const lifecycle = createDocumentLifecycle({ transport: transport({}) });

    expect((await lifecycle.amend({ ...REF, idempotencyKey: "k1" })).ok).toBe(
      false,
    );
  });
});
