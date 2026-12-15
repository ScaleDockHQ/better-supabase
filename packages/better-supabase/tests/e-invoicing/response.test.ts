import * as fastXmlParser from "fast-xml-parser";
import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import type { InvoiceResponseAnswer } from "../../src/e-invoicing/response.ts";

import {
  INVOICE_RESPONSE_CODES,
  invoiceResponseProblem,
  invoiceResponseStatus,
  toInvoiceResponse,
  peppolTimeline,
  parseApplicationResponse,
} from "../../src/e-invoicing/response.ts";

const xmlParser = fastXmlParser;

const NS =
  'xmlns="urn:oasis:names:specification:ubl:schema:xsd:ApplicationResponse-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2"';

const response = (
  profile: string,
  code: string,
  extra = "",
  reference = "INV-1",
) => `<?xml version="1.0" encoding="UTF-8"?>
<ApplicationResponse ${NS}>
  <cbc:CustomizationID>urn:fdc:peppol.eu:poacc:trns:invoice_response:3</cbc:CustomizationID>
  <cbc:ProfileID>${profile}</cbc:ProfileID>
  <cbc:ID>R-9</cbc:ID>
  <cbc:IssueDate>2026-12-02</cbc:IssueDate>
  <cbc:IssueTime>10:30:00</cbc:IssueTime>
  <cac:SenderParty><cbc:EndpointID schemeID="0106">22222222</cbc:EndpointID></cac:SenderParty>
  <cac:ReceiverParty><cbc:EndpointID schemeID="0106">11111111</cbc:EndpointID></cac:ReceiverParty>
  <cac:DocumentResponse>
    <cac:Response>
      <cbc:ResponseCode listID="UNCL4343OpSubset">${code}</cbc:ResponseCode>
      ${extra}
    </cac:Response>
    <cac:DocumentReference><cbc:ID>${reference}</cbc:ID></cac:DocumentReference>
  </cac:DocumentResponse>
</ApplicationResponse>`;

const IR = "urn:fdc:peppol.eu:poacc:bis:invoice_response:3";
const MLR = "urn:fdc:peppol.eu:poacc:bis:mlr:3";

describe("parseApplicationResponse", () => {
  it("reads an invoice response with its reasons", async () => {
    const xml = response(
      IR,
      "RE",
      `<cac:Status>
        <cbc:StatusReasonCode listID="OPStatusReason">REF</cbc:StatusReasonCode>
        <cbc:StatusReason>Wrong purchase order</cbc:StatusReason>
      </cac:Status>`,
    );

    expect(await parseApplicationResponse(xml, { xmlParser })).toEqual({
      kind: "invoice_response",
      id: "R-9",
      code: "RE",
      documentId: "INV-1",
      issuedAt: Temporal.Instant.from("2026-12-02T10:30:00Z"),
      sender: { scheme: "0106", id: "22222222" },
      receiver: { scheme: "0106", id: "11111111" },
      reasons: [{ code: "REF", text: "Wrong purchase order" }],
    });
  });

  it("reads a message level response", async () => {
    const read = await parseApplicationResponse(
      response(
        MLR,
        "RE",
        `<cac:LineResponse><cac:LineReference><cbc:LineID>12</cbc:LineID></cac:LineReference>
          <cac:Response><cbc:ResponseCode>RE</cbc:ResponseCode>
          <cac:Status><cbc:StatusReasonCode>BV</cbc:StatusReasonCode>
          <cbc:StatusReason>BR-CO-15 fails</cbc:StatusReason></cac:Status></cac:Response>
        </cac:LineResponse>`,
      ),
      { xmlParser },
    );

    expect(read.kind).toBe("message_level_response");
    expect(read.code).toBe("RE");
  });

  it("refuses a document that is not an application response", async () => {
    await expect(
      parseApplicationResponse("<Invoice><ID>1</ID></Invoice>", { xmlParser }),
    ).rejects.toThrow(/ApplicationResponse/);
  });

  it("refuses a code outside the list", async () => {
    await expect(
      parseApplicationResponse(response(IR, "ZZ"), { xmlParser }),
    ).rejects.toThrow(/ZZ/);
  });
});

describe("invoiceResponseStatus", () => {
  it.each([
    ["AB", "delivered"],
    ["IP", "delivered"],
    ["UQ", "delivered"],
    ["CA", "approved"],
    ["AP", "approved"],
    ["PD", "approved"],
    ["RE", "rejected"],
  ] as const)("maps %s to %s", (code, state) => {
    expect(invoiceResponseStatus({ code, reasons: [] }).state).toBe(state);
  });

  it("joins the reasons for a rejection", () => {
    expect(
      invoiceResponseStatus({
        code: "RE",
        reasons: [{ code: "REF", text: "Wrong PO" }, { code: "SYN" }],
      }),
    ).toEqual({ state: "rejected", reason: "REF: Wrong PO; SYN" });
  });

  it("lists every code", () => {
    expect(Object.keys(INVOICE_RESPONSE_CODES)).toEqual([
      "AB",
      "IP",
      "UQ",
      "CA",
      "RE",
      "AP",
      "PD",
    ]);
  });
});

describe("peppolTimeline", () => {
  const at = (time: string) => Temporal.Instant.from(`2026-12-0${time}:00Z`);

  it("orders received, accepted and paid", () => {
    const timeline = peppolTimeline([
      { source: "invoice_response", code: "PD", at: at("5T09:00") },
      { source: "delivery", state: "delivered", at: at("1T09:00") },
      { source: "mlr", code: "AB", at: at("1T09:05") },
      { source: "invoice_response", code: "AP", at: at("3T09:00") },
    ]);

    expect(timeline.steps.map((step) => step.stage)).toEqual([
      "received",
      "received",
      "accepted",
      "paid",
    ]);
    expect(timeline.current).toBe("paid");
  });

  it("carries the reason of a rejection", () => {
    const timeline = peppolTimeline([
      { source: "mlr", code: "AB", at: at("1T09:00") },
      {
        source: "invoice_response",
        code: "RE",
        reasons: [{ code: "REF", text: "Wrong PO" }],
        at: at("2T09:00"),
      },
    ]);

    expect(timeline.current).toBe("rejected");
    expect(timeline.steps.at(-1)?.reason).toBe("REF: Wrong PO");
  });

  it("treats an MLR rejection as rejected and an MLR acceptance as received", () => {
    expect(
      peppolTimeline([
        {
          source: "mlr",
          code: "RE",
          reasons: [{ code: "SYN", text: "bad xml" }],
          at: at("1T09:00"),
        },
      ]).current,
    ).toBe("rejected");
    expect(
      peppolTimeline([{ source: "mlr", code: "AP", at: at("1T09:00") }])
        .current,
    ).toBe("received");
  });

  it("keeps in process and under query as their own stages", () => {
    expect(
      peppolTimeline([
        { source: "invoice_response", code: "IP", at: at("1T09:00") },
        { source: "invoice_response", code: "UQ", at: at("2T09:00") },
      ]).current,
    ).toBe("under_query");
  });

  it("is empty before anything happened", () => {
    expect(peppolTimeline([])).toEqual({ steps: [], current: undefined });
  });

  it("does not let a late response undo paid", () => {
    expect(
      peppolTimeline([
        { source: "invoice_response", code: "PD", at: at("5T09:00") },
        { source: "invoice_response", code: "IP", at: at("6T09:00") },
      ]).current,
    ).toBe("paid");
  });
});

const answer = {
  id: "IMR-1",
  issuedAt: Temporal.Instant.from("2026-12-02T10:30:00.4Z"),
  code: "RE",
  reasons: [{ code: "REF", text: "Wrong <order>" }],
  actions: [{ code: "NIN" }],
  note: "See the order",
  invoice: {
    id: "INV-1",
    type: "CreditNote",
    issuedOn: Temporal.PlainDate.from("2026-12-01"),
  },
  sender: { name: "Buyer", endpoint: { scheme: "0106", id: "22222222" } },
  receiver: { name: "Seller", endpoint: { scheme: "0106", id: "11111111" } },
  effectiveOn: Temporal.PlainDate.from("2026-12-02"),
} as const;

describe("toInvoiceResponse", () => {
  it("writes a response in the order of the schema", () => {
    const { xml, ...rest } = toInvoiceResponse(answer);

    expect(rest).toEqual({ type: "ApplicationResponse", id: "IMR-1" });
    expect(xml.replaceAll("><", ">\n<")).toMatchInlineSnapshot(`
      "<?xml version="1.0" encoding="UTF-8"?>
      <ApplicationResponse xmlns="urn:oasis:names:specification:ubl:schema:xsd:ApplicationResponse-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
      <cbc:CustomizationID>urn:fdc:peppol.eu:poacc:trns:invoice_response:3</cbc:CustomizationID>
      <cbc:ProfileID>urn:fdc:peppol.eu:poacc:bis:invoice_response:3</cbc:ProfileID>
      <cbc:ID>IMR-1</cbc:ID>
      <cbc:IssueDate>2026-12-02</cbc:IssueDate>
      <cbc:IssueTime>10:30:00Z</cbc:IssueTime>
      <cbc:Note>See the order</cbc:Note>
      <cac:SenderParty>
      <cbc:EndpointID schemeID="0106">22222222</cbc:EndpointID>
      <cac:PartyLegalEntity>
      <cbc:RegistrationName>Buyer</cbc:RegistrationName>
      </cac:PartyLegalEntity>
      </cac:SenderParty>
      <cac:ReceiverParty>
      <cbc:EndpointID schemeID="0106">11111111</cbc:EndpointID>
      <cac:PartyLegalEntity>
      <cbc:RegistrationName>Seller</cbc:RegistrationName>
      </cac:PartyLegalEntity>
      </cac:ReceiverParty>
      <cac:DocumentResponse>
      <cac:Response>
      <cbc:ResponseCode>RE</cbc:ResponseCode>
      <cbc:EffectiveDate>2026-12-02</cbc:EffectiveDate>
      <cac:Status>
      <cbc:StatusReasonCode listID="OPStatusReason">REF</cbc:StatusReasonCode>
      <cbc:StatusReason>Wrong &lt;order&gt;</cbc:StatusReason>
      </cac:Status>
      <cac:Status>
      <cbc:StatusReasonCode listID="OPStatusAction">NIN</cbc:StatusReasonCode>
      </cac:Status>
      </cac:Response>
      <cac:DocumentReference>
      <cbc:ID>INV-1</cbc:ID>
      <cbc:IssueDate>2026-12-01</cbc:IssueDate>
      <cbc:DocumentTypeCode>381</cbc:DocumentTypeCode>
      </cac:DocumentReference>
      </cac:DocumentResponse>
      </ApplicationResponse>"
    `);
  });

  it("reads back what it wrote", async () => {
    expect(
      await parseApplicationResponse(toInvoiceResponse(answer).xml, {
        xmlParser,
      }),
    ).toEqual({
      kind: "invoice_response",
      id: "IMR-1",
      code: "RE",
      documentId: "INV-1",
      issuedAt: Temporal.Instant.from("2026-12-02T10:30:00Z"),
      sender: answer.sender.endpoint,
      receiver: answer.receiver.endpoint,
      reasons: [{ code: "REF", text: "Wrong <order>" }, { code: "NIN" }],
    });
  });

  it("names an invoice by default and leaves out what is not given", () => {
    const { xml } = toInvoiceResponse({
      id: "IMR-2",
      issuedAt: answer.issuedAt,
      code: "IP",
      invoice: { id: "INV-1" },
      sender: answer.sender,
      receiver: answer.receiver,
    });

    expect(xml).toContain("<cbc:DocumentTypeCode>380</cbc:DocumentTypeCode>");
    expect(xml).not.toMatch(/Note|EffectiveDate|cac:Status/);
  });

  it.each<[InvoiceResponseAnswer, string | undefined]>([
    [{ code: "AP" }, undefined],
    [{ code: "UQ" }, "UQ needs a reason (PEPPOL-T111-R001)"],
    [{ code: "CA", reasons: [] }, "CA needs a reason (PEPPOL-T111-R001)"],
    [
      { code: "RE", reasons: [{ code: "PPD", text: "half" }] },
      "PPD is a reason of PD only (PEPPOL-T111-R005)",
    ],
    [
      { code: "PD", reasons: [{ code: "PPD" }] },
      "PPD needs a text that says what was paid (PEPPOL-T111-R004)",
    ],
    [{ code: "PD", reasons: [{ code: "PPD", text: "EUR 50" }] }, undefined],
  ])("checks %j", (value, problem) => {
    expect(invoiceResponseProblem(value)).toBe(problem);
  });

  it("refuses to write an answer with a problem", () => {
    expect(() => toInvoiceResponse({ ...answer, reasons: [] })).toThrow(
      "toInvoiceResponse: RE needs a reason (PEPPOL-T111-R001)",
    );
  });
});

describe("invoiceResponseStatus for a message level response", () => {
  it("says only whether the document could be read", () => {
    const kind = "message_level_response";

    expect(invoiceResponseStatus({ kind, code: "AP", reasons: [] })).toEqual({
      state: "delivered",
    });
    expect(
      invoiceResponseStatus({ kind, code: "RE", reasons: [{ code: "SYN" }] }),
    ).toEqual({ state: "rejected", reason: "SYN" });
  });
});
