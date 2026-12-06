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
};

export const mfaSqlOptions: BlockOptionsSchema<MfaSqlOptions> =
  blockOptions<MfaSqlOptions>({
    exclude: option.strings({ default: [] }),
    policies: option.boolean({ default: false }),
  });
