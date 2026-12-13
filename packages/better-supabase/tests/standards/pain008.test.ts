import { XMLParser } from "fast-xml-parser";
import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import type { SepaDirectDebitFile } from "../../src/commerce/index.ts";

import { money, sepaDirectDebitXml } from "../../src/commerce/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

const FILE: SepaDirectDebitFile = {
  messageId: "DD-2026-11-02",
  createdAt: Temporal.Instant.from("2026-10-20T09:30:00Z"),
  collectionOn: Temporal.PlainDate.from("2026-11-03"),
  creditorName: "Acme B.V.",
  creditorIban: "NL91 ABNA 0417 1643 00",
  creditorBic: "ABNANL2A",
  creditorId: "NL98ZZZ123456780000",
  debits: [
    {
      endToEndId: "INV-1001",
      amount: money(118_000n, "EUR"),
      mandateReference: "MNDT-0001",
      mandateSignedOn: Temporal.PlainDate.from("2026-01-15"),
      sequence: "FRST",
      debtorName: "Müller & Söhne GmbH",
      debtorIban: "DE89370400440532013000",
      debtorBic: "COBADEFFXXX",
      remittance: "Invoice 1001",
    },
    {
      endToEndId: "INV-1002",
      amount: money(5050n, "EUR"),
      mandateReference: "MNDT-0002",
      mandateSignedOn: "2025-06-01",
      debtorName: "Bakker",
      debtorIban: "NL02ABNA0123456789",
    },
    {
      endToEndId: "INV-1003",
      amount: money(2000n, "EUR"),
      mandateReference: "MNDT-0003",
      mandateSignedOn: "2025-06-02",
      scheme: "sepa_b2b",
      debtorName: "Jansen BV",
      debtorIban: "NL02ABNA0123456789",
    },
  ],
};

// The structure of ISO 20022 pain.008.001.08 (CustomerDirectDebitInitiationV08) as
// far as `sepaDirectDebitXml` writes it: the XSD's sequence order, its
// occurrence counts and the simple types of the leaves. The XSD itself isn't
// vendored because iso20022.org doesn't serve it to automated clients.
type Element = {
  readonly name: string;
  readonly min?: number;
  readonly max?: number;
  readonly children?: readonly Element[];
  readonly text?: RegExp;
  readonly values?: readonly string[];
};

const text = (name: string, pattern: RegExp, min = 1, max = 1): Element => ({
  name,
  min,
  max,
  text: pattern,
});

const MAX35 = /^.{1,35}$/;
const MAX70 = /^.{1,70}$/;
const MAX140 = /^.{1,140}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

// xs:dateTime to the second, with an optional zone.
const DATETIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})?$/;
const COUNT = /^\d{1,15}$/;
const DECIMAL = /^\d{1,13}(\.\d{1,5})?$/;
const IBAN = /^[A-Z]{2}\d{2}[A-Z0-9]{1,30}$/;
const BIC = /^[A-Z0-9]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$/;

const agent: Element = {
  name: "FinInstnId",
  children: [
    { name: "BICFI", min: 0, text: BIC },
    { name: "Othr", min: 0, children: [text("Id", MAX35)] },
  ],
};

const party = (name: string): Element => ({
  name,
  children: [text("Nm", MAX70, 0)],
});

const account = (name: string): Element => ({
  name,
  children: [{ name: "Id", children: [text("IBAN", IBAN)] }],
});

const SCHEMA: Element = {
  name: "CstmrDrctDbtInitn",
  children: [
    {
      name: "GrpHdr",
      children: [
        text("MsgId", MAX35),
        text("CreDtTm", DATETIME),
        text("NbOfTxs", COUNT),
        text("CtrlSum", DECIMAL, 0),
        { name: "InitgPty", children: [text("Nm", MAX140, 0)] },
      ],
    },
    {
      name: "PmtInf",
      max: Infinity,
      children: [
        text("PmtInfId", MAX35),
        { name: "PmtMtd", values: ["DD"] },
        { name: "BtchBookg", min: 0, values: ["true", "false"] },
        text("NbOfTxs", COUNT, 0),
        text("CtrlSum", DECIMAL, 0),
        {
          name: "PmtTpInf",
          min: 0,
          children: [
            {
              name: "SvcLvl",
              min: 0,
              children: [{ name: "Cd", values: ["SEPA"] }],
            },
            {
              name: "LclInstrm",
              min: 0,
              children: [{ name: "Cd", values: ["CORE", "B2B"] }],
            },
            {
              name: "SeqTp",
              min: 0,
              values: ["FRST", "RCUR", "FNAL", "OOFF", "RPRE"],
            },
          ],
        },
        text("ReqdColltnDt", DATE),
        party("Cdtr"),
        account("CdtrAcct"),
        { ...agent, name: "CdtrAgt", children: [agent] },
        { name: "ChrgBr", min: 0, values: ["DEBT", "CRED", "SHAR", "SLEV"] },
        {
          name: "CdtrSchmeId",
          min: 0,
          children: [
            {
              name: "Id",
              children: [
                {
                  name: "PrvtId",
                  min: 0,
                  children: [
                    {
                      name: "Othr",
                      children: [
                        text("Id", MAX35),
                        {
                          name: "SchmeNm",
                          min: 0,
                          children: [text("Prtry", MAX35)],
                        },
                      ],
                    },
                  ],
                },
              ],
            },
          ],
        },
        {
          name: "DrctDbtTxInf",
          max: Infinity,
          children: [
            { name: "PmtId", children: [text("EndToEndId", MAX35)] },
            { name: "InstdAmt", text: DECIMAL },
            {
              name: "DrctDbtTx",
              min: 0,
              children: [
                {
                  name: "MndtRltdInf",
                  min: 0,
                  children: [
                    text("MndtId", MAX35, 0),
                    text("DtOfSgntr", DATE, 0),
                  ],
                },
              ],
            },
            { name: "DbtrAgt", children: [agent] },
            party("Dbtr"),
            account("DbtrAcct"),
            {
              name: "RmtInf",
              min: 0,
              children: [text("Ustrd", MAX140, 0, Infinity)],
            },
          ],
        },
      ],
    },
  ],
};

type Node = {
  name: string;
  attrs: Record<string, string>;
  children: Node[];
  text: string;
};

function treeOf(xml: string): Node {
  const parsed: unknown = new XMLParser({
    ignoreAttributes: false,
    attributeNamePrefix: "@_",
    preserveOrder: true,
    parseTagValue: false,
    trimValues: false,
  }).parse(xml);

  const convert = (entries: unknown): Node[] =>
    (entries as Record<string, unknown>[])
      .filter((entry) => !("?xml" in entry))
      .map((entry) => {
        const name = Object.keys(entry).find((key) => key !== ":@") ?? "";
        const content = entry[name] as Record<string, unknown>[];
        const attrs = (entry[":@"] ?? {}) as Record<string, string>;
        const leaf = content.length === 1 && "#text" in (content[0] ?? {});

        return {
          name,
          attrs,
          children: leaf ? [] : convert(content),
          text: leaf ? String(content[0]!["#text"]) : "",
        };
      });

  const [root] = convert(parsed);

  if (!root) {
    throw new Error("no root element");
  }

  return root;
}

/** Checks `node` against `schema` and returns every violation, by path. */
function violations(node: Node, schema: Element, path = schema.name): string[] {
  const found: string[] = [];

  if (schema.text && !schema.text.test(node.text)) {
    found.push(`${path} "${node.text}" is not ${String(schema.text)}`);
  }

  if (schema.values && !schema.values.includes(node.text)) {
    found.push(
      `${path} "${node.text}" is not one of ${schema.values.join(", ")}`,
    );
  }

  if (!schema.children) {
    return found;
  }

  let cursor = 0;

  for (const child of schema.children) {
    const min = child.min ?? 1;
    const max = child.max ?? 1;
    let count = 0;

    while (
      cursor < node.children.length &&
      node.children[cursor]?.name === child.name &&
      count < max
    ) {
      found.push(
        ...violations(node.children[cursor]!, child, `${path}/${child.name}`),
      );
      cursor += 1;
      count += 1;
    }

    if (count < min) {
      found.push(
        `${path} needs ${String(min)} <${child.name}> in order, found ${String(count)}`,
      );
    }
  }

  for (const extra of node.children.slice(cursor)) {
    found.push(`${path} has an unexpected or misplaced <${extra.name}>`);
  }

  return found;
}

const valid = (xml: string): string[] => {
  const document = treeOf(xml);

  return [
    ...(document.name === "Document" ? [] : ["the root is not <Document>"]),
    ...(document.attrs["@_xmlns"] ===
    `urn:iso:std:iso:20022:tech:xsd:${SPEC_PINS.pain008v08}`
      ? []
      : ["the namespace is not pain.008.001.08"]),
    ...violations(document.children[0]!, SCHEMA),
  ];
};

describe("sepaDirectDebitXml", () => {
  it("pins pain.008.001.08", () => {
    expect(SPEC_PINS.pain008v08).toBe("pain.008.001.08");
  });

  it("validates against the pain.008.001.08 XSD structure", () => {
    expect(valid(sepaDirectDebitXml(FILE))).toEqual([]);
  });

  it("the schema check catches a misplaced element, a wrong code and a missing one", () => {
    const xml = sepaDirectDebitXml(FILE);

    expect(
      valid(xml.replace("<PmtMtd>DD</PmtMtd>", "<PmtMtd>TRF</PmtMtd>")).join(
        ",",
      ),
    ).toContain("PmtMtd");
    expect(
      valid(xml.replace("<SeqTp>FRST</SeqTp>", "<SeqTp>XXXX</SeqTp>")).join(
        ",",
      ),
    ).toContain("SeqTp");
    expect(
      valid(xml.replaceAll(/<ReqdColltnDt>.*?<\/ReqdColltnDt>/g, "")).join(","),
    ).toContain("ReqdColltnDt");
    expect(
      valid(xml.replace("</Cdtr>", "</Cdtr><Bogus/>")).join(","),
    ).toContain("Bogus");
  });

  it("groups debits by scheme and sequence with their own counts and sums", () => {
    const xml = sepaDirectDebitXml(FILE);
    const root = treeOf(xml).children[0]!;
    const header = root.children[0]!;
    const blocks = root.children.slice(1);

    const field = (node: Node, name: string) =>
      node.children.find((child) => child.name === name)?.text;

    expect(field(header, "NbOfTxs")).toBe("3");
    expect(field(header, "CtrlSum")).toBe("1250.50");
    expect(blocks).toHaveLength(3);

    const summary = blocks.map((block) => {
      const info = block.children.find((child) => child.name === "PmtTpInf")!;

      const scheme = info.children.find((child) => child.name === "LclInstrm")!
        .children[0]?.text;

      return [
        scheme,
        field(info, "SeqTp"),
        field(block, "NbOfTxs"),
        field(block, "CtrlSum"),
      ];
    });

    expect(summary).toEqual([
      ["CORE", "FRST", "1", "1180.00"],
      ["CORE", "RCUR", "1", "50.50"],
      ["B2B", "RCUR", "1", "20.00"],
    ]);

    const ids = blocks.map((block) => field(block, "PmtInfId"));

    expect(new Set(ids).size).toBe(3);
  });

  it("writes the mandate, creditor identifier and SEPA characters", () => {
    const xml = sepaDirectDebitXml(FILE);

    expect(xml).toContain(
      "<MndtId>MNDT-0001</MndtId><DtOfSgntr>2026-01-15</DtOfSgntr>",
    );
    expect(xml).toContain(
      "<Id>NL98ZZZ123456780000</Id><SchmeNm><Prtry>SEPA</Prtry></SchmeNm>",
    );
    expect(xml).toContain("<Nm>Muller Sohne GmbH</Nm>");
    expect(xml).toContain('<InstdAmt Ccy="EUR">1180.00</InstdAmt>');
    expect(xml).toContain("<IBAN>NL91ABNA0417164300</IBAN>");
    expect(xml).toContain("<Othr><Id>NOTPROVIDED</Id></Othr>");
  });

  it("states the creation time with its zone, so a bank reads the same instant", () => {
    expect(sepaDirectDebitXml(FILE)).toContain(
      "<CreDtTm>2026-10-20T09:30:00Z</CreDtTm>",
    );
    expect(
      sepaDirectDebitXml({
        ...FILE,
        createdAt: Temporal.Instant.from("2026-10-20T09:30:00.25Z"),
      }),
    ).toContain("<CreDtTm>2026-10-20T09:30:00Z</CreDtTm>");
    expect(
      sepaDirectDebitXml({ ...FILE, createdAt: "2026-10-20T11:30:00+02:00" }),
    ).toContain("<CreDtTm>2026-10-20T11:30:00+02:00</CreDtTm>");
  });

  it("refuses what SEPA can't carry", () => {
    const first = FILE.debits[0];

    if (!first) {
      throw new Error("no debit");
    }

    const withDebits = (debits: SepaDirectDebitFile["debits"]) => () =>
      sepaDirectDebitXml({ ...FILE, debits });

    expect(withDebits([])).toThrow(/at least one debit/);
    expect(withDebits([{ ...first, amount: money(100n, "USD") }])).toThrow(
      /EUR/,
    );
    expect(withDebits([{ ...first, amount: money(0n, "EUR") }])).toThrow(
      /more than zero/,
    );
    expect(withDebits([first, first])).toThrow(/repeats/);
    expect(withDebits([{ ...first, debtorIban: "NOPE" }])).toThrow(
      /not an IBAN/,
    );
    expect(withDebits([{ ...first, mandateSignedOn: "01/02/2026" }])).toThrow(
      /YYYY-MM-DD/,
    );
    expect(withDebits([{ ...first, debtorName: "###" }])).toThrow(
      /at least one SEPA character/,
    );
    expect(withDebits([{ ...first, debtorBic: "nope" }])).toThrow(/not a BIC/);
    expect(withDebits([{ ...first, endToEndId: "has space" }])).toThrow(
      /1 to 35 characters/,
    );
    expect(() =>
      sepaDirectDebitXml({ ...FILE, collectionOn: "tomorrow" }),
    ).toThrow(/YYYY-MM-DD/);
  });
});
