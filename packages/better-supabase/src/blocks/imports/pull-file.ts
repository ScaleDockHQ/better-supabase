import type { ImportItem } from "./define-import.ts";

export interface PullFileOptions {
  readonly url: string;
  readonly headers?: Readonly<Record<string, string>>;
  readonly fetch?: typeof fetch;
  readonly parse: (
    text: string,
  ) => readonly ImportItem[] | Promise<readonly ImportItem[]>;
}

export interface PullFileResult {
  readonly url: string;
  readonly etag: string | null;
  readonly items: readonly ImportItem[];
}

/**
 * Fetches an HTTPS file and parses it into import items (B15).
 * SFTP and other transports supply their own reader function so the library
 * stays free of transport dependencies.
 */
export async function pullFile(
  options: PullFileOptions,
): Promise<PullFileResult> {
  const fn = options.fetch ?? fetch;
  const response = options.headers
    ? await fn(options.url, { headers: { ...options.headers } })
    : await fn(options.url);
  if (!response.ok) {
    throw new Error(
      `pullFile failed for ${options.url}: ${String(response.status)} ${response.statusText}`,
    );
  }
  const text = await response.text();
  const items = await options.parse(text);
  return {
    url: options.url,
    etag: response.headers.get("etag"),
    items,
  };
}
