import { fileURLToPath } from "node:url";

import { versionAt } from "../peers.ts";

/**
 * The `@supabase/postgrest-typegen` version `database.types.ts` output is
 * pinned to. The default catalog pins this exact version and the peer range is
 * a floor at it (ADR 0016); a test checks both catalogs.
 */
export const TYPEGEN_VERSION = "0.11.0";

/**
 * The installed postgrest-typegen release, `undefined` when it is missing. An
 * app can install any release from the floor up, so caches key on this one, not
 * on `TYPEGEN_VERSION`.
 */
export async function typegenVersion(): Promise<string | undefined> {
  let entry: string;

  try {
    entry = import.meta.resolve("@supabase/postgrest-typegen/generation");
  } catch {
    return undefined;
  }

  return versionAt(fileURLToPath(entry));
}
