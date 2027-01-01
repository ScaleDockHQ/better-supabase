import type { XmlParserModule } from "../../core/xml.ts";
import type { BankDeliverySync, BankStatementImport } from "./banking.ts";
import type { BankStatementParseOptions } from "./camt053.ts";
import type {
  BankDate,
  BankStatementInput,
  ParsedBankStatement,
} from "./statement.ts";

import { portOf } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { parseCamt053 } from "./camt053.ts";
import { parseCoda } from "./coda.ts";
import { parseMt940 } from "./mt940.ts";

/** The statement file formats a delivery can carry. */
export type BankFileFormat = "camt053" | "mt940" | "coda";

/** One statement file a delivery service holds for the organization. */
export interface BankStatementFile {
  /** The service's id of the file, passed to `acknowledge`. */
  readonly id: string;
  readonly name?: string;
  /**
   * The format, when the service says; otherwise `parseBankStatementFile` reads
   * it off the content.
   */
  readonly format?: BankFileFormat;
  /** The file's text. */
  readonly content: string;
  /** When the service received the file, an ISO 8601 timestamp. */
  readonly receivedAt?: string;
}

/** One page of delivered files. */
export interface BankFilePage {
  readonly files: readonly BankStatementFile[];
  /** Pass it back as `cursor` for the next page; absent on the last page. */
  readonly nextCursor?: string;
}

/**
 * A service that delivers bank statement files, such as an accountant tool that
 * collects CODA files for each bank mandate. Versioned: a breaking change ships
 * a new `apiVersion`. better-supabase bundles none; a provider package
 * implements the pull side, and a webhook route hands the files it receives to
 * `parseBankStatementFile` and `Banking.importStatement` itself.
 */
export interface BankFileDelivery {
  readonly apiVersion: 1;
  /** The service's name, such as `codabox`. */
  readonly name: string;
  /** The files delivered on or after `since`, one page per call. */
  files(input: {
    readonly since?: BankDate;
    readonly cursor?: string;
  }): AsyncResult<BankFilePage>;
  /** Tells the service a file is imported, so it stops listing it. */
  acknowledge?(fileId: string): AsyncResult<void>;
}

/** Checks the delivery's `apiVersion` before `Banking` reads from it. */
export function bankFileDeliveryOf(
  delivery: BankFileDelivery,
): BankFileDelivery {
  portOf(
    `bank file delivery "${delivery.name}"`,
    "bank file delivery",
    delivery,
  );

  return delivery;
}

/** The format of a statement file, read off its content. */
export function sniffBankFileFormat(content: string): BankFileFormat {
  const head = content.trimStart();

  if (head.startsWith("<")) {
    return "camt053";
  }

  if (/^\{1:|^:20:/m.test(head)) {
    return "mt940";
  }

  if (/^0{4}/.test(head)) {
    return "coda";
  }

  throw new TypeError("Not a camt.053, MT940 or CODA statement file");
}

/**
 * Reads a delivered file with the parser of its format. Rejects with a
 * `TypeError` for a file it can't read. camt.053 loads `fast-xml-parser` on
 * first use unless `options.xmlParser` has it, which is why this is async.
 */
export async function parseBankStatementFile(
  file: Pick<BankStatementFile, "content" | "format">,
  options: BankStatementParseOptions = {},
): Promise<ParsedBankStatement[]> {
  const format = file.format ?? sniffBankFileFormat(file.content);

  switch (format) {
    case "camt053": {
      return parseCamt053(file.content, options);
    }

    case "mt940": {
      return parseMt940(file.content);
    }

    case "coda": {
      return parseCoda(file.content);
    }

    default: {
      const never: never = format;

      throw new TypeError(`Unknown statement file format: ${String(never)}`);
    }
  }
}

/**
 * `Banking.syncDelivery`: reads every page of the delivery, imports the
 * statements of each file through `client.importStatement` and acknowledges the
 * file.
 */
export function syncBankDelivery(
  client: {
    importStatement(input: {
      accountId: string;
      statement: BankStatementInput;
    }): AsyncResult<BankStatementImport>;
  },
  input: {
    accountId: string;
    delivery: BankFileDelivery;
    since?: BankDate;
    iban?: string;
    maxPages?: number;
    xmlParser?: XmlParserModule;
  },
): AsyncResult<BankDeliverySync> {
  const { accountId, delivery, since, iban, maxPages, xmlParser } = input;

  return AsyncResult.from(async () => {
    const checked = bankFileDeliveryOf(delivery);
    const limit = maxPages ?? 200;
    const wanted = iban?.replaceAll(/\s/g, "").toUpperCase();
    let cursor: string | undefined;
    let files = 0;
    let imported = 0;
    let skipped = 0;
    let pages = 0;

    for (;;) {
      if (pages >= limit) {
        return err(
          dbError(
            "unexpected",
            "The delivery returned more pages than allowed",
            { hint: "BANK_FEED_PAGES_EXCEEDED" },
          ),
        );
      }

      const page = await checked.files({
        ...(since === undefined ? {} : { since }),
        ...(cursor === undefined ? {} : { cursor }),
      });

      if (!page.ok) {
        return page;
      }

      pages += 1;

      for (const file of page.data.files) {
        let statements: ParsedBankStatement[];

        try {
          statements = await parseBankStatementFile(
            file,
            xmlParser === undefined ? {} : { xmlParser },
          );
        } catch (error) {
          return err(
            dbError(
              "invalid_input",
              `The file ${file.name ?? file.id} can't be read: ${error instanceof Error ? error.message : String(error)}`,
              { hint: "BANK_FILE_INVALID" },
            ),
          );
        }

        for (const statement of statements) {
          if (
            wanted !== undefined &&
            statement.account.iban !== undefined &&
            statement.account.iban !== wanted
          ) {
            continue;
          }

          const done = await client.importStatement({ accountId, statement });

          if (!done.ok) {
            return done;
          }

          imported += done.data.imported;
          skipped += done.data.skipped;
        }

        files += 1;

        if (checked.acknowledge) {
          const acknowledged = await checked.acknowledge(file.id);

          if (!acknowledged.ok) {
            return acknowledged;
          }
        }
      }

      cursor = page.data.nextCursor;

      if (cursor === undefined) {
        return ok({ files, imported, skipped });
      }
    }
  });
}
