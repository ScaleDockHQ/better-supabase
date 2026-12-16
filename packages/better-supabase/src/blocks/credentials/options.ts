import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.credentials.options`. */
export type CredentialsSqlOptions = {
  readonly secretStorage?: string;
  /**
   * `true` keeps client certificates with their private key (mTLS) beside
   * tokens, and lists when they expire. Default `false`.
   */
  readonly certificates?: boolean;
};

export const credentialsSqlOptions: BlockOptionsSchema<CredentialsSqlOptions> =
  blockOptions<CredentialsSqlOptions>({
    certificates: option.boolean(),
    secretStorage: option.string({ default: "vault" }),
  });
