import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.signatures.options`. */
export type SignaturesSqlOptions = {
  /**
   * What a signature can mean, as lowercase names. A request's `meaning` must
   * be one of them. Default: `authored`, `reviewed`, `approved`, `released`,
   * `acknowledged` and `agreed`.
   */
  readonly meanings?: readonly string[];
  /**
   * The lowest authenticator assurance level (the session's `aal` claim) that
   * may sign, such as `aal2` to require a second factor. Unset, any signed-in
   * session may sign; the signature records its `aal` and `amr` either way.
   */
  readonly requireAal?: "aal1" | "aal2" | "aal3";
  /**
   * Whether a request can require qualifications of its signers
   * (`requireQualifications`), checked on the day each one signs. Needs the
   * `qualifications` block. Default `false`.
   */
  readonly qualifications?: boolean;
};

export const signaturesSqlOptions: BlockOptionsSchema<SignaturesSqlOptions> =
  blockOptions<SignaturesSqlOptions>({
    meanings: option.strings(),
    requireAal: option.string<"aal1" | "aal2" | "aal3">(),
    qualifications: option.boolean({ default: false }),
  });
