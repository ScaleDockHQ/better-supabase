import type { UploadBody } from "./bucket.ts";

/** The type Storage records for bytes whose type nobody declared. */
export const OCTET_STREAM = "application/octet-stream";

/** Runtimes whose `fetch` sends a `ReadableStream` body with `duplex: "half"`. */
const SERVER_AGENT = /^(?:Node\.js|Deno|Bun|Cloudflare-Workers)\//;

/**
 * Whether this runtime streams request bodies. Browsers stream them only over
 * HTTP/2 in Chromium, so a browser keeps sending the Blob itself.
 */
export function streamsRequestBodies(): boolean {
  // SAFETY: some runtimes have no `navigator`, and `userAgent` is read as
  // unknown.
  const host = globalThis as {
    readonly navigator?: { readonly userAgent?: unknown };
  };

  const agent = host.navigator?.userAgent;

  return typeof agent !== "string" || SERVER_AGENT.test(agent);
}

function isStream(body: UploadBody): body is ReadableStream<Uint8Array> {
  return (
    typeof ReadableStream !== "undefined" && body instanceof ReadableStream
  );
}

/**
 * The body and content type to hand storage-js. storage-js wraps every `Blob`
 * in multipart `FormData`, which for a 256 MB in-memory Blob peaks at +768 MB
 * against +22 to +47 MB for a stream (supabase/supabase-js#2899 tracks the
 * missing resumable upload). On a server runtime a Blob goes out as its own
 * stream instead, which also keeps a file-backed Blob (`fs.openAsBlob`) on
 * disk. A stream without a declared type is recorded as
 * `application/octet-stream`, never as storage-js's `text/plain` default, so a
 * bucket's `allowedMimeTypes` judges it as bytes of unknown type.
 */
export function rawBody(
  body: UploadBody,
  contentType: string | undefined,
): { readonly body: UploadBody; readonly contentType: string | undefined } {
  if (isStream(body)) {
    return { body, contentType: contentType ?? OCTET_STREAM };
  }

  if (
    typeof Blob !== "undefined" &&
    body instanceof Blob &&
    streamsRequestBodies()
  ) {
    return {
      body: body.stream(),
      contentType: contentType ?? (body.type || OCTET_STREAM),
    };
  }

  return { body, contentType };
}

/** Splits `items` into runs of at most `size`. */
export function chunks<T>(items: readonly T[], size: number): T[][] {
  const out: T[][] = [];

  for (let index = 0; index < items.length; index += size) {
    out.push(items.slice(index, index + size));
  }

  return out;
}
