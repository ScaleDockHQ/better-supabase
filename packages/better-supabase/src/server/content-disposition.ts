/** Options for `contentDisposition`. */
export interface ContentDispositionOptions {
  /**
   * Shows the file in the browser (`inline`) instead of saving it
   * (`attachment`, the default). Serve only types a browser can't run as a
   * page, and send `X-Content-Type-Options: nosniff` with them.
   */
  readonly inline?: boolean;
}

/**
 * Characters RFC 8187 `attr-char` allows unencoded beyond what
 * `encodeURIComponent` keeps.
 */
const ENCODE_TOO = /['()*]/g;

/**
 * A `Content-Disposition` value (RFC 6266) that names the file `name`: a quoted
 * ASCII `filename` for old clients, with every other character as `_`, and a
 * UTF-8 `filename*` (RFC 8187) that keeps the real name. Line breaks and other
 * control characters never reach the header, and an unpaired surrogate becomes
 * U+FFFD.
 */
export function contentDisposition(
  name: string,
  options: ContentDispositionOptions = {},
): string {
  const safe = Array.from(name.toWellFormed(), (char) => {
    const code = char.codePointAt(0) ?? 0;

    return code < 0x20 || code === 0x7f ? " " : char;
  }).join("");

  const ascii = safe.replaceAll(/[^\u0020-\u007E]|["\\]/g, "_");

  const encoded = encodeURIComponent(safe).replaceAll(
    ENCODE_TOO,
    (char) => `%${(char.codePointAt(0) ?? 0).toString(16).toUpperCase()}`,
  );

  return `${options.inline === true ? "inline" : "attachment"}; filename="${ascii}"; filename*=UTF-8''${encoded}`;
}
