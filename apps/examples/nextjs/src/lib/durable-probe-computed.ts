import "server-only";
import type { EnvFill } from "@/lib/durable-probe-static";

import { processId } from "@/lib/durable-probe-process";

/** Reads `process.env` by a name Next.js can't see at build time. */
const readEnv = (name: string): string | undefined => process.env[name];

/**
 * The same read as `staticRead`, with the env var read by a computed name, as
 * better-supabase and `@supabase/server` read theirs. Next.js 16.5 records no
 * durability for it, so its entry is keyed on the build.
 */
// oxlint-disable-next-line typescript/require-await -- a "use cache" function must be async, and this one has nothing to await.
export async function computedEnvRead(): Promise<EnvFill> {
  "use cache: remote";

  return {
    filledBy: processId(),
    envSet: readEnv("PDL_API_KEY") !== undefined,
  };
}
