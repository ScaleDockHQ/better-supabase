import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.forms.options`. */
export type FormsSqlOptions = {
  readonly handlers?: unknown;
  /**
   * Form key to the lead its submissions become in the contacts block: `{
   * fields, lifecycle?, region?, dedupe?, deal?, assign?, activity? }`.
   */
  readonly leads?: unknown;
  readonly publicLimit?: unknown;
};

export const formsSqlOptions: BlockOptionsSchema<FormsSqlOptions> =
  blockOptions<FormsSqlOptions>({
    handlers: option.unknown(),
    leads: option.unknown(),
    publicLimit: option.unknown(),
  });
