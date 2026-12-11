import type { GuardrailVerdict } from "./ai-guardrails.ts";

/**
 * The verdict for a check that could not run: `block` with the `unavailable`
 * reason, or `allow` with that reason when the caller set `failOpen`. Nothing
 * is logged, since the store that holds the log is what failed. It has its own
 * module so `better-supabase/ai-sdk` imports it without the block.
 */
export function unavailableVerdict(
  text: string,
  failOpen: boolean | undefined,
): GuardrailVerdict {
  return {
    decision: failOpen === true ? "allow" : "block",
    text,
    reasons: [
      {
        code: "unavailable",
        detail: "guardrail_unavailable",
        blocking: failOpen !== true,
      },
    ],
    logged: undefined,
  };
}
