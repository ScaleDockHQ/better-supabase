import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.content.options`. */
export type ContentSqlOptions = {
  /** The entry types, such as `page` and `post`. Default `["page", "post"]`. */
  readonly types?: readonly string[];
  /**
   * The locales entries are written in, as BCP 47 tags in canonical form
   * (`Intl.getCanonicalLocales`, such as `en-US`); the first is the default.
   * Writes match a locale without case and store this spelling. Default
   * `["en"]`.
   */
  readonly locales?: readonly string[];
  /**
   * Publishing and scheduling by a writer open an approvals request, and the
   * entry goes live once it is approved. Needs the approvals block. Default
   * false.
   */
  readonly requireApproval?: boolean;
  /**
   * The approvals policy a publish request follows. Default: one approval by
   * another member with `content.publish`.
   */
  readonly publishPolicy?: unknown;
};

export const contentSqlOptions: BlockOptionsSchema<ContentSqlOptions> =
  blockOptions<ContentSqlOptions>({
    types: option.strings({ default: ["page", "post"] }),
    locales: option.strings({ default: ["en"] }),
    requireApproval: option.boolean({ default: false }),
    publishPolicy: option.unknown(),
  });
