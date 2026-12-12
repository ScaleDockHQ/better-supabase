import type {
  Letterhead,
  Margins,
  Orientation,
  Paper,
  PrintFormat,
} from "./print-formats.ts";

/** What a renderer turns into a PDF. */
export interface PdfRenderInput {
  /** The composed page: the body on its letterhead and format. */
  readonly html: string;
  readonly paper: Paper;
  readonly orientation: Orientation;
  /** In millimetres. */
  readonly margins: Margins;
  /** For a renderer that lays the page out itself rather than from `html`. */
  readonly document: { readonly type: string; readonly id: string };
  readonly format: PrintFormat;
  readonly letterhead: Letterhead | undefined;
  /** The body as given, before the letterhead was added. */
  readonly body: string;
  readonly locale: string | undefined;
}

/**
 * The port between the print engine and whatever makes PDFs: a headless
 * browser, React PDF, or a PDF service. The core depends on no renderer.
 */
export interface PdfRenderer {
  /** Names the renderer in `printed_documents.renderer`. */
  readonly name: string;
  render(input: PdfRenderInput): Promise<Uint8Array>;
}

/** The part of a Puppeteer or Playwright page the browser renderer calls. */
export interface BrowserPageLike {
  setContent(html: string, options?: { waitUntil?: string }): Promise<unknown>;
  pdf(options: {
    format?: string;
    landscape?: boolean;
    printBackground?: boolean;
    preferCSSPageSize?: boolean;
    margin?: { top: string; right: string; bottom: string; left: string };
  }): Promise<Uint8Array>;
  close(): Promise<unknown>;
}

/** The part of a Puppeteer or Playwright browser or context it calls. */
export interface BrowserLike {
  newPage(): Promise<BrowserPageLike>;
}

const mm = (value: number): string => `${String(value)}mm`;

/**
 * A renderer over a headless browser that you launched: Puppeteer, Playwright
 * or `@sparticuz/chromium` on a serverless function. It opens a page for each
 * render and closes it again.
 */
export function browserRenderer(
  browser: BrowserLike,
  name = "browser",
): PdfRenderer {
  return {
    name,
    async render(input) {
      const page = await browser.newPage();

      try {
        await page.setContent(input.html, { waitUntil: "load" });

        return await page.pdf({
          format: input.paper,
          landscape: input.orientation === "landscape",
          printBackground: true,
          preferCSSPageSize: true,
          margin: {
            top: mm(input.margins.top),
            right: mm(input.margins.right),
            bottom: mm(input.margins.bottom),
            left: mm(input.margins.left),
          },
        });
      } finally {
        await page.close();
      }
    },
  };
}

/** What `reactPdfRenderer` needs from `@react-pdf/renderer`. */
export interface ReactPdfOptions {
  /** `renderToBuffer` from `@react-pdf/renderer`. */
  readonly renderToBuffer: (element: never) => Promise<Uint8Array>;
  /**
   * Builds the React PDF element for a document from the same input the HTML
   * renderers get: the body, the format and the letterhead.
   */
  readonly document: (input: PdfRenderInput) => unknown;
  readonly name?: string;
}

/**
 * A renderer over React PDF. The `document` callback lays the page out with
 * React PDF components, since React PDF does not read HTML.
 */
export function reactPdfRenderer(options: ReactPdfOptions): PdfRenderer {
  return {
    name: options.name ?? "react-pdf",
    async render(input) {
      // SAFETY: `renderToBuffer` takes the element the app's own `document` builds, which this package can't name.
      const element = options.document(input) as never;

      return options.renderToBuffer(element);
    },
  };
}

/** The part of `fetch` the HTTP renderer calls. */
export type FetchLike = (
  url: string,
  init: { method: string; headers: Record<string, string>; body: string },
) => Promise<{
  ok: boolean;
  status: number;
  arrayBuffer(): Promise<ArrayBuffer>;
}>;

export interface HttpRendererOptions {
  /** The PDF service's endpoint. It gets the JSON below and answers a PDF. */
  readonly url: string;
  readonly headers?: Readonly<Record<string, string>>;
  readonly fetch?: FetchLike;
  readonly name?: string;
}

/**
 * A renderer over a PDF service: it POSTs `{ html, paper, orientation, margins
 * }` as JSON and expects the PDF bytes back.
 */
export function httpRenderer(options: HttpRendererOptions): PdfRenderer {
  const send: FetchLike = options.fetch ?? ((url, init) => fetch(url, init));

  return {
    name: options.name ?? "http",
    async render(input) {
      const response = await send(options.url, {
        method: "POST",
        headers: { "content-type": "application/json", ...options.headers },
        body: JSON.stringify({
          html: input.html,
          paper: input.paper,
          orientation: input.orientation,
          margins: input.margins,
        }),
      });

      if (!response.ok) {
        throw new Error(`the PDF service answered ${String(response.status)}`);
      }

      return new Uint8Array(await response.arrayBuffer());
    },
  };
}
