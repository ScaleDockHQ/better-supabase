import { agentKeyDirectory } from "better-supabase/blocks/signing-keys";

import { signingKeys } from "@/features/signing-keys/signing-keys-server";

/**
 * The public keys of this app's own agent, for the sites it calls with
 * `signedFetch`. Keep the owner apart from the keys that sign tokens.
 */
export function GET(): Promise<Response> {
  return agentKeyDirectory({
    keys: signingKeys(),
    owner: { type: "app", id: "web-agent" },
  });
}
