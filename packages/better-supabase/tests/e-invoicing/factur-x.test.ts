import { beforeAll, describe, expect, it } from "vitest";

import type {
  CiiDocument,
  FacturXAttachment,
  FacturXWriter,
} from "../../src/e-invoicing/index.ts";

import {
  embedFacturX,
  facturXXmp,
  toCii,
} from "../../src/e-invoicing/index.ts";
import { invoice } from "./cii-fixtures.ts";
import { at, buyer, seller } from "./trade-fixtures.ts";

const pdf = new TextEncoder().encode("%PDF-1.7\n%%EOF");

/** A writer that keeps what it gets and returns `output`. */
function memoryWriter(output: Uint8Array = pdf): {
  readonly writer: FacturXWriter;
  readonly attached: FacturXAttachment[];
} {
  const attached: FacturXAttachment[] = [];

  return {
    attached,
    writer: {
      apiVersion: 1,
      key: "memory",
      attach: (_pdf, attachment) => {
        attached.push(attachment);

        return output;
      },
    },
  };
}

describe("embedFacturX", () => {
  let cii: CiiDocument;

  beforeAll(async () => {
    cii = await toCii(invoice(), { seller, buyer });
  });

  it("hands the writer the file, its relationship and the metadata", async () => {
    const { writer, attached } = memoryWriter();

    expect(await embedFacturX(pdf, cii, { writer, modifiedAt: at })).toBe(pdf);
    expect(attached).toEqual([
      {
        filename: "factur-x.xml",
        mimeType: "text/xml",
        description: "Factur-X XML of INV-0001",
        content: new TextEncoder().encode(cii.xml),
        relationship: "Alternative",
        modifiedAt: at,
        xmp: facturXXmp("EN16931"),
      },
    ]);
  });

  it("takes another relationship", async () => {
    const { writer, attached } = memoryWriter();

    await embedFacturX(pdf, cii, {
      writer,
      modifiedAt: at,
      relationship: "Data",
    });

    expect(attached[0]?.relationship).toBe("Data");
  });

  it("refuses bytes that are no PDF, going in and coming out", async () => {
    const html = new TextEncoder().encode("<html>");

    await expect(
      embedFacturX(html, cii, {
        writer: memoryWriter().writer,
        modifiedAt: at,
      }),
    ).rejects.toThrow("the first argument is not a PDF");
    await expect(
      embedFacturX(pdf, cii, {
        writer: memoryWriter(html).writer,
        modifiedAt: at,
      }),
    ).rejects.toThrow('writer "memory" returned no PDF');
  });

  it("refuses XML that names another profile than the metadata would", async () => {
    await expect(
      embedFacturX(
        pdf,
        { ...cii, profile: "EXTENDED" },
        { writer: memoryWriter().writer, modifiedAt: at },
      ),
    ).rejects.toThrow("does not name the EXTENDED profile");
  });

  it("refuses a writer for another API version", async () => {
    await expect(
      embedFacturX(pdf, cii, {
        // SAFETY: an untyped writer can carry any version; this one does.
        writer: { ...memoryWriter().writer, apiVersion: 2 as never },
        modifiedAt: at,
      }),
    ).rejects.toThrow("Factur-X writer API 2");
  });
});
