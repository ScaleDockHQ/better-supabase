import { describe, expect, it } from "vitest";

import type {
  PdfRenderer,
  PrintedDocument,
  ResolvedPrintFormat,
} from "../../../src/blocks/print-formats/index.ts";

import {
  composeHtml,
  createPrinter,
} from "../../../src/blocks/print-formats/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { ok, AsyncResult } from "../../../src/core/result.ts";

const AT = Temporal.Instant.from("2026-10-22T10:00:00Z");

const letterhead = (footer: string) => ({
  id: "h1",
  organizationId: "org-1",
  name: "default",
  senderName: "Acme",
  footer,
  version: 1,
  active: true,
  createdAt: AT,
  updatedAt: AT,
});

const format = (footer: string): ResolvedPrintFormat => ({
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
  letterhead: letterhead(footer),
});

const DOC = { type: "invoice", id: "d1" };

// A renderer whose PDF is the HTML's bytes, so equal HTML gives an equal PDF.
const renderer: PdfRenderer = {
  name: "test",
  render: (input) => Promise.resolve(new TextEncoder().encode(input.html)),
};

/** A fake `print-formats` client over an in-memory list of printed rows. */
function fakeFormats(current: { footer: string }) {
  const rows: PrintedDocument[] = [];
  const calls: string[] = [];

  return {
    rows,
    calls,
    formats: {
      resolve: () => {
        calls.push("resolve");

        return AsyncResult.ok(format(current.footer));
      },
      printed: () => {
        calls.push("printed");

        return AsyncResult.ok([...rows].toReversed());
      },
      record: (input: {
        htmlHash: string;
        pdfHash: string;
        pdfPath?: string;
        byteSize?: number;
        renderer?: string;
      }) => {
        calls.push("record");

        const resolved = format(current.footer);
        const { letterhead: head, ...bare } = resolved;

        const row: PrintedDocument = {
          id: `p${String(rows.length + 1)}`,
          organizationId: "org-1",
          documentType: "invoice",
          documentId: "d1",
          formatVersion: 1,
          format: bare,
          ...(head === undefined ? {} : { letterhead: head }),
          htmlHash: input.htmlHash,
          pdfHash: input.pdfHash,
          ...(input.pdfPath === undefined ? {} : { pdfPath: input.pdfPath }),
          ...(input.byteSize === undefined ? {} : { byteSize: input.byteSize }),
          ...(input.renderer === undefined ? {} : { renderer: input.renderer }),
          printedAt: AT,
        };

        rows.push(row);

        return AsyncResult.ok(row);
      },
    },
  };
}

describe("createPrinter", () => {
  it("prints, stores and records a document", async () => {
    const fake = fakeFormats({ footer: "v1" });
    const stored: string[] = [];

    const printer = createPrinter({
      formats: fake.formats,
      renderer,
      store: (_pdf, info) => {
        stored.push(info.pdfHash);

        return Promise.resolve(`printed/${info.documentId}.pdf`);
      },
    });

    const result = await printer
      .print({
        document: DOC,
        body: "<p>Invoice 1</p>",
        title: "Invoice 1",
        legalEntityId: "e1",
        locale: "en",
        name: "default",
      })
      .orThrow();

    expect(result.fromIssued).toBe(false);
    expect(result.unchanged).toBe(true);
    expect(result.html).toContain("<p>Invoice 1</p>");
    expect(result.html).toContain("v1");
    expect(result.printed.pdfPath).toBe("printed/d1.pdf");
    expect(result.printed.byteSize).toBe(result.pdf.byteLength);
    expect(result.printed.renderer).toBe("test");
    expect(stored).toEqual([result.printed.pdfHash]);
    expect(fake.calls).toEqual(["printed", "resolve", "record"]);
  });

  it("renders the same invoice twice from the issued snapshot after the letterhead changes", async () => {
    const current = { footer: "v1" };
    const fake = fakeFormats(current);
    const printer = createPrinter({ formats: fake.formats, renderer });

    const first = await printer
      .print({ document: DOC, body: "<p>Invoice 1</p>" })
      .orThrow();

    current.footer = "v2 changed";

    const again = await printer
      .print({ document: DOC, body: "<p>Invoice 1</p>" })
      .orThrow();

    const fresh = await printer
      .print({ document: DOC, body: "<p>Invoice 1</p>", issued: false })
      .orThrow();

    expect(again.fromIssued).toBe(true);
    expect(again.unchanged).toBe(true);
    expect(again.html).toBe(first.html);
    expect([...again.pdf]).toEqual([...first.pdf]);
    expect(again.printed.id).toBe(first.printed.id);
    expect(fresh.fromIssued).toBe(false);
    expect(fresh.html).toContain("v2 changed");
    expect(fresh.html).not.toBe(first.html);
    expect(fake.rows).toHaveLength(2);
  });

  it("reports an issued reprint whose body changed", async () => {
    const fake = fakeFormats({ footer: "v1" });
    const printer = createPrinter({ formats: fake.formats, renderer });

    await printer.print({ document: DOC, body: "<p>A</p>" }).orThrow();

    const again = await printer
      .print({ document: DOC, body: "<p>B</p>" })
      .orThrow();

    expect(again.fromIssued).toBe(true);
    expect(again.unchanged).toBe(false);
  });

  it("composes the same HTML as composeHtml", async () => {
    const fake = fakeFormats({ footer: "v1" });
    const printer = createPrinter({ formats: fake.formats, renderer });

    const result = await printer
      .print({ document: DOC, body: "<p>x</p>", locale: "de", title: "T" })
      .orThrow();

    const resolved = format("v1");

    expect(result.html).toBe(
      composeHtml({
        body: "<p>x</p>",
        format: resolved,
        letterhead: resolved.letterhead,
        locale: "de",
        title: "T",
      }),
    );
  });

  it("refuses an empty body", async () => {
    const fake = fakeFormats({ footer: "v1" });
    const printer = createPrinter({ formats: fake.formats, renderer });
    const result = await printer.print({ document: DOC, body: "  " });

    expect(result.ok).toBe(false);
    expect(fake.calls).toEqual([]);
  });

  it("returns the error of the lookups and the record", async () => {
    const failure = dbError("forbidden", "no");

    const lookup = createPrinter({
      formats: {
        printed: () => AsyncResult.err(failure),
        resolve: () => AsyncResult.ok(format("v1")),
        record: () => AsyncResult.err(failure),
      },
      renderer,
    });

    const resolveFails = createPrinter({
      formats: {
        printed: () => AsyncResult.ok([]),
        resolve: () => AsyncResult.err(failure),
        record: () => AsyncResult.err(failure),
      },
      renderer,
    });

    const recordFails = createPrinter({
      formats: {
        printed: () => AsyncResult.ok([]),
        resolve: () => AsyncResult.ok(format("v1")),
        record: () => AsyncResult.err(failure),
      },
      renderer,
    });

    expect((await lookup.print({ document: DOC, body: "x" })).ok).toBe(false);
    expect((await resolveFails.print({ document: DOC, body: "x" })).ok).toBe(
      false,
    );
    expect((await recordFails.print({ document: DOC, body: "x" })).ok).toBe(
      false,
    );
  });

  it("turns a renderer failure into an error result", async () => {
    const fake = fakeFormats({ footer: "v1" });

    const printer = createPrinter({
      formats: fake.formats,
      renderer: {
        name: "broken",
        render: () => Promise.reject(new Error("browser crashed")),
      },
    });

    const result = await printer.print({ document: DOC, body: "x" });

    expect(result.ok).toBe(false);
    expect(fake.rows).toHaveLength(0);
    expect(ok(1).ok).toBe(true);
  });
});
