import { createPgliteConnection } from "@supabase/lite/pglite";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { renderBlocks } from "../../src/sql/render.ts";

const READERS = new Set([
  "block_manifests",
  "data_lifecycle_tables",
  "data_lifecycle_credentials",
  "data_restore_tables",
  "operation_permission",
]);

/** The functions the lifecycle reads its tables through, without their grants. */
function readerFunctions(
  names: readonly string[],
  layout: BlockSqlLayout,
): string {
  const functions = renderBlocks(names, layout)
    .filter((file) => file.kind === "schema")
    .flatMap((file) =>
      file.contents.split(/\n(?=create or replace function)/).slice(1),
    )
    .filter((text) => {
      const name = /function\s+(?:"?\w+"?\.)?"?(\w+)"?\s*\(/.exec(text)?.[1];

      return (
        name !== undefined &&
        (name.startsWith("block_manifest_") || READERS.has(name))
      );
    })
    .map((text) => text.slice(0, text.indexOf("\n$$;") + 4));

  return [
    "set check_function_bodies = off;",
    "create schema if not exists better_supabase;",
    ...functions,
  ].join("\n");
}

// Lite carries PGlite, so the tests need no dependency of their own.
const { driver: database } = await createPgliteConnection({});

/** Runs `query` against the rendered functions, then removes them. */
export async function readLifecycle<Row>(
  names: readonly string[],
  layout: BlockSqlLayout,
  query: string,
): Promise<readonly Row[]> {
  await database.exec(readerFunctions(names, layout));

  try {
    const { rows } = await database.query<Row>(query);

    return rows;
  } finally {
    await database.exec("drop schema better_supabase cascade;");
  }
}

/**
 * What `data_lifecycle_tables()` returns, one line per row: `organization
 * better_supabase.webhooks.tenant_id -token_hash no-purge`.
 */
export async function lifecycleRows(
  names: readonly string[],
  layout: BlockSqlLayout = {},
): Promise<readonly string[]> {
  const rows = await readLifecycle<{
    readonly subject: string;
    readonly name: string;
    readonly tbl: string;
    readonly col: string;
    readonly purge: boolean;
    readonly omit: readonly string[];
    readonly exported: boolean;
  }>(names, layout, "select * from better_supabase.data_lifecycle_tables()");

  return rows.map((row) => {
    if (row.tbl.replaceAll('"', "") !== row.name) {
      throw new Error(`${row.name} is quoted as ${row.tbl}`);
    }

    return [
      `${row.subject} ${row.name}.${row.col}`,
      ...row.omit.map((column) => `-${column}`),
      ...(row.purge ? [] : ["no-purge"]),
      ...(row.exported ? [] : ["no-export"]),
    ].join(" ");
  });
}
