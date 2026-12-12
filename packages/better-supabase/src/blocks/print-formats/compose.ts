import type { Letterhead, Margins, PrintFormat } from "./print-formats.ts";

/** Escapes text for HTML element content and quoted attribute values. */
export function escapeHtml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

/** Keeps a style fragment from closing its own `<style>` element. */
const safeCss = (css: string): string =>
  css.replaceAll(/<\/style/gi, "<\\/style");

const lines = (text: string | undefined): string =>
  text === undefined
    ? ""
    : text
        .split("\n")
        .map((line) => escapeHtml(line.trim()))
        .filter((line) => line !== "")
        .join("<br>");

/** What `composeHtml` lays out. */
export interface ComposeInput {
  /** The document's HTML, from your own template. It is not escaped. */
  readonly body: string;
  readonly format: Pick<
    PrintFormat,
    "paper" | "orientation" | "margins" | "css"
  >;
  readonly letterhead?: Letterhead | undefined;
  /** A BCP 47 tag for the `lang` attribute. */
  readonly locale?: string | undefined;
  /** The document title, for the PDF's metadata. */
  readonly title?: string | undefined;
  /**
   * Turns the letterhead's logo path into a `src` the renderer can load, such
   * as a signed storage URL or a data URI. Without it the logo is left out.
   */
  readonly logoSrc?: ((path: string) => string) | undefined;
}

const PAGE_SIZES: Readonly<Record<PrintFormat["paper"], string>> = {
  A4: "A4",
  A5: "A5",
  Letter: "Letter",
  Legal: "Legal",
};

const mm = (value: number): string => `${String(value)}mm`;

/** The `@page` rule for a format. */
export function pageRule(
  format: Pick<PrintFormat, "paper" | "orientation" | "margins">,
): string {
  const m: Margins = format.margins;

  return `@page { size: ${PAGE_SIZES[format.paper]} ${format.orientation}; margin: ${mm(m.top)} ${mm(m.right)} ${mm(m.bottom)} ${mm(m.left)}; }`;
}

function headerHtml(
  letterhead: Letterhead,
  logoSrc: ((path: string) => string) | undefined,
): string {
  const logo =
    letterhead.logoPath === undefined || logoSrc === undefined
      ? ""
      : `<img class="bsb-logo" alt="" src="${escapeHtml(logoSrc(letterhead.logoPath))}">`;

  const sender = [
    letterhead.senderName === undefined
      ? ""
      : `<strong>${escapeHtml(letterhead.senderName)}</strong>`,
    lines(letterhead.address),
  ]
    .filter((part) => part !== "")
    .join("<br>");

  return `<header class="bsb-letterhead">${logo}<div class="bsb-sender">${sender}</div></header>`;
}

function footerHtml(letterhead: Letterhead): string {
  const parts = [
    letterhead.registration,
    letterhead.taxId,
    letterhead.bank,
    letterhead.footer,
  ]
    .filter((part): part is string => part !== undefined && part !== "")
    .map((part) => lines(part));

  return parts.length === 0
    ? ""
    : `<footer class="bsb-footer">${parts.join(" &middot; ")}</footer>`;
}

const BASE_CSS = `body { font-family: sans-serif; font-size: 10pt; color: #111; }
.bsb-letterhead { display: flex; justify-content: space-between; align-items: flex-start; margin-bottom: 12mm; }
.bsb-logo { max-height: 18mm; max-width: 60mm; }
.bsb-sender { text-align: right; font-size: 9pt; }
.bsb-footer { margin-top: 12mm; padding-top: 3mm; border-top: 1px solid #999; font-size: 8pt; color: #444; }`;

/**
 * Lays a document's body out on a letterhead and a format as one HTML page. It
 * is a pure function of its input: the same body, letterhead and format give
 * the same string, so its hash identifies what was printed.
 */
export function composeHtml(input: ComposeInput): string {
  const head =
    input.letterhead === undefined
      ? ""
      : headerHtml(input.letterhead, input.logoSrc);

  const foot =
    input.letterhead === undefined ? "" : footerHtml(input.letterhead);

  const css =
    input.format.css === undefined ? "" : `\n${safeCss(input.format.css)}`;

  const lang =
    input.locale === undefined ? "" : ` lang="${escapeHtml(input.locale)}"`;

  const title =
    input.title === undefined
      ? ""
      : `<title>${escapeHtml(input.title)}</title>`;

  return `<!doctype html><html${lang}><head><meta charset="utf-8">${title}<style>${pageRule(input.format)}\n${BASE_CSS}${css}</style></head><body>${head}<main>${input.body}</main>${foot}</body></html>`;
}

/** The SHA-256 of bytes as lowercase hex, through Web Crypto. */
export async function hashBytes(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array(bytes));

  return [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}
