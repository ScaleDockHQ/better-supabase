import { acceptMatch } from "../../core/accept.ts";
import { etagMatches, strongEtag } from "../../core/etag.ts";
import { methodNotAllowed } from "../../core/problem.ts";
import { absolute } from "./seo.ts";

const CACHE_CONTROL = "public, max-age=300, stale-while-revalidate=86400";

/**
 * Whether the request asks for Markdown before HTML: its `Accept` gives
 * `text/markdown` a higher weight than `text/html`, or the same weight with a
 * more specific range. A browser and a request without `Accept` get HTML.
 */
export function prefersMarkdown(request: Request): boolean {
  const accept = request.headers.get("accept") ?? "";
  const markdown = acceptMatch(accept, "text/markdown");
  const html = acceptMatch(accept, "text/html");

  if (markdown.quality === 0 || markdown.specificity === 1) {
    return false;
  }

  return (
    markdown.quality > html.quality ||
    (markdown.quality === html.quality &&
      markdown.specificity > html.specificity)
  );
}

export interface MarkdownResponseOptions {
  /** The absolute URL of the HTML page, sent as `rel="canonical"`. */
  readonly pageUrl: string;
  /**
   * The absolute URL of the Markdown twin, such as the page's URL with `.md`. A
   * request for any other URL was negotiated, so its answer carries `Vary:
   * Accept` and names the twin in `Content-Location`.
   */
  readonly markdownUrl: string;
  /**
   * Default `public, max-age=300, stale-while-revalidate=86400`. Pass `private,
   * no-store` for a page that needs a sign-in.
   */
  readonly cacheControl?: string;
}

/**
 * The Markdown twin of a page (RFC 7763): `text/markdown; charset=utf-8` with
 * the page as `rel="canonical"` and a strong ETag. Serve it at the twin's own
 * URL, and on the page's URL when `prefersMarkdown(request)`. A matching
 * `If-None-Match` gets 304, `HEAD` the headers only, and other methods 405.
 */
export async function markdownResponse(
  request: Request,
  markdown: string,
  options: MarkdownResponseOptions,
): Promise<Response> {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return methodNotAllowed(["GET", "HEAD"]);
  }

  const twin = absolute(options.markdownUrl);
  const etag = await strongEtag(markdown);

  const headers = new Headers({
    "cache-control": options.cacheControl ?? CACHE_CONTROL,
    etag,
    link: `<${absolute(options.pageUrl)}>; rel="canonical"`,
  });

  // The path alone: behind a proxy the request's host is not the public one.
  if (new URL(request.url).pathname !== new URL(twin).pathname) {
    headers.set("vary", "Accept");
    headers.set("content-location", twin);
  }

  const ifNoneMatch = request.headers.get("if-none-match");

  if (ifNoneMatch !== null && etagMatches(ifNoneMatch, etag, "weak")) {
    return new Response(null, { status: 304, headers });
  }

  headers.set("content-type", "text/markdown; charset=utf-8");

  return new Response(request.method === "HEAD" ? null : markdown, { headers });
}

/**
 * The headers of the HTML page that has a Markdown twin: `Vary: Accept`, so a
 * cache keeps both forms apart, and the twin as `rel="alternate"`.
 */
export function markdownAlternateHeaders(markdownUrl: string): {
  readonly vary: "Accept";
  readonly link: string;
} {
  return {
    vary: "Accept",
    link: `<${absolute(markdownUrl)}>; rel="alternate"; type="text/markdown"`,
  };
}
