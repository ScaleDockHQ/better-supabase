import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createPrintFormats } from "../../../src/blocks/print-formats/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-10-22T10:00:00.123456Z";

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
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "holder" }),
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

const HEAD = {
  id: "h1",
  organizationId: "org-1",
  name: "default",
  version: 2,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

const FORMAT = {
  id: "f1",
  organizationId: "org-1",
  documentType: "invoice",
  name: "default",
  paper: "A4",
  orientation: "portrait",
  margins: { top: 20, right: 20, bottom: 20, left: 20 },
  version: 1,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

const PRINTED = {
  id: "p1",
  organizationId: "org-1",
  documentType: "invoice",
  documentId: "d1",
  formatVersion: 1,
  format: FORMAT,
  htmlHash: "a".repeat(64),
  pdfHash: "b".repeat(64),
  printedAt: AT,
};

describe("print-formats write safety", () => {
  it("sends the updatedAt you read as expectedVersion with a save", async () => {
    const t = transport({
      upsert_letterhead: HEAD,
      upsert_print_format: FORMAT,
    });

    const client = createPrintFormats({ transport: t, tenant: "org-1" });
    const head = await client.saveLetterhead({ active: true }).orThrow();

    await client
      .saveLetterhead({ active: false, expectedVersion: head.updatedAt })
      .orThrow();
    await client
      .saveFormat({
        documentType: "invoice",
        css: "p {}",
        expectedVersion: head.updatedAt,
      })
      .orThrow();

    expect(t.calls[0]?.[1]["fields"]).toEqual({ active: true });
    expect(t.calls[1]?.[1]["fields"]).toEqual({
      active: false,
      expectedVersion: AT,
    });
    expect(t.calls[2]?.[1]["fields"]).toEqual({
      css: "p {}",
      expectedVersion: AT,
    });
  });

  it("runs a save and a record once per idempotencyKey", async () => {
    const t = transport({
      upsert_letterhead: HEAD,
      upsert_print_format: FORMAT,
      record_printed_document: PRINTED,
    });

    const started = claims("started");

    const client = createPrintFormats({
      transport: t,
      tenant: "org-1",
      idempotency: started,
    });

    await client.saveLetterhead({ idempotencyKey: "k1" }).orThrow();
    await client
      .saveFormat({ documentType: "invoice", idempotencyKey: "k2" })
      .orThrow();
    await client
      .record({
        documentType: "invoice",
        documentId: "d1",
        htmlHash: "a".repeat(64),
        pdfHash: "b".repeat(64),
        idempotencyKey: "k3",
      })
      .orThrow();

    expect(t.calls).toHaveLength(3);
    expect(started.log).toEqual(["complete", "complete", "complete"]);
  });

  it("returns the first result on a replay without calling the database", async () => {
    const t = transport({});

    const client = createPrintFormats({
      transport: t,
      tenant: "org-1",
      idempotency: claims("replay", PRINTED),
    });

    const printed = await client
      .record({
        documentType: "invoice",
        documentId: "d1",
        htmlHash: "a".repeat(64),
        pdfHash: "b".repeat(64),
        idempotencyKey: "k3",
      })
      .orThrow();

    expect(printed.id).toBe("p1");
    expect(t.calls).toHaveLength(0);
  });

  it("refuses an idempotencyKey without the idempotency option", async () => {
    const client = createPrintFormats({
      transport: transport({ upsert_letterhead: HEAD }),
      tenant: "org-1",
    });

    const result = await client.saveLetterhead({ idempotencyKey: "k1" });

    expect(result.ok).toBe(false);
  });
});
