import type { DiskStore } from "./disk-store.ts";

import { PG_PARSER_VERSION } from "../schema-reader/node-fields.generated.ts";
import { createDiskStore } from "./disk-store.ts";

/**
 * Texts kept on disk: a large project's schema files, rendered modules and
 * migration excerpts fit several times over.
 */
const KEPT = 8192;

/**
 * Keeps the schema reader's facts in `<cache>/facts/files.json`, one entry per
 * text by content hash and grammar (ADR 1308). The salt adds the pg-parser
 * version to the CLI's, which already holds the CLI version and a hash of its
 * code, so a changed reader or parser never reads an old entry.
 *
 * @param folder - The cache folder.
 * @param salt - The CLI's cache salt.
 * @returns The store; call `flush` when the run ends.
 */
export const createFactStore = (folder: string, salt: string): DiskStore =>
  createDiskStore({
    folder,
    name: "facts/files.json",
    salt: `${salt}:pg-parser-${PG_PARSER_VERSION}`,
    kept: KEPT,
  });
