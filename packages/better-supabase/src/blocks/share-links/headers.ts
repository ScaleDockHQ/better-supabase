/**
 * The response headers for a page or file a share link opens. The link's token
 * is in the URL, so the page must not leak it or outlive it: `Referrer-Policy:
 * no-referrer` keeps the URL out of the `Referer` of every request the page
 * makes, `Cache-Control: private, no-store` keeps shared and browser caches
 * from serving it after the link is revoked, and `X-Robots-Tag: noindex,
 * nofollow` keeps search engines from listing it.
 */
export function shareLinkHeaders(): Readonly<Record<string, string>> {
  return {
    "Referrer-Policy": "no-referrer",
    "Cache-Control": "private, no-store",
    "X-Robots-Tag": "noindex, nofollow",
  };
}

/**
 * A copy of `response` with `shareLinkHeaders()` set, replacing the values it
 * had. Copying works for a response whose headers are immutable, such as one
 * from `fetch`.
 */
export function withShareLinkHeaders(response: Response): Response {
  const headers = new Headers(response.headers);

  for (const [name, value] of Object.entries(shareLinkHeaders())) {
    headers.set(name, value);
  }

  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}
