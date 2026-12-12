import type {
  AsyncResult as AsyncResultType,
  Result,
} from "../../core/result.ts";
import type {
  PrintedDocument,
  PrintFormats,
  ResolvedPrintFormat,
} from "./print-formats.ts";
import type { PdfRenderer } from "./renderers.ts";

import { invalidInput } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { asDbError, sha256Hex } from "../shared.ts";
import { composeHtml, hashBytes } from "./compose.ts";

/** Stores a PDF and returns its path in storage, never a URL. */
export type PdfStore = (
  pdf: Uint8Array,
  info: {
    readonly documentType: string;
    readonly documentId: string;
    readonly pdfHash: string;
  },
) => Promise<string>;

export interface PrinterOptions {
  /**
   * The `print-formats` client, or any object with its three read and record
   * methods.
   */
  readonly formats: Pick<PrintFormats, "record" | "resolve" | "printed">;
  readonly renderer: PdfRenderer;
  /** Saves each PDF; its path goes on the record. Without it nothing is stored. */
  readonly store?: PdfStore;
  /** Turns a letterhead's logo path into a `src` the renderer can load. */
  readonly logoSrc?: (path: string) => string;
}

export interface PrintInput {
  readonly document: { readonly type: string; readonly id: string };
  /** The document's HTML, from your own template. It is not escaped. */
  readonly body: string;
  /** The PDF's title. */
  readonly title?: string;
  readonly legalEntityId?: string;
  readonly locale?: string;
  /** The format's name. Default `default`. */
  readonly name?: string;
  /**
   * Print from the format and letterhead the first PDF of this document used,
   * when there is one, so a letterhead edited since leaves the issued document
   * as it was. Default `true`. Pass `false` to print from the current ones.
   */
  readonly issued?: boolean;
}

export interface PrintResult {
  readonly pdf: Uint8Array;
  readonly html: string;
  readonly printed: PrintedDocument;
  /**
   * `true` when the format and letterhead came from the first PDF, not the
   * current ones. Nothing is stored or recorded then: `printed` is that first
   * PDF's record, and `html` and `pdf` are a fresh render of it.
   */
  readonly fromIssued: boolean;
  /**
   * For an issued reprint, whether the composed HTML hashes as it did when
   * issued.
   */
  readonly unchanged: boolean;
}

export interface Printer {
  /**
   * Composes the document on its letterhead and format, renders the PDF, stores
   * it when a store is set, and records the hashes. The same body on the same
   * letterhead and format always composes the same HTML, so its hash matches
   * the one recorded.
   */
  print(input: PrintInput): AsyncResultType<PrintResult>;
}

/** The format and letterhead a printed copy used, as a resolved format. */
function snapshotOf(printed: PrintedDocument): ResolvedPrintFormat {
  return {
    ...printed.format,
    ...(printed.letterhead === undefined
      ? {}
      : { letterhead: printed.letterhead }),
  };
}

/** Prints documents through a renderer and records what it made. */
export function createPrinter(options: PrinterOptions): Printer {
  return {
    print: (input) =>
      AsyncResult.from(async (): Promise<Result<PrintResult>> => {
        try {
          if (input.body.trim() === "") {
            return err(
              invalidInput("a document needs a body to print", [
                {
                  path: ["body"],
                  code: "PRINT_FORMATS_INVALID",
                  message: "empty",
                },
              ]),
            );
          }

          let resolved: ResolvedPrintFormat | undefined;
          let issued: PrintedDocument | undefined;

          if (input.issued !== false) {
            const earlier = await options.formats.printed({
              documentType: input.document.type,
              documentId: input.document.id,
              limit: 500,
            });

            if (!earlier.ok) {
              return earlier;
            }

            issued = earlier.data.at(-1);
            resolved = issued === undefined ? undefined : snapshotOf(issued);
          }

          if (resolved === undefined) {
            const found = await options.formats.resolve({
              documentType: input.document.type,
              ...(input.legalEntityId === undefined
                ? {}
                : { legalEntityId: input.legalEntityId }),
              ...(input.locale === undefined ? {} : { locale: input.locale }),
              ...(input.name === undefined ? {} : { name: input.name }),
            });

            if (!found.ok) {
              return found;
            }

            resolved = found.data;
          }

          const html = composeHtml({
            body: input.body,
            format: resolved,
            letterhead: resolved.letterhead,
            locale: input.locale,
            title: input.title,
            logoSrc: options.logoSrc,
          });

          const pdf = await options.renderer.render({
            html,
            paper: resolved.paper,
            orientation: resolved.orientation,
            margins: resolved.margins,
            document: input.document,
            format: resolved,
            letterhead: resolved.letterhead,
            body: input.body,
            locale: input.locale,
          });

          const htmlHash = await sha256Hex(html);
          const pdfHash = await hashBytes(pdf);

          if (issued !== undefined) {
            return ok({
              pdf,
              html,
              printed: issued,
              fromIssued: true,
              unchanged: issued.htmlHash === htmlHash,
            });
          }

          const pdfPath =
            options.store === undefined
              ? undefined
              : await options.store(pdf, {
                  documentType: input.document.type,
                  documentId: input.document.id,
                  pdfHash,
                });

          const recorded = await options.formats.record({
            documentType: input.document.type,
            documentId: input.document.id,
            htmlHash,
            pdfHash,
            byteSize: pdf.byteLength,
            renderer: options.renderer.name,
            ...(pdfPath === undefined ? {} : { pdfPath }),
            ...(input.legalEntityId === undefined
              ? {}
              : { legalEntityId: input.legalEntityId }),
            ...(input.locale === undefined ? {} : { locale: input.locale }),
            ...(input.name === undefined ? {} : { name: input.name }),
          });

          if (!recorded.ok) {
            return recorded;
          }

          return ok({
            pdf,
            html,
            printed: recorded.data,
            fromIssued: false,
            unchanged: true,
          });
        } catch (cause) {
          return err(asDbError(cause));
        }
      }),
  };
}
