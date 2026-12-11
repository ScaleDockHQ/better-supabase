/**
 * Entity tags and the conditional request checks of RFC 9110 section 13 that
 * the served documents and the REST resources share.
 */

function base64url(bytes: ArrayBuffer): string {
  let binary = "";

  for (const byte of new Uint8Array(bytes)) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

/** A strong ETag: the SHA-256 of `body`, base64url, quoted. */
export async function strongEtag(body: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(body),
  );

  return `"${base64url(digest)}"`;
}

/**
 * Whether an `If-Match` or `If-None-Match` value matches `etag`. `weak`
 * comparison (`If-None-Match`, RFC 9110 section 13.1.2) ignores `W/` prefixes;
 * `strong` comparison (`If-Match`, section 13.1.1) never matches a weak tag.
 * `*` matches any current representation.
 */
export function etagMatches(
  header: string,
  etag: string,
  comparison: "weak" | "strong",
): boolean {
  const opaque = (tag: string): string => tag.replace(/^W\//, "");

  return header
    .split(",")
    .map((tag) => tag.trim())
    .some((tag) => {
      if (tag === "*") {
        return true;
      }

      const weak = tag.startsWith("W/") || etag.startsWith("W/");

      return !(comparison === "strong" && weak) && opaque(tag) === opaque(etag);
    });
}
