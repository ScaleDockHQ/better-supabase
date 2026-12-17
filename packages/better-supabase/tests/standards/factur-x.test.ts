import { describe, expect, it } from "vitest";

import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import { parseXml } from "../../src/core/xml.ts";
import {
  CII_GUIDELINES,
  facturXXmp,
  toCii,
} from "../../src/e-invoicing/index.ts";
import { invoice } from "../e-invoicing/cii-fixtures.ts";
import { buyer, seller } from "../e-invoicing/trade-fixtures.ts";

// The identifiers and the XMP of the Factur-X specification, and the namespaces
// of the CII schemas EN 16931 binds.
describe(`Factur-X ${SPEC_PINS.facturX} on CII ${SPEC_PINS.ciiEn16931}`, () => {
  it("names the profiles", () => {
    expect(CII_GUIDELINES).toEqual({
      EN16931: "urn:cen.eu:en16931:2017",
      EXTENDED:
        "urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended",
    });
  });

  it("writes the CII namespaces and the parts in schema order", async () => {
    const { xml } = await toCii(invoice(), { seller, buyer });

    expect(xml).toMatch(
      /^<\?xml version="1.0" encoding="UTF-8"\?>\n<rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100" xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100" xmlns:udt="urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100"><rsm:ExchangedDocumentContext>/,
    );

    const parts = [
      "<rsm:ExchangedDocument>",
      "<rsm:SupplyChainTradeTransaction><ram:IncludedSupplyChainTradeLineItem>",
      "<ram:ApplicableHeaderTradeAgreement>",
      "<ram:ApplicableHeaderTradeDelivery",
      "<ram:ApplicableHeaderTradeSettlement>",
    ].map((part) => xml.indexOf(part));

    expect(parts).not.toContain(-1);
    expect(parts).toEqual(parts.toSorted((a, b) => a - b));
  });

  it("declares its properties in a PDF/A extension schema", async () => {
    const xmp = facturXXmp("EN16931");

    for (const [name, value] of Object.entries({
      DocumentFileName: "factur-x.xml",
      DocumentType: "INVOICE",
      Version: "1.0",
      ConformanceLevel: "EN 16931",
    })) {
      expect(xmp).toContain(`<fx:${name}>${value}</fx:${name}>`);
      expect(xmp).toContain(`<pdfaProperty:name>${name}</pdfaProperty:name>`);
    }

    expect(xmp).toContain(
      'xmlns:fx="urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#"',
    );
    expect(xmp).toContain(
      "<pdfaSchema:namespaceURI>urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#</pdfaSchema:namespaceURI>",
    );
    // Both elements fit in one rdf:RDF.
    await expect(
      parseXml(`<rdf:RDF>${xmp}</rdf:RDF>`, "test"),
    ).resolves.toHaveProperty("RDF.Description.length", 2);
  });
});
