import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";

export interface PrintFormatsOptions
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<PrintFormats>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
  /** Claims `idempotencyKey`s: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
}

export type Paper = "A4" | "A5" | "Letter" | "Legal";

export type Orientation = "portrait" | "landscape";

/** Page margins in millimetres. */
export interface Margins {
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  readonly left: number;
}

/** The sender block that prints on every page of a legal entity's documents. */
export interface Letterhead {
  readonly id: string;
  readonly organizationId: string;
  /** Absent for the organization's own letterhead. */
  readonly legalEntityId?: string;
  readonly name: string;
  /** The logo's path in storage, never a URL. */
  readonly logoPath?: string;
  readonly senderName?: string;
  readonly address?: string;
  readonly registration?: string;
  readonly taxId?: string;
  readonly bank?: string;
  readonly footer?: string;
  /** Raised each time the content changes. */
  readonly version: number;
  readonly active: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** How one document type prints for a legal entity and a locale. */
export interface PrintFormat {
  readonly id: string;
  readonly organizationId: string;
  readonly legalEntityId?: string;
  readonly documentType: string;
  /** A BCP 47 tag; absent for any locale. */
  readonly locale?: string;
  readonly name: string;
  readonly letterheadId?: string;
  readonly paper: Paper;
  readonly orientation: Orientation;
  readonly margins: Margins;
  /** Extra CSS appended to the page's own. */
  readonly css?: string;
  readonly version: number;
  readonly active: boolean;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** A format with the letterhead it prints on. */
export interface ResolvedPrintFormat extends PrintFormat {
  readonly letterhead?: Letterhead;
}

/** A PDF that was made, with the format and letterhead as they were. */
export interface PrintedDocument {
  readonly id: string;
  readonly organizationId: string;
  readonly documentType: string;
  readonly documentId: string;
  readonly legalEntityId?: string;
  readonly locale?: string;
  readonly formatId?: string;
  readonly formatVersion: number;
  /** The format at print time. */
  readonly format: PrintFormat;
  /** The letterhead at print time. */
  readonly letterhead?: Letterhead;
  /** The SHA-256 of the HTML that was rendered, in hex. */
  readonly htmlHash: string;
  /** The SHA-256 of the PDF, in hex. */
  readonly pdfHash: string;
  /** Where the PDF is stored, as a storage path. */
  readonly pdfPath?: string;
  readonly byteSize?: number;
  readonly renderer?: string;
  readonly printedBy?: string;
  readonly printedAt: Temporal.Instant;
}

export interface LetterheadInput {
  /** Default `default`. */
  readonly name?: string;
  /** The legal entity it belongs to; omit it for the organization's own. */
  readonly legalEntityId?: string;
  /** A field left out keeps its value; `null` clears it. */
  readonly logoPath?: string | null;
  readonly senderName?: string | null;
  readonly address?: string | null;
  readonly registration?: string | null;
  readonly taxId?: string | null;
  readonly bank?: string | null;
  readonly footer?: string | null;
  readonly active?: boolean;
  /**
   * The `updatedAt` you read. When the saved row changed since, the save fails
   * with a `conflict` (`STALE_WRITE`) instead of overwriting it.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  /** Makes a retry return the first result (needs the `idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

export interface PrintFormatInput {
  readonly documentType: string;
  readonly legalEntityId?: string;
  readonly locale?: string;
  /** Default `default`. */
  readonly name?: string;
  readonly letterheadId?: string | null;
  readonly paper?: Paper;
  readonly orientation?: Orientation;
  readonly margins?: Margins;
  readonly css?: string | null;
  readonly active?: boolean;
  /**
   * The `updatedAt` you read. When the saved row changed since, the save fails
   * with a `conflict` (`STALE_WRITE`) instead of overwriting it.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  /** Makes a retry return the first result (needs the `idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

export interface ResolveInput {
  readonly documentType: string;
  readonly legalEntityId?: string;
  readonly locale?: string;
  readonly name?: string;
}

export interface RecordPrintedInput extends ResolveInput {
  readonly documentId: string;
  readonly htmlHash: string;
  readonly pdfHash: string;
  readonly pdfPath?: string;
  readonly byteSize?: number;
  readonly renderer?: string;
  /** Makes a retry return the first result (needs the `idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

export interface PrintFormats {
  /**
   * Saves a letterhead. Changing any field raises its version; saving the same
   * content again changes nothing. Needs `print_formats.manage`.
   */
  saveLetterhead(input: LetterheadInput): AsyncResult<Letterhead>;
  /**
   * Saves the format of a slot (document type, legal entity, locale, name).
   * Needs `print_formats.manage`.
   */
  saveFormat(input: PrintFormatInput): AsyncResult<PrintFormat>;
  letterheads(options?: {
    readonly legalEntityId?: string;
  }): AsyncResult<readonly Letterhead[]>;
  formats(options?: {
    readonly documentType?: string;
    readonly legalEntityId?: string;
  }): AsyncResult<readonly PrintFormat[]>;
  /**
   * The format a document prints with: the legal entity's own beats the
   * organization's, and an exact locale beats one for any locale. Fails with
   * `PRINT_FORMATS_FORMAT_NOT_FOUND` when none fits.
   */
  resolve(input: ResolveInput): AsyncResult<ResolvedPrintFormat>;
  /**
   * Records a PDF that was made, with the resolved format and letterhead as
   * they are now. Needs `print_formats.print`.
   */
  record(input: RecordPrintedInput): AsyncResult<PrintedDocument>;
  /** The PDFs made for a document, latest first. */
  printed(options?: {
    readonly documentType?: string;
    readonly documentId?: string;
    readonly limit?: number;
  }): AsyncResult<readonly PrintedDocument[]>;
}

function marginsOf(value: unknown): Margins {
  const row = recordOf(value, "margins");

  const side = (key: string): number => {
    const found = Number(row[key]);

    if (!Number.isFinite(found) || found < 0) {
      throw new TypeError(`margins.${key} is a number of millimetres`);
    }

    return found;
  };

  return {
    top: side("top"),
    right: side("right"),
    bottom: side("bottom"),
    left: side("left"),
  };
}

function letterheadOf(value: unknown, fn: string): Letterhead {
  const row = recordOf(value, fn);
  const legalEntityId = optionalText(row["legalEntityId"]);
  const logoPath = optionalText(row["logoPath"]);
  const senderName = optionalText(row["senderName"]);
  const address = optionalText(row["address"]);
  const registration = optionalText(row["registration"]);
  const taxId = optionalText(row["taxId"]);
  const bank = optionalText(row["bank"]);
  const footer = optionalText(row["footer"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    name: textOf(row["name"]),
    version: Number(row["version"]),
    active: row["active"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...(legalEntityId === undefined ? {} : { legalEntityId }),
    ...(logoPath === undefined ? {} : { logoPath }),
    ...(senderName === undefined ? {} : { senderName }),
    ...(address === undefined ? {} : { address }),
    ...(registration === undefined ? {} : { registration }),
    ...(taxId === undefined ? {} : { taxId }),
    ...(bank === undefined ? {} : { bank }),
    ...(footer === undefined ? {} : { footer }),
  };
}

function formatOf(value: unknown, fn: string): PrintFormat {
  const row = recordOf(value, fn);
  const legalEntityId = optionalText(row["legalEntityId"]);
  const locale = optionalText(row["locale"]);
  const letterheadId = optionalText(row["letterheadId"]);
  const css = optionalText(row["css"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    documentType: textOf(row["documentType"]),
    name: textOf(row["name"]),
    // SAFETY: the SQL check constraints limit paper and orientation to these values.
    paper: textOf(row["paper"]) as Paper,
    // SAFETY: the SQL check constraint limits orientation to these values.
    orientation: textOf(row["orientation"]) as Orientation,
    margins: marginsOf(row["margins"]),
    version: Number(row["version"]),
    active: row["active"] === true,
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
    ...(legalEntityId === undefined ? {} : { legalEntityId }),
    ...(locale === undefined ? {} : { locale }),
    ...(letterheadId === undefined ? {} : { letterheadId }),
    ...(css === undefined ? {} : { css }),
  };
}

function resolvedOf(value: unknown, fn: string): ResolvedPrintFormat {
  const row = recordOf(value, fn);
  const head = row["letterhead"];

  return {
    ...formatOf(row, fn),
    ...(isRecord(head) ? { letterhead: letterheadOf(head, fn) } : {}),
  };
}

function printedOf(value: unknown, fn: string): PrintedDocument {
  const row = recordOf(value, fn);
  const legalEntityId = optionalText(row["legalEntityId"]);
  const locale = optionalText(row["locale"]);
  const formatId = optionalText(row["formatId"]);
  const pdfPath = optionalText(row["pdfPath"]);
  const renderer = optionalText(row["renderer"]);
  const printedBy = optionalText(row["printedBy"]);
  const size = optionalText(row["byteSize"]);
  const head = row["letterhead"];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    documentType: textOf(row["documentType"]),
    documentId: textOf(row["documentId"]),
    formatVersion: Number(row["formatVersion"]),
    format: formatOf(row["format"], fn),
    htmlHash: textOf(row["htmlHash"]),
    pdfHash: textOf(row["pdfHash"]),
    printedAt: requiredInstant(row["printedAt"], "printedAt"),
    ...(isRecord(head) ? { letterhead: letterheadOf(head, fn) } : {}),
    ...(legalEntityId === undefined ? {} : { legalEntityId }),
    ...(locale === undefined ? {} : { locale }),
    ...(formatId === undefined ? {} : { formatId }),
    ...(pdfPath === undefined ? {} : { pdfPath }),
    ...(size === undefined ? {} : { byteSize: Number(size) }),
    ...(renderer === undefined ? {} : { renderer }),
    ...(printedBy === undefined ? {} : { printedBy }),
  };
}

/** A field of `fields`: left out when `undefined`, sent as null to clear it. */
const defined = (
  entries: Readonly<Record<string, unknown>>,
): Record<string, unknown> =>
  Object.fromEntries(
    Object.entries(entries).filter(([, value]) => value !== undefined),
  );

/** The `print-formats` SQL module as typed calls. */
export function createPrintFormats(options: PrintFormatsOptions): PrintFormats {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);

  const client: PrintFormats = {
    saveLetterhead: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          name: input.name ?? "default",
          legal_entity_id: input.legalEntityId ?? null,
          fields: defined({
            logoPath: input.logoPath,
            senderName: input.senderName,
            address: input.address,
            registration: input.registration,
            taxId: input.taxId,
            bank: input.bank,
            footer: input.footer,
            active: input.active,
            expectedVersion: input.expectedVersion?.toString(),
          }),
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "upsert_letterhead",
          args: sent,
          run: () => call("upsert_letterhead", sent, (value) => value),
          decode: (value) => letterheadOf(value, "upsert_letterhead"),
        });
      }),
    saveFormat: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          document_type: input.documentType,
          fields: defined({
            letterheadId: input.letterheadId,
            paper: input.paper,
            orientation: input.orientation,
            margins: input.margins,
            css: input.css,
            active: input.active,
            expectedVersion: input.expectedVersion?.toString(),
          }),
          legal_entity_id: input.legalEntityId ?? null,
          locale: input.locale ?? null,
          name: input.name ?? "default",
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "upsert_print_format",
          args: sent,
          run: () => call("upsert_print_format", sent, (value) => value),
          decode: (value) => formatOf(value, "upsert_print_format"),
        });
      }),
    letterheads: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_letterheads",
          {
            tenant: organizationId,
            legal_entity_id: list.legalEntityId ?? null,
          },
          (value) =>
            recordsOf(value, "list_letterheads").map((row) =>
              letterheadOf(row, "list_letterheads"),
            ),
        ),
      ),
    formats: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_print_formats",
          {
            tenant: organizationId,
            document_type: list.documentType ?? null,
            legal_entity_id: list.legalEntityId ?? null,
          },
          (value) =>
            recordsOf(value, "list_print_formats").map((row) =>
              formatOf(row, "list_print_formats"),
            ),
        ),
      ),
    resolve: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "resolve_print_format",
          {
            tenant: organizationId,
            document_type: input.documentType,
            legal_entity_id: input.legalEntityId ?? null,
            locale: input.locale ?? null,
            name: input.name ?? "default",
          },
          (value) => resolvedOf(value, "resolve_print_format"),
        ),
      ),
    record: (input) =>
      tenant().andThen((organizationId) => {
        const sent = {
          tenant: organizationId,
          document_type: input.documentType,
          document_id: input.documentId,
          html_hash: input.htmlHash,
          pdf_hash: input.pdfHash,
          pdf_path: input.pdfPath ?? null,
          byte_size: input.byteSize ?? null,
          renderer: input.renderer ?? null,
          legal_entity_id: input.legalEntityId ?? null,
          locale: input.locale ?? null,
          name: input.name ?? "default",
        };

        return idempotentCall({
          claims: options.idempotency,
          key: input.idempotencyKey,
          scope: organizationId,
          name: "record_printed_document",
          args: sent,
          run: () => call("record_printed_document", sent, (value) => value),
          decode: (value) => printedOf(value, "record_printed_document"),
        });
      }),
    printed: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_printed_documents",
          {
            tenant: organizationId,
            document_type: list.documentType ?? null,
            document_id: list.documentId ?? null,
            max_rows: list.limit ?? 50,
          },
          (value) =>
            recordsOf(value, "list_printed_documents").map((row) =>
              printedOf(row, "list_printed_documents"),
            ),
        ),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "print-formats",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
