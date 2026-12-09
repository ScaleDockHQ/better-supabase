import { createHash } from "node:crypto";

const sha256 = (text: string): string =>
  createHash("sha256").update(text).digest("hex");

const SOURCE_HASH_LINE = /^\/\/ @bsb-hash sha256:([0-9a-f]{64})\n/m;

/**
 * The code after a source file's hash line, without what a formatter changes
 * (whitespace, commas, semicolons, quotes, parentheses and the `*` of
 * comments), so formatting the file is not an edit.
 */
function sourceBody(contents: string): string {
  const match = SOURCE_HASH_LINE.exec(contents);

  const body =
    match === null ? contents : contents.slice(match.index + match[0].length);

  return body.replaceAll(/[\s,;'"`()*]/g, "");
}

/**
 * `contents` (a TypeScript file whose first line is its header) with a hash
 * line after the header, `// @bsb-hash sha256:<hex>`, over the code below it.
 */
export function withSourceHash(contents: string): string {
  if (SOURCE_HASH_LINE.test(contents)) {
    return contents;
  }

  const newline = contents.indexOf("\n");
  const head = newline === -1 ? contents : contents.slice(0, newline);
  const rest = newline === -1 ? "" : contents.slice(newline + 1);
  const line = `// @bsb-hash sha256:${sha256(sourceBody(rest))}`;

  return `${head}\n${line}\n${rest}`;
}

/**
 * Whether a source file's hash line matches its code, ignoring formatting.
 * `missing` is a file with no hash line, `edited` one whose code changed.
 */
export function sourceFileState(
  contents: string,
): "clean" | "missing" | "edited" {
  const match = SOURCE_HASH_LINE.exec(contents);

  if (match === null) {
    return "missing";
  }

  return match[1] === sha256(sourceBody(contents)) ? "clean" : "edited";
}

/** Whether two source files hold the same code, ignoring formatting. */
export const sameSource = (current: string, expected: string): boolean =>
  sourceBody(current) === sourceBody(expected);
