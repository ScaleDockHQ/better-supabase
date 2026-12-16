import "server-only";
import type { VerifyAgentSignatureOptions } from "better-supabase/blocks/agent-checkout";

import { createKeyDirectory } from "better-supabase/blocks/agent-checkout";
import { createPostgres } from "better-supabase/postgres";
import { createRateLimit } from "better-supabase/rate-limit";

import { env } from "@/env";

/** One per instance, so its key cache serves every request. */
const directory = createKeyDirectory();

let limits: ReturnType<typeof createRateLimit> | undefined;

/**
 * How this shop checks signed agent requests. `undefined` until `AGENT_ORIGIN`
 * (the public origin the agents sign for) and a database connection are set.
 */
export function agentSignatures(): VerifyAgentSignatureOptions | undefined {
  const connectionString = env.DATABASE_URL ?? env.WORKFLOW_POSTGRES_URL;

  if (!env.AGENT_ORIGIN || !connectionString) {
    return;
  }

  limits ??= createRateLimit({
    sql: createPostgres({ connectionString, max: 3 }).admin,
  });

  const limit = limits;

  return {
    origin: env.AGENT_ORIGIN,
    directory,
    // One use per signature: longer than a signature may live (an hour).
    seen: async (id) => {
      const hit = await limit
        .check({
          scope: "agent-signature",
          key: id,
          rule: { max: 1, period: "2 hours" },
        })
        .orThrow();

      return !hit.allowed;
    },
  };
}
