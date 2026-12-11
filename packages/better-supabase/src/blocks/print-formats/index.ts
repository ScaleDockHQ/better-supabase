/** Letterheads, print formats and the printer, behind the `PdfRenderer` port. */
export {
  createPrintFormats,
  type Letterhead,
  type LetterheadInput,
  type Margins,
  type Orientation,
  type Paper,
  type PrintFormat,
  type PrintFormatInput,
  type PrintFormats,
  type PrintFormatsOptions,
  type PrintedDocument,
  type RecordPrintedInput,
  type ResolvedPrintFormat,
  type ResolveInput,
} from "./print-formats.ts";

export {
  composeHtml,
  escapeHtml,
  hashBytes,
  pageRule,
  type ComposeInput,
} from "./compose.ts";

export {
  browserRenderer,
  httpRenderer,
  reactPdfRenderer,
  type BrowserLike,
  type BrowserPageLike,
  type FetchLike,
  type HttpRendererOptions,
  type PdfRenderer,
  type PdfRenderInput,
  type ReactPdfOptions,
} from "./renderers.ts";

export {
  createPrinter,
  type PdfStore,
  type PrintInput,
  type Printer,
  type PrinterOptions,
  type PrintResult,
} from "./printer.ts";

export {
  extendBlock,
  withBlockHooks,
  wrapTransport,
} from "../../core/block-hooks.ts";

export type {
  BlockHooks,
  BlockTransportMiddleware,
} from "../../core/block-hooks.ts";

export {
  dbTransport,
  rpcTransport,
  sqlTransport,
} from "../../core/block-transport.ts";

export type { BlockTransport, RpcClient } from "../../core/block-transport.ts";

export { printFormatsBlock } from "./manifest.ts";

export { printFormatsEvents } from "./events.ts";

export type {
  LetterheadEventData,
  PrintedDocumentEventData,
  PrintFormatEventData,
  PrintFormatsEvents,
} from "./events.ts";
