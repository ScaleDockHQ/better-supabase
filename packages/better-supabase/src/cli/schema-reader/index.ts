import type { ScanToken, SupportedVersion } from "@supabase/pg-parser";

import {
  PgParser,
  getSupportedVersions,
  isSupportedVersion,
  unwrapScanResult,
} from "@supabase/pg-parser";
import { createHash } from "node:crypto";

import type { CodeStatement } from "./code-tokens.ts";
import type { FileFacts, SchemaReadError } from "./facts.ts";
import type { RawStatement } from "./read.ts";
import type { SqlPart, SqlStatement, StatementSpan } from "./statements.ts";

import { codeStatementsFrom } from "./code-tokens.ts";
import { MODULE_FILE, factsFrom } from "./read.ts";
import { Source } from "./source.ts";
import {
  blankedFrom,
  partsFrom,
  rawStatementsFrom,
  statementSpansFrom,
  statementsFromSpans,
} from "./statements.ts";

export type * from "./facts.ts";

export type { SqlPart, SqlStatement } from "./statements.ts";

export type { CodeStatement, CodeToken } from "./code-tokens.ts";

export { indexOfWords, nameAt, wordsAt } from "./code-tokens.ts";

/** The Postgres grammar used when `db.major_version` is missing. */
const DEFAULT_VERSION: SupportedVersion = 17;

/**
 * Thrown when `db.major_version` names a Postgres major that
 * `@supabase/pg-parser` has no grammar for (for example Postgres 18 when only
 * 15, 16 and 17 ship). A missing version defaults to Postgres 17; an explicit
 * unsupported version never silently falls back to another grammar.
 */
export class UnsupportedPostgresVersionError extends Error {
  override readonly name = "UnsupportedPostgresVersionError";
  readonly major: number;
  readonly supported: readonly SupportedVersion[];

  constructor(major: number) {
    const supported = getSupportedVersions();

    super(
      `Postgres ${String(major)} is not supported by @supabase/pg-parser (supported majors: ${supported.join(", ")}).`,
    );
    this.major = major;
    this.supported = supported;
  }
}

const parsers = new Map<SupportedVersion, PgParser<SupportedVersion>>();

/**
 * The grammar the reader uses for `db.major_version`. A missing version uses
 * `DEFAULT_VERSION`; an explicit unsupported version throws
 * `UnsupportedPostgresVersionError`.
 */
export function grammarFor(major: number | undefined): SupportedVersion {
  if (major === undefined) {
    return DEFAULT_VERSION;
  }

  if (isSupportedVersion(major)) {
    return major;
  }

  throw new UnsupportedPostgresVersionError(major);
}

function parserFor(major: number | undefined): PgParser<SupportedVersion> {
  const version = grammarFor(major);

  const known = parsers.get(version);

  if (known !== undefined) {
    return known;
  }

  const created = new PgParser({ version });

  parsers.set(version, created);

  return created;
}

/** Where the reader keeps the facts of each text between runs (ADR 1308). */
export interface FactStore {
  readonly get: (key: string) => unknown;
  readonly set: (key: string, value: unknown) => void;
}

let store: FactStore | undefined;

/**
 * Points the reader at a store of facts by content hash, or at none. The CLI
 * installs one per run unless `--no-cache` is set; tests and library callers
 * read without one.
 *
 * @param next - The store, or `undefined` to read every text again.
 */
export function setFactStore(next: FactStore | undefined): void {
  store = next;
}

/** A text's stored facts and split: plain data, checked before use. */
interface StoredEntry {
  readonly facts: FileFacts;
  readonly split: TextSplit;
}

const PART_KINDS: readonly SqlPart["kind"][] = [
  "code",
  "comment",
  "dollar",
  "string",
];

/** The key of a text in the store: its grammar and the hash of its bytes. */
const storeKey = (text: string, options: { majorVersion?: number }): string =>
  `${String(grammarFor(options.majorVersion))}:${createHash("sha256").update(text).digest("base64url")}`;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const FACT_LISTS = [
  "tables",
  "alters",
  "drops",
  "enums",
  "views",
  "indexes",
  "policies",
  "triggers",
  "functions",
  "comments",
  "grants",
  "objects",
  "markers",
  "declared",
  "calls",
  "audits",
  "doBlocks",
  "doCreates",
  "inserts",
  "statements",
] as const;

/**
 * Whether a stored value has the lists and flags of `FileFacts`. The store's
 * salt holds the reader's code hash, so a value that passes is one this reader
 * wrote; the check catches a damaged file.
 */
function isFileFacts(value: unknown): value is FileFacts {
  return (
    isRecord(value) &&
    FACT_LISTS.every((key) => Array.isArray(value[key])) &&
    typeof value["module"] === "boolean" &&
    typeof value["outsideTransaction"] === "boolean"
  );
}

const isNumbers = (value: unknown): value is number[] =>
  Array.isArray(value) && value.every((item) => typeof item === "number");

/**
 * The parts of `text` from stored kind and length pairs, or `undefined` when
 * they do not join back to the text. Parts are stored that way because they
 * join back to the text.
 */
function partsFromStored(text: string, value: unknown): SqlPart[] | undefined {
  if (!Array.isArray(value)) {
    return undefined;
  }

  const read: SqlPart[] = [];
  let at = 0;

  for (const part of value) {
    const kind = isNumbers(part) ? PART_KINDS[part[0]!] : undefined;
    const length = isNumbers(part) ? part[1] : undefined;

    if (kind === undefined || length === undefined) {
      return undefined;
    }

    read.push({ kind, text: text.slice(at, at + length) });
    at += length;
  }

  return at === text.length ? read : undefined;
}

/**
 * A stored value read back into facts and a split, or `undefined` when it does
 * not have the shape this reader writes.
 */
function entryOf(text: string, value: unknown): StoredEntry | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  const { facts, spans, raw: lengths } = value;
  const parts = partsFromStored(text, value["parts"]);

  if (
    !isFileFacts(facts) ||
    !isNumbers(spans) ||
    spans.length % 3 !== 0 ||
    !isNumbers(lengths) ||
    parts === undefined
  ) {
    return undefined;
  }

  const read = [];

  for (let at = 0; at < spans.length; at += 3) {
    read.push({ start: spans[at]!, end: spans[at + 1]!, line: spans[at + 2]! });
  }

  return {
    facts,
    split: {
      statements: statementsFromSpans(parts, read),
      spans: read,
      raw: lengths,
      parts,
    },
  };
}

function storedEntry(
  text: string,
  options: { majorVersion?: number },
): StoredEntry | undefined {
  return store === undefined
    ? undefined
    : entryOf(text, store.get(storeKey(text, options)));
}

function storeEntry(
  text: string,
  options: { majorVersion?: number },
  facts: FileFacts,
  made: TextSplit,
): void {
  store?.set(storeKey(text, options), {
    facts,
    spans: made.spans.flatMap((span) => [span.start, span.end, span.line]),
    raw: made.raw,
    parts: made.parts.map((part) => [
      PART_KINDS.indexOf(part.kind),
      part.text.length,
    ]),
  });
}

/** Thrown when a file does not parse, so `gen` and doctor can name it. */
export class SchemaReadFailure extends Error {
  override readonly name = "SchemaReadFailure";
  readonly details: SchemaReadError;

  constructor(details: SchemaReadError) {
    super(
      `${details.path}:${details.line}:${details.column}: ${details.message} (Postgres ${details.major} grammar)`,
    );
    this.details = details;
  }
}

/** Facts read ahead of time, by file text, for code that cannot wait. */
const primed = new Map<string, FileFacts>();

/**
 * Empty facts for texts a lenient read rejected. Kept apart from `primed` so a
 * later read parses the text again and reports it with its own grammar.
 */
const unparsed = new Map<string, FileFacts>();

/** The reader for `path` in a `SchemaReadFailure`. */
const pathOf = (options: { path?: string }): string => options.path ?? "<sql>";

/** The first code point outside the Basic Multilingual Plane (two UTF-16 units). */
const ASTRAL = 65_536;

/**
 * The UTF-8 byte offset of a code point offset. pg-parser reports
 * `ParseError.position` in code points and every other offset in bytes
 * (supabase-community/pg-parser#43); `Source` counts bytes. Workaround: drop it
 * once pg-parser reports the error position in bytes like the rest.
 *
 * @param text - The parsed text.
 * @param codePoints - The 0-based code point offset.
 * @returns The 0-based byte offset.
 */
export function byteOffsetOfCodePoint(
  text: string,
  codePoints: number,
): number {
  let at = 0;
  let bytes = 0;

  for (let seen = 0; seen < codePoints && at < text.length; seen += 1) {
    const point = text.codePointAt(at)!;

    bytes += point < 0x80 ? 1 : point < 0x8_00 ? 2 : point < ASTRAL ? 3 : 4;
    at += point < ASTRAL ? 1 : 2;
  }

  return bytes;
}

/**
 * The failure for a text the parser rejected, at the line and column of the
 * error.
 */
function parseFailure(
  text: string,
  error: { readonly message: string; readonly position: number },
  options: { path?: string; majorVersion?: number },
): SchemaReadFailure {
  const source = new Source(text, []);
  const at = byteOffsetOfCodePoint(text, error.position);

  return new SchemaReadFailure({
    path: pathOf(options),
    message: error.message,
    line: source.lineAt(at),
    column: source.columnAt(at),
    major: grammarFor(options.majorVersion),
  });
}

/**
 * The failure for a text with a NUL byte. Postgres rejects it, and pg-parser
 * stops reading at it without an error, so the statements after it would be
 * lost without a word (supabase-community/pg-parser#52). Workaround: keep the
 * check until pg-parser rejects a NUL byte itself.
 */
function nulFailure(
  text: string,
  options: { path?: string; majorVersion?: number },
): SchemaReadFailure | undefined {
  const at = text.indexOf("\0");

  if (at === -1) {
    return undefined;
  }

  const source = new Source(text, []);
  const offset = Buffer.byteLength(text.slice(0, at));

  return new SchemaReadFailure({
    path: pathOf(options),
    message:
      "The text holds a NUL byte, which Postgres does not accept in SQL. Remove it.",
    line: source.lineAt(offset),
    column: source.columnAt(offset),
    major: grammarFor(options.majorVersion),
  });
}

/** The scanner's tokens of `text`, read now and not kept in the scan memo. */
const scannedNow = (
  text: string,
  options: { majorVersion?: number },
): Promise<readonly ScanToken[]> =>
  unwrapScanResult(parserFor(options.majorVersion).scan(text));

/**
 * Parses `text` and reads its facts from `source`, the text's scanned tokens.
 * Throws a `SchemaReadFailure` when the text does not parse.
 */
async function factsOfSource(
  text: string,
  source: Source,
  options: { path?: string; majorVersion?: number },
): Promise<FileFacts> {
  const parsed = await parserFor(options.majorVersion).parse(text);

  if (parsed.error !== undefined) {
    throw parseFailure(text, parsed.error, options);
  }

  // SAFETY: `stmts` is the parser's list of `{ stmt, stmt_location, stmt_len }`,
  // which is the shape of `RawStatement`.
  const statements: readonly RawStatement[] = parsed.tree.stmts ?? [];

  return factsFrom(source, statements);
}

/**
 * The facts of one SQL text. A text that does not parse throws a
 * `SchemaReadFailure` that names `path`.
 *
 * @param text - The SQL file contents.
 * @param options - The file path for errors and the Postgres major version.
 * @returns What the file declares.
 */
export async function getFileFacts(
  text: string,
  options: { path?: string; majorVersion?: number } = {},
): Promise<FileFacts> {
  grammarFor(options.majorVersion);

  const known = primed.get(text);

  if (known !== undefined) {
    return known;
  }

  const nul = nulFailure(text, options);

  if (nul !== undefined) {
    throw nul;
  }

  const stored = storedEntry(text, options);

  if (stored !== undefined) {
    primed.set(text, stored.facts);

    return stored.facts;
  }

  const source = new Source(text, await scannedNow(text, options));
  const facts = await factsOfSource(text, source, options);

  primed.set(text, facts);
  storeEntry(text, options, facts, splitOf(source));

  return facts;
}

/**
 * Reads every file once and keeps the result for `factsOf`.
 *
 * @param files - The files to read.
 * @param options - The Postgres major version.
 * @returns The facts of each file, in the order of `files`.
 */
export async function getSchemaFacts(
  files: readonly { readonly path: string; readonly text: string }[],
  options: { majorVersion?: number } = {},
): Promise<readonly FileFacts[]> {
  const read: FileFacts[] = [];

  // One file at a time, so only one parse tree is alive at once.
  for (const file of files) {
    read.push(await getFileFacts(file.text, { ...options, path: file.path }));
  }

  return read;
}

/**
 * Splits every file into statements and reads its facts, scanning each text
 * once for both. `getSchemaFacts` after `primeStatements` scans twice, and the
 * scan memo cannot hold a large project's texts.
 *
 * @param files - The files to read.
 * @param options - The Postgres major version; `lenient` keeps empty facts for
 *   a file that does not parse instead of throwing.
 * @returns The failures, one per file that did not parse, empty unless
 *   `lenient` is set.
 */
export async function primeFiles(
  files: readonly { readonly path: string; readonly text: string }[],
  options: { majorVersion?: number; lenient?: boolean } = {},
): Promise<readonly SchemaReadError[]> {
  grammarFor(options.majorVersion);

  const failures: SchemaReadError[] = [];

  // One file at a time, so only one parse tree and one token list are alive.
  for (const file of files) {
    const failure = await primeFile(file, options);

    if (failure === undefined) {
      continue;
    }

    if (options.lenient !== true) {
      throw failure;
    }

    failures.push(failure.details);
    unparsed.set(file.text, factsFrom(new Source(file.text, []), []));
  }

  return failures;
}

async function primeFile(
  file: { readonly path: string; readonly text: string },
  options: { majorVersion?: number },
): Promise<SchemaReadFailure | undefined> {
  grammarFor(options.majorVersion);

  const { text } = file;
  const reader = { ...options, path: file.path };

  if (primed.has(text) && split.has(text)) {
    return undefined;
  }

  if (primed.has(text)) {
    keepSplit(text, splitOf(new Source(text, await scannedNow(text, reader))));

    return undefined;
  }

  const nul = nulFailure(text, reader);

  if (nul !== undefined) {
    keepSplit(text, { statements: [], spans: [], raw: [], parts: [] });

    return nul;
  }

  const stored = storedEntry(text, reader);

  if (stored !== undefined) {
    primed.set(text, stored.facts);
    keepSplit(text, stored.split);

    return undefined;
  }

  const source = new Source(text, await scannedNow(text, reader));
  const made = splitOf(source);

  keepSplit(text, made);

  try {
    const facts = await factsOfSource(text, source, reader);

    primed.set(text, facts);
    storeEntry(text, reader, facts, made);
  } catch (error) {
    if (error instanceof SchemaReadFailure) {
      return error;
    }

    throw error;
  }

  return undefined;
}

/**
 * Like `readSchemaFacts`, but a file that does not parse keeps empty facts
 * instead of throwing, so a check that must still run (doctor) can go on.
 *
 * @param files - The files to read.
 * @param options - The Postgres major version.
 * @returns The failures, one per file that did not parse.
 */
export async function getSchemaFactsLeniently(
  files: readonly { readonly path: string; readonly text: string }[],
  options: { majorVersion?: number } = {},
): Promise<readonly SchemaReadError[]> {
  const failures: SchemaReadError[] = [];

  for (const file of files) {
    try {
      await getFileFacts(file.text, { ...options, path: file.path });
    } catch (error) {
      if (!(error instanceof SchemaReadFailure)) {
        throw error;
      }

      failures.push(error.details);
      unparsed.set(file.text, factsFrom(new Source(file.text, []), []));
    }
  }

  return failures;
}

/**
 * Whether the reader holds the facts of `text`, so reading them costs nothing.
 *
 * @param text - A SQL text.
 * @returns Whether `factsOf(text)` answers without a read.
 */
export const hasFacts = (text: string): boolean => primed.has(text);

/**
 * The facts of a text that `readSchemaFacts` read before.
 *
 * @param text - A file's contents.
 * @returns What the file declares.
 */
export function factsOf(text: string): FileFacts {
  const known = primed.get(text) ?? unparsed.get(text);

  if (known === undefined) {
    throw new Error(
      "The SQL reader has not read this text yet; await readSchemaFacts first.",
    );
  }

  return known;
}

const scans = new Map<
  SupportedVersion,
  Map<string, Promise<readonly ScanToken[]>>
>();

/**
 * The scanned characters `scans` keeps, oldest dropped first. A text is scanned
 * again by the readers that prime it, but a large project's every migration and
 * function body must not stay in memory.
 */
const SCANNED_CHARS_MAX = 2_000_000;
let scannedChars = 0;

/**
 * The tokens of a SQL text, comments included, with byte offsets. A codemod
 * rewrites names through them, so a string or a comment never matches.
 *
 * @param text - The SQL file contents.
 * @param options - The Postgres major version.
 * @returns The scanner's tokens.
 */
export async function scanSql(
  text: string,
  options: { majorVersion?: number } = {},
): Promise<readonly ScanToken[]> {
  const version = grammarFor(options.majorVersion);
  let byText = scans.get(version);

  if (byText === undefined) {
    byText = new Map();
    scans.set(version, byText);
  }

  let tokens = byText.get(text);

  if (tokens !== undefined) {
    return tokens;
  }

  tokens = unwrapScanResult(parserFor(version).scan(text));
  byText.set(text, tokens);
  scannedChars += text.length;

  for (const [grammar, kept] of scans) {
    for (const [oldest] of kept) {
      if (scannedChars <= SCANNED_CHARS_MAX || oldest === text) {
        break;
      }

      kept.delete(oldest);
      scannedChars -= oldest.length;
    }

    if (kept.size === 0) {
      scans.delete(grammar);
    }
  }

  return tokens;
}

/** One statement of a parsed file, with its byte range in the text. */
export interface ParsedStatement {
  /** `{ InsertStmt: {...} }`: one key that names the node type. */
  readonly stmt: unknown;
  readonly start: number;
  /** Zero means the statement runs to the end of the text. */
  readonly length: number;
}

/**
 * The parse tree of each statement, for a reader that checks a file's shape
 * instead of collecting facts (the declared rows). A text that does not parse
 * throws a `SchemaReadFailure` that names `path`.
 *
 * @param text - The SQL file contents.
 * @param options - The file path for errors and the Postgres major version.
 * @returns The statements in source order.
 */
export async function parseStatements(
  text: string,
  options: { path?: string; majorVersion?: number } = {},
): Promise<readonly ParsedStatement[]> {
  const nul = nulFailure(text, options);

  if (nul !== undefined) {
    throw nul;
  }

  const parsed = await parserFor(options.majorVersion).parse(text);

  if (parsed.error !== undefined) {
    throw parseFailure(text, parsed.error, options);
  }

  // SAFETY: `stmts` is the parser's list of `{ stmt, stmt_location, stmt_len }`.
  const statements = (parsed.tree.stmts ?? []) as readonly {
    readonly stmt: unknown;
    readonly stmt_location?: number;
    readonly stmt_len?: number;
  }[];

  return statements.map((statement) => ({
    stmt: statement.stmt,
    start: statement.stmt_location ?? 0,
    length: statement.stmt_len ?? 0,
  }));
}

/**
 * The statements of a text a reader needs, so a large file is scanned but not
 * parsed whole. `keep` sees each statement as written, with the comments before
 * it; a statement that sets `search_path` (names resolve against it) or holds
 * the module marker (`FileFacts.module`) is always kept. The facts of the
 * excerpt match the text's for every statement it keeps, so `keep` must accept
 * every statement whose facts the reader uses.
 *
 * The excerpt is kept in the fact store under the text's hash and `name`, so a
 * later run neither scans nor parses an unchanged file. A text the scanner
 * rejects or that holds a NUL byte is returned whole, so the read reports it.
 *
 * @param text - A SQL text.
 * @param name - Names `keep` in the store; change it when `keep` changes.
 * @param keep - Whether a statement is one the reader needs.
 * @param options - The Postgres major version.
 * @returns The kept statements, joined; empty when none is kept.
 */
export async function excerptOf(
  text: string,
  name: string,
  keep: (statement: string) => boolean,
  options: { majorVersion?: number } = {},
): Promise<string> {
  const key = `${name}:${storeKey(text, options)}`;
  const stored = store?.get(key);

  if (typeof stored === "string") {
    return stored;
  }

  if (text.includes("\0")) {
    return text;
  }

  let statements: readonly string[];

  try {
    statements = rawStatementsFrom(
      new Source(text, await scannedNow(text, options)),
    );
  } catch {
    return text;
  }

  const excerpt = statements
    .filter(
      (statement) =>
        keep(statement) ||
        SET_SEARCH_PATH.test(codeOf(statement)) ||
        MODULE_FILE.test(statement),
    )
    .join("");

  store?.set(key, excerpt);

  return excerpt;
}

/**
 * Space between two words of SQL: whitespace and comments. For the substring
 * tests of a statement's code (`codeOf`).
 */
export const GAP: string = String.raw`(?:\s|--[^\n]*(?:\n|$)|/\*[\s\S]*?\*/)+`;

const LEADING = new RegExp(`^${GAP}`);

/**
 * A raw statement without the comments and space before its first word, so a
 * test can match how the statement starts.
 *
 * @param statement - A statement as `rawStatementsOf` returns it.
 * @returns The statement from its first word on.
 */
export const codeOf = (statement: string): string =>
  statement.replace(LEADING, "");

/** A `set [local] search_path`, which names resolve against. */
const SET_SEARCH_PATH = new RegExp(
  `^set${GAP}(?:(?:local|session)${GAP})?search_path\\b`,
  "i",
);

/** Statements split ahead of time, by file text. */
const split = new Map<string, readonly SqlStatement[]>();

/** The length of each raw statement, so the text itself is not kept twice. */
const raw = new Map<string, readonly number[]>();
const parted = new Map<string, readonly SqlPart[]>();

/**
 * `withoutComments` results, made from `parted` on first use: most primed texts
 * are never asked, and each answer is a copy of the text.
 */
const blanked = new Map<string, string>();

/** What `primeStatements` keeps of a text for the synchronous readers. */
interface TextSplit {
  readonly statements: readonly SqlStatement[];
  /** Where the statements run, so the store keeps offsets and not copies. */
  readonly spans: readonly StatementSpan[];
  readonly raw: readonly number[];
  readonly parts: readonly SqlPart[];
}

function splitOf(source: Source): TextSplit {
  const parts = partsFrom(source);
  const spans = statementSpansFrom(source);

  return {
    statements: statementsFromSpans(parts, spans),
    spans,
    raw: rawStatementsFrom(source).map((statement) => statement.length),
    parts,
  };
}

function keepSplit(text: string, made: TextSplit): void {
  split.set(text, made.statements);
  raw.set(text, made.raw);
  parted.set(text, made.parts);
}

/**
 * Splits every text into statements with the scanner, so `statementsOf` can
 * answer synchronously. The scanner needs no valid grammar, so a text that does
 * not parse still splits.
 *
 * @param texts - The SQL texts to split.
 * @param options - The Postgres major version.
 */
export async function primeStatements(
  texts: readonly string[],
  options: { majorVersion?: number } = {},
): Promise<void> {
  grammarFor(options.majorVersion);

  for (const text of texts) {
    if (split.has(text)) {
      continue;
    }

    if (text.includes("\0")) {
      keepSplit(text, { statements: [], spans: [], raw: [], parts: [] });
      continue;
    }

    keepSplit(text, splitOf(new Source(text, await scanSql(text, options))));
  }
}

/**
 * The statements of a text that `primeStatements` split before.
 *
 * @param text - A SQL text.
 * @returns Its statements, comments dropped, with the line each starts on.
 */
export function statementsOf(text: string): readonly SqlStatement[] {
  const known = split.get(text);

  if (known === undefined) {
    throw new Error(
      "The SQL reader has not split this text yet; await primeStatements first.",
    );
  }

  return known;
}

/**
 * A text cut into code, string literals, dollar-quoted bodies and comments.
 *
 * @param text - A SQL text that `primeStatements` scanned before.
 * @returns The parts in source order; they join back to the text.
 */
export function partsOf(text: string): readonly SqlPart[] {
  const known = parted.get(text);

  if (known === undefined) {
    throw new Error(
      "The SQL reader has not scanned this text yet; await primeStatements first.",
    );
  }

  return known;
}

const coded = new Map<string, readonly CodeStatement[]>();

/**
 * Reads every text into code tokens, bodies included, so `codeStatementsOf` can
 * answer synchronously. A text the scanner rejects keeps no statements.
 *
 * @param texts - The SQL texts to read.
 * @param options - The Postgres major version.
 */
export async function primeCodeStatements(
  texts: readonly string[],
  options: { majorVersion?: number } = {},
): Promise<void> {
  grammarFor(options.majorVersion);

  for (const text of texts) {
    if (!coded.has(text)) {
      coded.set(text, await getCodeStatements(text, options));
    }
  }
}

/**
 * The code statements of a text, like `codeStatementsOf`, read now and not kept
 * unless `primeCodeStatements` read it before, for a reader that goes through
 * many texts once.
 *
 * @param text - A SQL text.
 * @param options - The Postgres major version.
 * @returns Its statements, or none when the scanner rejects the text.
 */
export async function getCodeStatements(
  text: string,
  options: { majorVersion?: number } = {},
): Promise<readonly CodeStatement[]> {
  grammarFor(options.majorVersion);

  const known = coded.get(text);

  if (known !== undefined) {
    return known;
  }

  try {
    return await codeStatementsFrom(text, (body) => scanSql(body, options));
  } catch {
    return [];
  }
}

/**
 * The statements of a text that `primeCodeStatements` read before, as code
 * tokens: no comments, string literals as one token and dollar-quoted bodies
 * read in place one depth deeper.
 *
 * @param text - A SQL text.
 * @returns Its statements.
 */
export function codeStatementsOf(text: string): readonly CodeStatement[] {
  const known = coded.get(text);

  if (known === undefined) {
    throw new Error(
      "The SQL reader has not tokenized this text yet; await primeCodeStatements first.",
    );
  }

  return known;
}

/**
 * The statements of a text as written, each with its comments and closing
 * semicolon, for a writer that moves statements between files.
 *
 * @param text - A SQL text that `primeStatements` scanned before.
 * @returns The statements in source order.
 */
export function rawStatementsOf(text: string): readonly string[] {
  const lengths = raw.get(text);

  if (lengths === undefined) {
    throw new Error(
      "The SQL reader has not scanned this text yet; await primeStatements first.",
    );
  }

  let start = 0;

  return lengths.map((length) => {
    start += length;

    return text.slice(start - length, start);
  });
}

/**
 * A text without its comments, for a reader that matches on the code only.
 * Strings, quoted names and dollar quotes keep their comment-like text.
 *
 * @param text - A SQL text that `primeStatements` scanned before.
 * @returns The text without comments, line comments gone and block comments one
 *   space that keeps their newlines, so line numbers hold.
 */
export function withoutComments(text: string): string {
  const known = blanked.get(text);

  if (known !== undefined) {
    return known;
  }

  const made = blankedFrom(partsOf(text));

  blanked.set(text, made);

  return made;
}

/** A statement as whitespace-collapsed text without its closing semicolon. */
const collapsed = (statement: string): string =>
  statement.replaceAll(/\s+/g, " ").trim().replace(/\s*;$/, "");

/**
 * The canonical text of a SQL text: the parser's deparse of its tree, so
 * whitespace, comments, keyword case and identifier quoting that mean the same
 * thing compare equal.
 *
 * Compare or hash the result; never run it or show it. pg-parser 0.1.7 deparses
 * some statements to SQL that does not parse or that means something else (an
 * unquoted reserved parameter name, a dropped column of a multi-column `set`),
 * so the text is only good as a key.
 *
 * @param text - The SQL text.
 * @param options - The Postgres major version.
 * @returns The deparsed text (empty for a text with no statement), or
 *   `undefined` when the text does not parse or holds a NUL byte.
 */
export async function canonicalSql(
  text: string,
  options: { majorVersion?: number } = {},
): Promise<string | undefined> {
  grammarFor(options.majorVersion);

  if (text.includes("\0")) {
    return undefined;
  }

  const parser = parserFor(options.majorVersion);
  const parsed = await parser.parse(text);

  if (parsed.error !== undefined) {
    return undefined;
  }

  if ((parsed.tree.stmts ?? []).length === 0) {
    return "";
  }

  const deparsed = await parser.deparse(parsed.tree);

  return deparsed.error === undefined ? deparsed.sql : undefined;
}

/** A parse tree as JSON without its source positions, for comparing two trees. */
const treeKey = (tree: unknown): string =>
  JSON.stringify(tree, (key, value: unknown) =>
    key === "location" || key === "stmt_location" || key === "stmt_len"
      ? undefined
      : value,
  );

/**
 * The canonical text of a statement when the deparse reads back to the same
 * tree, and `undefined` otherwise: a deparse that does not parse, or parses to
 * a different statement, must not make two statements compare equal.
 */
async function checkedCanonicalSql(
  text: string,
  options: { majorVersion?: number },
): Promise<string | undefined> {
  const canonical = await canonicalSql(text, options);

  if (canonical === undefined || canonical === "") {
    return canonical;
  }

  const parser = parserFor(options.majorVersion);

  const [before, after] = await Promise.all([
    parser.parse(text),
    parser.parse(canonical),
  ]);

  return after.error === undefined &&
    before.error === undefined &&
    treeKey(after.tree) === treeKey(before.tree)
    ? canonical
    : undefined;
}

/**
 * The key two statements are compared by: their canonical text when it reads
 * back to the same tree, or else their whitespace-collapsed text.
 *
 * @param statement - One statement.
 * @param options - The Postgres major version.
 * @returns The comparison key.
 */
export async function canonicalKey(
  statement: string,
  options: { majorVersion?: number } = {},
): Promise<string> {
  return (
    (await checkedCanonicalSql(statement, options)) ?? collapsed(statement)
  );
}

/**
 * Runs `run`, then forgets the texts it read first: their facts, statements and
 * parts. A caller that reads many texts it never needs again (each trial render
 * of the BS427 probe) keeps memory flat this way. Only for a caller that does
 * all its synchronous reads of those texts inside `run`, with no other reader
 * running meanwhile: a text read before `run` stays, since these stores only
 * grow and keep their keys in insertion order.
 */
export async function forgettingNewTexts<T>(run: () => Promise<T>): Promise<T> {
  const stores = [primed, unparsed, split, raw, parted, blanked, coded];
  const sizes = stores.map((store) => store.size);

  try {
    return await run();
  } finally {
    for (const [index, store] of stores.entries()) {
      const kept = sizes[index] ?? 0;
      const added = [...store.keys()].slice(kept);

      for (const text of added) {
        store.delete(text);
      }
    }
  }
}
