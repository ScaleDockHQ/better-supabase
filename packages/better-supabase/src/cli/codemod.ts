/**
 * The codemods behind `better-supabase codemod`. Each one adopts a block or a
 * newer API in an app, whatever release the app started on: a source rewrite
 * that reports what to change, or a project rewrite of the SQL and config.
 */

import type { ResolvedConfig } from "../config/index.ts";
import type { PlannedFile } from "./core/files.ts";
import type { ProjectSymbols } from "./typescript-symbols/index.ts";

import { adoptNamesCodemod } from "./codemod-adopt-names.ts";
import { auditStatementCodemod } from "./codemod-audit-statement.ts";
import { reportExpireTags } from "./codemod-expire-tags.ts";
import { reportReadMany } from "./codemod-read-many.ts";
import { lineColumn, parseSource } from "./config-document/parse.ts";

/** What a project-level codemod reads. */
export interface CodemodProject {
  readonly config: ResolvedConfig;
  /** The project's own `.sql` files under `supabase/`, as absolute paths. */
  readonly sql: readonly { readonly path: string; readonly text: string }[];
  /** The config file, when one was found, and its text. */
  readonly configFile?: string;
  readonly configText?: string;
  /**
   * The optional TypeScript 7.1 tier, or why it is off. A codemod that edits a
   * config value another file declares follows it with the tier and otherwise
   * reports.
   */
  readonly symbols?: ProjectSymbols;
  /** `adopt-names`: the table to rename, as `<block>.<table>`. */
  readonly table?: string;
  /** `audit-statement`: the tables to rewrite, as `schema.table`. */
  readonly tables?: readonly string[];
}

export interface Codemod {
  readonly name: string;
  readonly description: string;
  /** A rewrite of every source file. */
  readonly source?: (
    text: string,
    path: string,
  ) => { readonly text: string; readonly review: readonly ReviewLine[] };
  /** Files to write from the project as a whole: SQL, the config. */
  readonly project?: (
    project: CodemodProject,
  ) => Promise<{
    readonly files: readonly PlannedFile[];
    readonly review: readonly { readonly message: string }[];
  }>;
}

export interface ReviewLine {
  readonly line: number;
  readonly message: string;
}

export const CODEMODS: Readonly<Record<string, Codemod>> = {
  "adopt-names": adoptNamesCodemod(),
  "expire-tags": {
    name: "expire-tags",
    description:
      "List updateTag and revalidateTag calls that bsb.expireTags replaces",
    source: reportExpireTags,
  },
  "read-many": {
    name: "read-many",
    description: "List Promise.all groups of reads that db.$many can load",
    source: reportReadMany,
  },
  "audit-statement": {
    name: "audit-statement",
    description:
      "Rewrite a table's row audit trigger as static statement triggers",
    project: auditStatementCodemod,
  },
};

export interface CodemodResult {
  readonly text: string;
  /** 1-based lines that need a manual change, with the reason. */
  readonly review: readonly ReviewLine[];
}

/** Applies one codemod to a source file. */
export function applyCodemod(
  codemod: Codemod,
  source: string,
  path: string = "",
): CodemodResult {
  if (codemod.source === undefined) {
    return { text: source, review: [] };
  }

  const { text, review } = codemod.source(source, path);

  return text === source && review.length === 0
    ? { text, review: unparsedLine(source, path) }
    : { text, review };
}

const SCRIPT_FILE = /\.[cm]?[jt]sx?$/;

/**
 * One review line when `source` is a script that does not parse, so a codemod
 * that found nothing to change is never mistaken for one that could not read
 * the file. A file with another extension (`.env`, `turbo.json`) has no tree.
 */
function unparsedLine(source: string, path: string): readonly ReviewLine[] {
  if (path !== "" && !SCRIPT_FILE.test(path)) {
    return [];
  }

  const [first] = parseSource(source).errors;

  if (first === undefined) {
    return [];
  }

  return [
    {
      line: lineColumn(source, first.labels[0]?.start ?? 0).line,
      message: `the file does not parse (${first.message}), so the codemod left it unchanged; fix it and run the codemod again.`,
    },
  ];
}
