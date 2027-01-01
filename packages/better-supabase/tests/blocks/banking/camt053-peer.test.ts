import * as xmlParser from "fast-xml-parser";
import { describe, expect, it, vi } from "vitest";

import type { BankStatementImport } from "../../../src/blocks/banking/banking.ts";
import type * as OptionalPeer from "../../../src/core/optional-peer.ts";

vi.mock(import("../../../src/core/optional-peer.ts"), async (load) => ({
  ...(await load<typeof OptionalPeer>()),
  importOptionalPeer: () => Promise.resolve(undefined),
}));

const { parseCamt053 } = await import("../../../src/blocks/banking/camt053.ts");

const { parseBankStatementFile, syncBankDelivery } =
  await import("../../../src/blocks/banking/delivery.ts");

const { AsyncResult } = await import("../../../src/core/result.ts");

const CAMT = `<?xml version="1.0"?>
<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.08">
  <BkToCstmrStmt><Stmt><Id>S1</Id>
    <Acct><Id><IBAN>NL91ABNA0417164300</IBAN></Id><Ccy>EUR</Ccy></Acct>
    <Ntry><Amt Ccy="EUR">12.50</Amt><CdtDbtInd>DBIT</CdtDbtInd>
      <Sts><Cd>BOOK</Cd></Sts><BookgDt><Dt>2026-10-01</Dt></BookgDt></Ntry>
  </Stmt></BkToCstmrStmt>
</Document>`;

describe("parseCamt053 without fast-xml-parser", () => {
  it("says how to install the optional peer", async () => {
    await expect(
      parseCamt053(
        '<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.08"/>',
      ),
    ).rejects.toThrow("pnpm add fast-xml-parser");
  });

  it("reads a statement with the parser the app passes", async () => {
    const [statement] = await parseCamt053(CAMT, { xmlParser });

    expect(statement?.account).toEqual({
      iban: "NL91ABNA0417164300",
      currency: "EUR",
    });
    expect(statement?.transactions[0]?.amount.amount).toBe(-1250n);
  });

  it("passes the parser on when the format comes from the content", async () => {
    await expect(
      parseBankStatementFile({ content: CAMT }, { xmlParser }),
    ).resolves.toHaveLength(1);
  });

  it("passes the parser on in a delivery sync", async () => {
    const sync = await syncBankDelivery(
      {
        importStatement: () =>
          AsyncResult.ok({
            // SAFETY: syncBankDelivery reads only the counts.
            statement: {} as BankStatementImport["statement"],
            imported: 1,
            skipped: 0,
          }),
      },
      {
        accountId: "acc-1",
        delivery: {
          apiVersion: 1,
          name: "test",
          files: () => AsyncResult.ok({ files: [{ id: "f1", content: CAMT }] }),
        },
        xmlParser,
      },
    ).orThrow();

    expect(sync).toEqual({ files: 1, imported: 1, skipped: 0 });
  });

  it("refuses a document type declaration", async () => {
    await expect(
      parseCamt053(CAMT.replace("<Document", "<!DOCTYPE x><Document"), {
        xmlParser,
      }),
    ).rejects.toThrow("document type declaration");
  });
});
