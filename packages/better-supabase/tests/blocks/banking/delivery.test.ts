import { describe, expect, it } from "vitest";

import type { BankStatementImport } from "../../../src/blocks/banking/banking.ts";
import type {
  BankFileDelivery,
  BankFilePage,
} from "../../../src/blocks/banking/delivery.ts";
import type { BankStatementInput } from "../../../src/blocks/banking/statement.ts";

import {
  parseBankStatementFile,
  syncBankDelivery,
} from "../../../src/blocks/banking/delivery.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { codaFile } from "./coda-fixture.ts";

const statementFile = (iban: string, paper: number) =>
  codaFile([
    {
      paper,
      iban,
      openingCents: 0,
      openedOn: "011026",
      closingCents: 100,
      closedOn: "021026",
      movements: [
        {
          sequence: 1,
          cents: 100,
          valueDate: "011026",
          entryDate: "011026",
          free: "Deposit",
        },
      ],
    },
  ]);

const OURS = "BE68539007547034";
const THEIRS = "BE71096123456769";

function importer(fail?: string) {
  const seen: BankStatementInput[] = [];

  return {
    seen,
    importStatement: ({ statement }: { statement: BankStatementInput }) => {
      seen.push(statement);

      return fail === undefined
        ? AsyncResult.ok<BankStatementImport>({
            // SAFETY: syncBankDelivery reads only the counts.
            statement: {} as BankStatementImport["statement"],
            imported: 1,
            skipped: 2,
          })
        : AsyncResult.err(dbError("unexpected", fail));
    },
  };
}

function delivery(
  pages: readonly BankFilePage[],
  acknowledge?: (fileId: string) => AsyncResult<void>,
): BankFileDelivery & { readonly cursors: (string | undefined)[] } {
  const cursors: (string | undefined)[] = [];

  return {
    apiVersion: 1,
    name: "test",
    cursors,
    files: ({ cursor }) => {
      cursors.push(cursor);
      const page = pages[cursors.length - 1];

      return page === undefined
        ? AsyncResult.err(dbError("unexpected", "no page"))
        : AsyncResult.ok(page);
    },
    ...(acknowledge === undefined ? {} : { acknowledge }),
  };
}

describe("parseBankStatementFile", () => {
  it("uses the format a file names over the content", async () => {
    await expect(
      parseBankStatementFile({ format: "mt940", content: "not a statement" }),
    ).rejects.toThrow(TypeError);
    await expect(
      parseBankStatementFile({
        format: "coda",
        content: statementFile(OURS, 1),
      }),
    ).resolves.toHaveLength(1);
  });
});

describe("syncBankDelivery", () => {
  it("reads every page, skips another account and acknowledges each file", async () => {
    const acknowledged: string[] = [];

    const source = delivery(
      [
        {
          files: [{ id: "f1", content: statementFile(OURS, 1) }],
          nextCursor: "c2",
        },
        {
          files: [
            { id: "f2", format: "coda", content: statementFile(THEIRS, 2) },
          ],
        },
      ],
      (fileId) => {
        acknowledged.push(fileId);

        return AsyncResult.ok(undefined);
      },
    );

    const client = importer();

    const sync = await syncBankDelivery(client, {
      accountId: "acc-1",
      delivery: source,
      since: "2026-10-01",
      iban: "be68 5390 0754 7034",
    }).orThrow();

    expect(sync).toEqual({ files: 2, imported: 1, skipped: 2 });
    expect(client.seen).toHaveLength(1);
    expect(acknowledged).toEqual(["f1", "f2"]);
    expect(source.cursors).toEqual([undefined, "c2"]);
  });

  it("imports every account's statement without an iban and without acknowledge", async () => {
    const client = importer();

    const sync = await syncBankDelivery(client, {
      accountId: "acc-1",
      delivery: delivery([
        {
          files: [
            { id: "f1", content: statementFile(OURS, 1) },
            { id: "f2", content: statementFile(THEIRS, 2) },
          ],
        },
      ]),
    }).orThrow();

    expect(sync).toEqual({ files: 2, imported: 2, skipped: 4 });
  });

  it("stops at the page limit", async () => {
    const result = await syncBankDelivery(importer(), {
      accountId: "acc-1",
      delivery: delivery([
        { files: [], nextCursor: "c2" },
        { files: [], nextCursor: "c3" },
      ]),
      maxPages: 1,
    });

    expect(!result.ok && result.error.hint).toBe("BANK_FEED_PAGES_EXCEEDED");
  });

  it("returns the first failure of a page, a file, an import or an acknowledge", async () => {
    const pageFailure = await syncBankDelivery(importer(), {
      accountId: "acc-1",
      delivery: delivery([]),
    });

    const unreadable = await syncBankDelivery(importer(), {
      accountId: "acc-1",
      delivery: delivery([{ files: [{ id: "f1", content: "garbage" }] }]),
    });

    const unnamed = await syncBankDelivery(importer(), {
      accountId: "acc-1",
      delivery: delivery([
        {
          files: [
            { id: "f1", name: "october.cod", format: "coda", content: "0000" },
          ],
        },
      ]),
    });

    const importFailure = await syncBankDelivery(importer("import failed"), {
      accountId: "acc-1",
      delivery: delivery([
        { files: [{ id: "f1", content: statementFile(OURS, 1) }] },
      ]),
    });

    const ackFailure = await syncBankDelivery(importer(), {
      accountId: "acc-1",
      delivery: delivery(
        [{ files: [{ id: "f1", content: statementFile(OURS, 1) }] }],
        () => AsyncResult.err(dbError("unexpected", "ack failed")),
      ),
    });

    expect(!pageFailure.ok && pageFailure.error.message).toBe("no page");
    expect(!unreadable.ok && unreadable.error.hint).toBe("BANK_FILE_INVALID");
    expect(!unreadable.ok && unreadable.error.message).toContain("f1");
    expect(!unnamed.ok && unnamed.error.message).toContain("october.cod");
    expect(!importFailure.ok && importFailure.error.message).toBe(
      "import failed",
    );
    expect(!ackFailure.ok && ackFailure.error.message).toBe("ack failed");
  });

  it("refuses a delivery for another API version", async () => {
    const result = await syncBankDelivery(importer(), {
      accountId: "acc-1",
      // SAFETY: a delivery written for a future API version.
      delivery: {
        ...delivery([]),
        apiVersion: 2,
      } as unknown as BankFileDelivery,
    });

    expect(result.ok).toBe(false);
  });
});
