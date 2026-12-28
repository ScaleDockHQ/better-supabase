import type { SchemaFile } from "../introspect/lite.ts";
import type { Queryable } from "../introspect/typegen.ts";

import { CliError } from "../core/errors.ts";
import { isRecord } from "../guards.ts";

/** The hashes a migration carries: the schema it starts from and ends at. */
export interface MigrationStamp {
  /** Missing on the first stamped migration. */
  readonly from?: string;
  readonly to: string;
}

export interface StampedFile {
  readonly path: string;
  readonly stamp?: MigrationStamp;
}

const STAMP =
  /^-- @bsb-contract (?:from (sha256:[0-9a-f]{64}) )?to (sha256:[0-9a-f]{64})\n/m;

/** The comment and the statement below it, with the blank line before them. */
const STAMP_BLOCK =
  /\n*^-- @bsb-contract [^\n]*\nselect better_supabase\.sign_database\([^\n]*\);\n?/gm;

const literal = (hash: string): string => `'${hash}'`;

/** The stamp of a migration, when `contract stamp` wrote one. */
export function stampOf(sql: string): MigrationStamp | undefined {
  const [, from, to] = STAMP.exec(sql) ?? [];

  return to === undefined
    ? undefined
    : { ...(from === undefined ? {} : { from }), to };
}

/** `sql` ending in one stamp; an earlier one is replaced. */
export function withStamp(sql: string, stamp: MigrationStamp): string {
  const body = sql.replaceAll(STAMP_BLOCK, "\n").trimEnd();
  const hashes = [stamp.to, ...(stamp.from === undefined ? [] : [stamp.from])];

  return [
    body,
    "",
    `-- @bsb-contract ${stamp.from === undefined ? "" : `from ${stamp.from} `}to ${stamp.to}`,
    `select better_supabase.sign_database(${hashes.map(literal).join(", ")});`,
    "",
  ].join("\n");
}

export const stampedFiles = (files: readonly SchemaFile[]): StampedFile[] =>
  files.map(({ path, sql }) => {
    const stamp = stampOf(sql);

    return { path, ...(stamp === undefined ? {} : { stamp }) };
  });

/**
 * The migrations that run on a database signed with `hash`: those after the
 * last one that ends at it. `undefined` when no migration does.
 */
export function pendingAfter(
  files: readonly StampedFile[],
  hash: string,
): readonly StampedFile[] | undefined {
  const at = files.findLastIndex(({ stamp }) => stamp?.to === hash);

  return at === -1 ? undefined : files.slice(at + 1);
}

/** The newest signature, or `undefined` when the database has none. */
export async function getSignature(
  db: Queryable,
): Promise<
  { readonly storage: string; readonly signedAt: string } | undefined
> {
  const present = await db.query(
    "select to_regclass('better_supabase.database_signatures') is not null as present",
  );

  const first: unknown = present.rows[0];

  if (!isRecord(first) || first["present"] !== true) {
    return undefined;
  }

  const { rows } = await db.query(
    "select storage, to_char(signed_at at time zone 'utc', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') as signed_at from better_supabase.database_signatures order by id desc limit 1",
  );

  const row: unknown = rows[0];

  if (row === undefined) {
    return undefined;
  }

  if (
    !isRecord(row) ||
    typeof row["storage"] !== "string" ||
    typeof row["signed_at"] !== "string"
  ) {
    throw new CliError(
      "failed",
      "better_supabase.database_signatures holds a row this release can't read.",
    );
  }

  return { storage: row["storage"], signedAt: row["signed_at"] };
}

/**
 * - `match`: the database, its signature and the contract agree.
 * - `mismatch`: the database is as it was signed, for another contract.
 * - `drift`: the schema changed after it was signed.
 * - `unsigned`: the database has no signature.
 */
export type SignatureStatus = "match" | "mismatch" | "drift" | "unsigned";

export function signatureStatus(hashes: {
  readonly contract: string;
  readonly live: string;
  readonly signed: string | undefined;
}): SignatureStatus {
  if (hashes.signed === undefined) {
    return "unsigned";
  }

  if (hashes.signed !== hashes.live) {
    return "drift";
  }

  return hashes.live === hashes.contract ? "match" : "mismatch";
}
