import "server-only";
import { processId } from "@/lib/durable-probe-process";

/** Which process filled the entry, and whether it saw `PDL_API_KEY`. */
export interface EnvFill {
  readonly filledBy: string;
  readonly envSet: boolean;
}

/**
 * A `"use cache: remote"` read whose module graph imports no better-supabase
 * code and names its one env var literally. Next.js 16.5 records durability for
 * it, with `PDL_API_KEY` in the key, so a later build reads the entry.
 */
// oxlint-disable-next-line typescript/require-await -- a "use cache" function must be async, and this one has nothing to await.
export async function staticRead(): Promise<EnvFill> {
  "use cache: remote";

  const { PDL_API_KEY } = process.env;

  return { filledBy: processId(), envSet: PDL_API_KEY !== undefined };
}
