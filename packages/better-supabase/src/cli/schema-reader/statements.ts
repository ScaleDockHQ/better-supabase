import type { ScanToken } from "@supabase/pg-parser";

import type { Source } from "./source.ts";

import { scanWord, statementEnds } from "./statement-ends.ts";

/** One SQL statement and the line (1-based) it starts on. */
export interface SqlStatement {
  /** The statement without its comments and the closing semicolon. */
  readonly text: string;
  readonly line: number;
}

/** Where a statement runs in its text, in string (UTF-16) offsets. */
export interface StatementSpan {
  readonly start: number;
  readonly end: number;
  /** The line (1-based) the statement starts on. */
  readonly line: number;
}

/** The scanner tokens of `source` that end a statement (see `statementEnds`). */
function endsOf(source: Source): ReadonlySet<number> {
  return statementEnds(source.tokens.map(scanWord));
}

/**
 * Where the statements of a scanned text run, split at the semicolons the
 * scanner reports outside quotes, dollar quotes and comments, and outside
 * parentheses and `begin atomic` bodies. Each span runs from the first token to
 * the end of the last, so it leaves out the semicolon and the comments around.
 *
 * @param source - The scanned text.
 * @returns The spans in source order, empty statements left out.
 */
export function statementSpansFrom(source: Source): StatementSpan[] {
  const spans: StatementSpan[] = [];
  let first: ScanToken | undefined;
  let last: ScanToken | undefined;
  const ends = endsOf(source);

  const close = (): void => {
    if (first !== undefined && last !== undefined) {
      spans.push({
        start: source.charOffset(first.start),
        end: source.charOffset(last.end),
        line: source.lineAt(first.start),
      });
    }

    first = undefined;
    last = undefined;
  };

  for (const [at, token] of source.tokens.entries()) {
    if (ends.has(at)) {
      close();
      continue;
    }

    first ??= token;
    last = token;
  }

  close();

  return spans;
}

/**
 * The statements at `spans`, read from the parts of their text: a line comment
 * is dropped and a block comment turned into one space plus its newlines, so
 * each reads like the source without notes.
 *
 * @param parts - The text's parts (`partsFrom`).
 * @param spans - Where its statements run (`statementSpansFrom`).
 * @returns The statements in source order.
 */
export function statementsFromSpans(
  parts: readonly SqlPart[],
  spans: readonly StatementSpan[],
): SqlStatement[] {
  const statements: SqlStatement[] = [];
  let index = 0;
  let partStart = 0;

  for (const span of spans) {
    while (
      index < parts.length &&
      partStart + parts[index]!.text.length <= span.start
    ) {
      partStart += parts[index]!.text.length;
      index += 1;
    }

    let text = "";
    let at = index;
    let atStart = partStart;

    while (at < parts.length && atStart < span.end) {
      const part = parts[at]!;
      const from = Math.max(span.start, atStart) - atStart;
      const to = Math.min(span.end, atStart + part.text.length) - atStart;

      text +=
        part.kind === "comment"
          ? blankedFrom([part])
          : part.text.slice(from, to);
      atStart += part.text.length;
      at += 1;
    }

    statements.push({ text: text.trim(), line: span.line });
  }

  return statements;
}

/**
 * The statements of a scanned text as written: each runs from the end of the
 * previous semicolon through its own, so comments and the semicolon stay. A
 * tail with only comments is kept as a last entry.
 *
 * @param source - The scanned text.
 * @returns The raw statements in source order.
 */
export function rawStatementsFrom(source: Source): string[] {
  const found: string[] = [];
  let start = 0;
  const ends = endsOf(source);

  for (const [at, token] of source.tokens.entries()) {
    if (ends.has(at)) {
      found.push(source.slice(start, token.end));
      start = token.end;
    }
  }

  const tail = source.slice(start, source.bytes.length);

  if (tail.trim() !== "") {
    found.push(tail);
  }

  return found;
}

/**
 * The text with each line comment dropped (its newline stays) and each block
 * comment turned into one space plus its newlines, strings, quoted names and
 * dollar quotes untouched.
 *
 * @param parts - The text's parts (`partsFrom`).
 * @returns The text without comments.
 */
export function blankedFrom(parts: readonly SqlPart[]): string {
  return parts
    .map((part) => {
      if (part.kind !== "comment") {
        return part.text;
      }

      return part.text.startsWith("/*")
        ? ` ${"\n".repeat(part.text.split("\n").length - 1)}`
        : "";
    })
    .join("");
}

/**
 * A run of a SQL text: code, a string literal, a dollar-quoted body or a
 * comment.
 */
export interface SqlPart {
  readonly kind: "code" | "comment" | "dollar" | "string";
  readonly text: string;
}

/**
 * The text cut at its string literals, dollar quotes and comments, in order, so
 * a rewrite can touch the code and leave the rest as written. The parts join
 * back to the source.
 *
 * @param source - The scanned text.
 * @returns The parts, adjacent code merged.
 */
export function partsFrom(source: Source): readonly SqlPart[] {
  const marks = [
    ...source.tokens.flatMap((token) =>
      token.kind.endsWith("SCONST") ||
      token.kind === "BCONST" ||
      token.kind === "XCONST"
        ? [
            {
              token,
              dollar: source.slice(token.start, token.start + 1) === "$",
            },
          ]
        : [],
    ),
    ...source.comments.map((token) => ({ token, dollar: false })),
  ].toSorted((a, b) => a.token.start - b.token.start);

  const parts: SqlPart[] = [];
  let at = 0;

  const code = (end: number): void => {
    if (end > at) {
      parts.push({ kind: "code", text: source.slice(at, end) });
    }
  };

  for (const { token, dollar } of marks) {
    code(token.start);

    const comment = token.kind === "SQL_COMMENT" || token.kind === "C_COMMENT";

    parts.push({
      kind: comment ? "comment" : dollar ? "dollar" : "string",
      text: source.slice(token.start, token.end),
    });
    at = token.end;
  }

  code(source.bytes.length);

  return parts;
}
