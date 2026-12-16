import * as fc from "fast-check";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import type {
  DoctorContext,
  Finding,
  TextFile,
} from "../../../src/cli/doctor/rules.ts";

import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import {
  canonicalSql,
  parseStatements,
} from "../../../src/cli/schema-reader/index.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { assertAsyncProperty } from "../../fixtures/property.ts";

/*
 * Metamorphic tests of the doctor's SQL readers: a change to how a file is
 * written that leaves what it does unchanged must leave the findings
 * unchanged. Each case is a small project under fixtures/metamorphic; the
 * findings of every rule are compared as code, target and object, with the
 * lines in targets mapped back to the statement they came from.
 */

const FIXTURES = fileURLToPath(new URL("fixtures/", import.meta.url));

/** Older fixtures of single rules, read as files of a project too. */
const EXTRA_FILES: Readonly<Record<string, Record<string, string>>> = {
  bs243: {
    "supabase/migrations/20260101000000_cost.sql": "bs243/migration.sql",
  },
  bs735: { "supabase/schemas/billing.sql": "bs735/billing.sql" },
};

function filesUnder(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);

    return statSync(path).isDirectory() ? filesUnder(path) : [path];
  });
}

/**
 * The files of each case, schema files first and migrations newest first, the
 * order the doctor reads them in.
 */
function corpus(): readonly (readonly [string, readonly TextFile[]])[] {
  const root = join(FIXTURES, "metamorphic");

  const cases = readdirSync(root).map((name): [string, TextFile[]] => [
    name,
    filesUnder(join(root, name)).map((path) => ({
      path: relative(join(root, name), path),
      text: readFileSync(path, "utf-8"),
    })),
  ]);

  const extra = Object.entries(EXTRA_FILES).map(
    ([name, files]): [string, TextFile[]] => [
      name,
      Object.entries(files).map(([path, fixture]) => ({
        path,
        text: readFileSync(join(FIXTURES, fixture), "utf-8"),
      })),
    ],
  );

  const migration = (file: TextFile): boolean =>
    file.path.startsWith("supabase/migrations/");

  return [...cases, ...extra].map(([name, files]) => [
    name,
    [
      ...files.filter((file) => !migration(file)).toSorted(byPath),
      ...files.filter(migration).toSorted(byPath).toReversed(),
    ],
  ]);
}

const byPath = (a: TextFile, b: TextFile): number =>
  a.path < b.path ? -1 : a.path > b.path ? 1 : 0;

const CASES = corpus();

const CONFIG = resolveConfig(
  // Every migration of a case is one that hasn't run.
  { tooling: { doctor: { migrationSafety: { since: "0" } } } },
  "/project",
);

const SNAPSHOT = fromCatalog({
  schemas: ["public"],
  tables: [],
  enums: [],
  functions: [],
  buckets: [],
  realtime: [],
});

const context = (files: readonly TextFile[]): DoctorContext => ({
  config: CONFIG,
  snapshot: SNAPSHOT,
  configToml: undefined,
  envFiles: [],
  gitignore: "",
  sources: [],
  sqlFiles: files,
});

/** One statement of a file, without the comments before it. */
interface Piece {
  /** The comments and blank lines before the statement. */
  readonly lead: string;
  /** The statement without its semicolon. */
  readonly code: string;
  /** The line the statement starts on in the original file. */
  readonly line: number;
  /** The words the statement names, for telling which statements commute. */
  readonly names: ReadonlySet<string>;
  /** A statement whose effect depends on its place: `set`, `do`, `select`. */
  readonly barrier: boolean;
  /** The parse tree's node type, such as `IndexStmt`. */
  readonly kind: string;
}

interface Split {
  readonly pieces: readonly Piece[];
  /** The text after the last statement. */
  readonly tail: string;
}

const LEAD = /^(?:\s|--[^\n]*(?:\n|$)|\/\*[\s\S]*?\*\/)*/u;

const lineAt = (text: string, index: number): number =>
  text.slice(0, index).split("\n").length;

/** Statements that must keep their place among all others. */
const BARRIERS = new Set([
  "VariableSetStmt",
  "TransactionStmt",
  "DoStmt",
  "SelectStmt",
  "LockStmt",
  "VacuumStmt",
]);

/** The parse tree's own enum values, such as `OBJECT_TABLE`, name nothing. */
const ENUM_VALUE = /^[A-Z][A-Z0-9_]+$/u;

/** Whether a `DefElem` node is the body of a function or `do` block. */
const isBody = (node: unknown): boolean =>
  typeof node === "object" &&
  node !== null &&
  "defname" in node &&
  node.defname === "as";

/**
 * The words a statement names: every string of its parse tree, bodies split
 * into words, without type names and without the schema of a qualified name.
 * Two statements that share none commute.
 */
function namesOf(code: string, tree: unknown): Set<string> {
  // `public.notes`, `n.id`: the part before the dot qualifies, it names
  // nothing that another statement must see first.
  const qualifiers = new Set(
    [...code.matchAll(/("?)([\w$]+)\1\s*\./gu)].map((match) =>
      match[2]!.toLowerCase(),
    ),
  );

  const names = new Set<string>();

  const walk = (node: unknown, key: string): void => {
    // Types, schemas and roles: two statements that share only these
    // commute. So do the options of a function, apart from its body.
    if (
      key === "typeName" ||
      key === "schemaname" ||
      key === "rolename" ||
      (key === "DefElem" && !isBody(node))
    ) {
      return;
    }

    if (typeof node === "string") {
      if (!ENUM_VALUE.test(node)) {
        for (const word of node.match(/[a-z_][\w$]*/giu) ?? []) {
          names.add(word.toLowerCase());
        }
      }
    } else if (Array.isArray(node)) {
      for (const item of node) {
        walk(item, key);
      }
    } else if (typeof node === "object" && node !== null) {
      for (const [field, value] of Object.entries(node)) {
        walk(value, field);
      }
    }
  };

  walk(tree, "");

  return new Set([...names].filter((name) => !qualifiers.has(name)));
}

async function split(text: string): Promise<Split> {
  const statements = await parseStatements(text);
  const pieces: Piece[] = [];
  let at = 0;

  for (const statement of statements) {
    const end =
      statement.length === 0 ? text.length : statement.start + statement.length;

    const raw = text.slice(statement.start, end);
    const lead = LEAD.exec(raw)?.[0] ?? "";
    const code = raw.slice(lead.length).trimEnd();
    const kind = Object.keys(statement.stmt ?? {})[0] ?? "";

    pieces.push({
      lead: text.slice(at, statement.start) + lead,
      code,
      line: lineAt(text, statement.start + lead.length),
      names: namesOf(code, statement.stmt),
      barrier: BARRIERS.has(kind),
      kind,
    });

    // Past the semicolon.
    at = text.indexOf(";", end) === end ? end + 1 : end;
  }

  return { pieces, tail: text.slice(at) };
}

/** A rewritten file and where each of its statements started before. */
interface Variant {
  readonly file: TextFile;
  /** The statement starts of the new text, sorted, with their old lines. */
  readonly starts: readonly (readonly [number, number])[];
}

function emit(
  file: TextFile,
  parts: Split,
  order: readonly number[],
  render: (piece: Piece) => string,
): Variant {
  let text = "";
  const starts: [number, number][] = [];

  for (const [position, index] of order.entries()) {
    const piece = parts.pieces[index]!;

    // The file's header comments stay first, whatever moves.
    const lead =
      position === 0
        ? (parts.pieces[0]?.lead ?? "")
        : index === 0
          ? "\n"
          : piece.lead;

    text += lead;
    starts.push([lineAt(text, text.length), piece.line]);
    text += `${render(piece)};`;
  }

  return {
    file: { path: file.path, text: text + parts.tail },
    starts: starts.toSorted((a, b) => a[0] - b[0]),
  };
}

/** A line of the new text as the line it held in the original file. */
function oldLine(variant: Variant, line: number): number {
  let found: readonly [number, number] | undefined;

  for (const start of variant.starts) {
    if (start[0] <= line) {
      found = start;
    }
  }

  return found === undefined ? line : found[1] + (line - found[0]);
}

/** A finding as code, target and object, with lines as in the original. */
function keyOf(
  finding: Finding,
  variants: ReadonlyMap<string, Variant>,
): string {
  const target = (finding.target ?? "").replaceAll(
    /([\w./-]+\.sql):(\d+)/gu,
    (whole, path: string, line: string) => {
      const variant = variants.get(path);

      return variant === undefined
        ? whole
        : `${path}:${String(oldLine(variant, Number(line)))}`;
    },
  );

  return [finding.code, target, JSON.stringify(finding.object ?? null)].join(
    " ",
  );
}

async function findingsOf(
  files: readonly TextFile[],
  variants: ReadonlyMap<string, Variant> = new Map(),
): Promise<string[]> {
  const findings = await runRules(context(files), RULES);

  return [
    ...new Set(findings.map((finding) => keyOf(finding, variants))),
  ].toSorted();
}

/** Every file of a case rewritten by `rewrite`, and the findings on them. */
async function findingsAfter(
  files: readonly TextFile[],
  rewrite: (file: TextFile, parts: Split) => Variant | Promise<Variant>,
): Promise<string[]> {
  const variants = new Map<string, Variant>();

  for (const file of files) {
    variants.set(file.path, await rewrite(file, await split(file.text)));
  }

  return findingsOf(
    files.map((file) => variants.get(file.path)!.file),
    variants,
  );
}

const inOrder = (parts: Split): number[] =>
  parts.pieces.map((_, index) => index);

/**
 * An order of the statements that keeps every pair that doesn't commute: two
 * that share a name, or a barrier and any other. `priority` picks among the
 * statements whose predecessors are placed.
 */
function reordered(parts: Split, priority: readonly number[]): number[] {
  const { pieces } = parts;

  const before = pieces.map((piece, index) =>
    pieces
      .slice(0, index)
      .flatMap((other, earlier) =>
        piece.barrier ||
        other.barrier ||
        [...piece.names].some((name) => other.names.has(name))
          ? [earlier]
          : [],
      ),
  );

  const placed = new Set<number>();
  const order: number[] = [];

  while (order.length < pieces.length) {
    const ready = pieces
      .map((_, index) => index)
      .filter(
        (index) =>
          !placed.has(index) &&
          before[index]!.every((earlier) => placed.has(earlier)),
      );

    const next = ready.reduce((best, index) =>
      (priority[index] ?? 0) < (priority[best] ?? 0) ? index : best,
    );

    placed.add(next);
    order.push(next);
  }

  return order;
}

/**
 * The statements wrapped in a `do` block: a drop, which BS125 reads inside one
 * (4f5adbc468) and the audit checks read through `doBlockDrops`.
 */
const SEEN_THROUGH_DO = new Set(["DropStmt"]);

/** Why a code may change when a drop moves into a `do` block. */
const NOT_THROUGH_DO: Readonly<Record<string, string>> = {
  // ADR 0050: the lock checks match top-level statements and can miss a
  // statement in a do block. A drop in one is rare in a migration.
  BS233: "migration safety reads top-level statements only (ADR 0050)",
  BS234: "migration safety reads top-level statements only (ADR 0050)",
  BS235: "migration safety reads top-level statements only (ADR 0050)",
  // `coverage` in ownership.ts: a do block can create or rename an object by
  // name, so a history that has one reports nothing.
  BS376: "a migration history with a do block reports no coverage",
  BS377: "a migration history with a do block reports no coverage",
};

const wrapped = (piece: Piece): string =>
  SEEN_THROUGH_DO.has(piece.kind)
    ? `do $bsb_do$ begin ${piece.code}; end $bsb_do$`
    : piece.code;

const withoutDoCodes = (keys: readonly string[]): string[] =>
  keys.filter((key) => !Object.hasOwn(NOT_THROUGH_DO, key.split(" ")[0]!));

describe("doctor findings under rewrites that keep what the SQL does", () => {
  it("reads a corpus written in ASCII, so parser offsets are string offsets", () => {
    for (const [, files] of CASES) {
      for (const file of files) {
        expect({
          path: file.path,
          ascii: !/[^\t\n -~]/u.test(file.text),
        }).toEqual({ path: file.path, ascii: true });
      }
    }
  });

  it.each(CASES)(
    "%s: the same findings after a parse and deparse",
    async (_name, files) => {
      const before = await findingsOf(files);

      const after = await findingsAfter(files, async (file, parts) => {
        const deparsed = new Map<Piece, string>();

        for (const piece of parts.pieces) {
          deparsed.set(piece, (await canonicalSql(piece.code)) ?? piece.code);
        }

        return emit(file, parts, inOrder(parts), (piece) =>
          deparsed.get(piece)!,
        );
      });

      expect(after).toEqual(before);
    },
  );

  it.each(CASES)(
    "%s: the same findings with independent statements reordered",
    async (_name, files) => {
      const before = await findingsOf(files);

      const longest = Math.max(
        ...(await Promise.all(
          files.map(async (file) => (await split(file.text)).pieces.length),
        )),
      );

      await assertAsyncProperty(
        fc.asyncProperty(
          fc.array(fc.nat(), { minLength: longest, maxLength: longest }),
          async (priority) => {
            const after = await findingsAfter(files, (file, parts) =>
              emit(
                file,
                parts,
                reordered(parts, priority),
                (piece) => piece.code,
              ),
            );

            expect(after).toEqual(before);
          },
        ),
        { numRuns: 20 },
      );
    },
  );

  it.each(CASES)(
    "%s: the same findings with drops wrapped in a do block",
    async (_name, files) => {
      const before = withoutDoCodes(await findingsOf(files));

      const after = await findingsAfter(files, (file, parts) =>
        emit(file, parts, inOrder(parts), wrapped),
      );

      expect(withoutDoCodes(after)).toEqual(before);
    },
  );
});
