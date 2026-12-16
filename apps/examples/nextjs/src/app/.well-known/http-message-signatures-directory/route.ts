import { agentKeyDirectory } from "better-supabase/blocks/signing-keys";
import { connection } from "next/server";

import { signingKeys } from "@/features/signing-keys/signing-keys-server";

/**
 * The public keys of this app's own agent, for the sites it calls with
 * `signedFetch`. Keep the owner apart from the keys that sign tokens.
 */
export async function GET(): Promise<Response> {
  // The answer is signed with no request data, so without this the build would
  // prerender it and read the keys.
  await connection();

  return agentKeyDirectory({
    keys: signingKeys(),
    owner: { type: "app", id: "web-agent" },
  });
}
