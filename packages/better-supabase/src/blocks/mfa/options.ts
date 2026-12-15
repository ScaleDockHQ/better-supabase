import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks['mfa'].options`. */
export type MfaSqlOptions = {
  /**
   * Writes a restrictive `bsb_mfa_satisfied` policy that calls
   * `mfa_satisfied()` on every table the schema files create in `schemas`,
   * except `exclude`, so a user with a verified factor reaches those tables
   * only from an `aal2` session, whatever client sends the request.
   */
  readonly policies?: boolean;
  /** The tables `policies` skips, as `schema.table` globs. */
  readonly exclude?: readonly string[];
  /**
   * Keeps a sign-in policy per tenant (`sign_in_policies`): a required
   * assurance level, passkeys only, and required single sign-on for every
   * member. `can()` and `tenant_ids_with()` answer no for a tenant whose policy
   * the session doesn't meet, and `policies` covers the tables with a tenant
   * column. Needs the `memberships` and `permissions` modules.
   */
  readonly signInPolicies?: boolean;
};

export const mfaSqlOptions: BlockOptionsSchema<MfaSqlOptions> =
  blockOptions<MfaSqlOptions>({
    exclude: option.strings({ default: [] }),
    policies: option.boolean({ default: false }),
    signInPolicies: option.boolean({ default: false }),
  });
