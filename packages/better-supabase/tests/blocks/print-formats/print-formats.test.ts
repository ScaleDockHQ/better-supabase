import { describe, expect, it } from "vitest";

import {
  createPrintFormats,
  printFormatsBlock,
  printFormatsEvents,
} from "../../../src/blocks/print-formats/index.ts";

const AT = "2026-10-22T10:00:00Z";

const HEAD = {
  id: "h1",
  organizationId: "org-1",
  legalEntityId: "e1",
  name: "default",
  logoPath: "logos/acme.png",
  senderName: "Acme GmbH",
  address: "Main St 1\n10115 Berlin",
  registration: "HRB 1",
  taxId: "DE1",
  bank: "IBAN DE00",
  footer: "Thank you",
  version: 2,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

const FORMAT = {
  id: "f1",
  organizationId: "org-1",
  legalEntityId: "e1",
  documentType: "invoice",
  locale: "de-DE",
  name: "default",
  letterheadId: "h1",
  paper: "A4",
  orientation: "portrait",
  margins: { top: 20, right: 15, bottom: 20, left: 15 },
  css: "h1 { color: red; }",
  version: 3,
  active: true,
  createdAt: AT,
  updatedAt: AT,
};

const BARE_FORMAT = {
  ...FORMAT,
  id: "f2",
  legalEntityId: null,
  locale: null,
  letterheadId: null,
  css: null,
};

const BARE_HEAD = {
  id: "h2",
  organizationId: "org-1",
  legalEntityId: null,
  name: "plain",
  version: 1,
  active: false,
  createdAt: AT,
  updatedAt: AT,
};

const PRINTED = {
  id: "p1",
  organizationId: "org-1",
  documentType: "invoice",
  documentId: "d1",
  legalEntityId: "e1",
  locale: "de-DE",
  formatId: "f1",
  formatVersion: 3,
  format: FORMAT,
  letterhead: HEAD,
  htmlHash: "a".repeat(64),
  pdfHash: "b".repeat(64),
  pdfPath: "printed/d1.pdf",
  byteSize: "1234",
  renderer: "browser",
  printedBy: "u1",
  printedAt: AT,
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

const make = (results: Record<string, unknown>) => {
  const fake = fakeTransport(results);

  return {
    fake,
    client: createPrintFormats({ transport: fake.transport, tenant: "org-1" }),
  };
};

describe("createPrintFormats", () => {
  it("saves a letterhead with only the fields given", async () => {
    const { fake, client } = make({ upsert_letterhead: HEAD });

    const head = await client
      .saveLetterhead({
        legalEntityId: "e1",
        senderName: "Acme GmbH",
        footer: null,
      })
      .orThrow();

    expect(head).toMatchObject({
      legalEntityId: "e1",
      logoPath: "logos/acme.png",
      address: "Main St 1\n10115 Berlin",
      version: 2,
      active: true,
    });
    expect(fake.calls[0]).toEqual([
      "upsert_letterhead",
      {
        tenant: "org-1",
        name: "default",
        legal_entity_id: "e1",
        fields: { senderName: "Acme GmbH", footer: null },
      },
    ]);
  });

  it("reads a letterhead without optional fields", async () => {
    const { client } = make({ upsert_letterhead: BARE_HEAD });

    const head = await client
      .saveLetterhead({ name: "plain", active: false })
      .orThrow();

    expect(head).toEqual({
      id: "h2",
      organizationId: "org-1",
      name: "plain",
      version: 1,
      active: false,
      createdAt: Temporal.Instant.from(AT),
      updatedAt: Temporal.Instant.from(AT),
    });
  });

  it("saves and lists formats", async () => {
    const { fake, client } = make({
      upsert_print_format: FORMAT,
      list_print_formats: [FORMAT, BARE_FORMAT],
    });

    const saved = await client
      .saveFormat({
        documentType: "invoice",
        legalEntityId: "e1",
        locale: "de-DE",
        name: "default",
        letterheadId: "h1",
        paper: "A4",
        orientation: "portrait",
        margins: { top: 20, right: 15, bottom: 20, left: 15 },
        css: "h1 { color: red; }",
        active: true,
      })
      .orThrow();

    const bare = await client.saveFormat({ documentType: "invoice" });
    const listed = await client.formats().orThrow();

    await client
      .formats({ documentType: "invoice", legalEntityId: "e1" })
      .orThrow();

    expect(saved.margins).toEqual({ top: 20, right: 15, bottom: 20, left: 15 });
    expect(saved.css).toBe("h1 { color: red; }");
    expect(bare.ok).toBe(true);
    expect(listed[1]).toMatchObject({ id: "f2", paper: "A4" });
    expect(listed[1]?.locale).toBeUndefined();
    expect(fake.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      document_type: "invoice",
      fields: {},
      legal_entity_id: null,
      locale: null,
      name: "default",
    });
    expect(fake.calls.at(-1)?.[1]).toEqual({
      tenant: "org-1",
      document_type: "invoice",
      legal_entity_id: "e1",
    });
  });

  it("rejects margins that are not numbers", async () => {
    const { client } = make({
      upsert_print_format: {
        ...FORMAT,
        margins: { top: -1, right: 0, bottom: 0, left: 0 },
      },
    });

    const saved = await client.saveFormat({ documentType: "invoice" });

    expect(saved.ok).toBe(false);
  });

  it("lists letterheads", async () => {
    const { fake, client } = make({ list_letterheads: [HEAD] });

    const all = await client.letterheads().orThrow();

    await client.letterheads({ legalEntityId: "e1" }).orThrow();

    expect(all).toHaveLength(1);
    expect(fake.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      legal_entity_id: "e1",
    });
  });

  it("resolves a format with its letterhead", async () => {
    const { fake, client } = make({
      resolve_print_format: { ...FORMAT, letterhead: HEAD },
    });

    const resolved = await client
      .resolve({
        documentType: "invoice",
        legalEntityId: "e1",
        locale: "de-DE",
        name: "default",
      })
      .orThrow();

    await client.resolve({ documentType: "invoice" }).orThrow();

    expect(resolved.letterhead?.senderName).toBe("Acme GmbH");
    expect(fake.calls[1]?.[1]).toEqual({
      tenant: "org-1",
      document_type: "invoice",
      legal_entity_id: null,
      locale: null,
      name: "default",
    });
  });

  it("records a printed document and lists them", async () => {
    const { fake, client } = make({
      record_printed_document: PRINTED,
      list_printed_documents: [
        {
          ...PRINTED,
          id: "p2",
          letterhead: null,
          legalEntityId: null,
          locale: null,
          formatId: null,
          pdfPath: null,
          byteSize: null,
          renderer: null,
          printedBy: null,
        },
      ],
    });

    const printed = await client
      .record({
        documentType: "invoice",
        documentId: "d1",
        htmlHash: "a".repeat(64),
        pdfHash: "b".repeat(64),
        pdfPath: "printed/d1.pdf",
        byteSize: 1234,
        renderer: "browser",
        legalEntityId: "e1",
        locale: "de-DE",
        name: "default",
      })
      .orThrow();

    const bare = await client
      .record({
        documentType: "invoice",
        documentId: "d1",
        htmlHash: "a".repeat(64),
        pdfHash: "b".repeat(64),
      })
      .orThrow();

    const listed = await client.printed().orThrow();

    await client
      .printed({ documentType: "invoice", documentId: "d1", limit: 5 })
      .orThrow();

    expect(printed).toMatchObject({
      byteSize: 1234,
      pdfPath: "printed/d1.pdf",
      renderer: "browser",
      printedBy: "u1",
      letterhead: { senderName: "Acme GmbH" },
    });
    expect(bare.id).toBe("p1");
    expect(listed[0]?.letterhead).toBeUndefined();
    expect(listed[0]?.byteSize).toBeUndefined();
    expect(fake.calls[1]?.[1]).toMatchObject({
      pdf_path: null,
      byte_size: null,
      renderer: null,
    });
    expect(fake.calls[3]?.[1]).toEqual({
      tenant: "org-1",
      document_type: "invoice",
      document_id: "d1",
      max_rows: 5,
    });
  });

  it("fails without a tenant before calling the database", async () => {
    const fake = fakeTransport({});
    const client = createPrintFormats({ transport: fake.transport });
    const listed = await client.letterheads();

    expect(listed.ok).toBe(false);
    expect(fake.calls).toEqual([]);
  });

  it("exposes its manifest and events", () => {
    expect(printFormatsBlock.name).toBe("print-formats");
    expect(printFormatsEvents.types).toEqual([
      "letterhead.created",
      "letterhead.updated",
      "print_format.created",
      "print_format.updated",
      "printed_document.created",
    ]);
  });
});
