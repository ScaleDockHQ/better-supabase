import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.custom-objects.options`. */
export type CustomObjectsSqlOptions = {
  /** The most live (not archived) objects one organization defines. */
  readonly maxObjects?: number;
  /** The most fields one object has, archived fields included. */
  readonly maxFields?: number;
  /**
   * A scope the authorization provider declares whose ids are custom object
   * ids. With it, a grant of `custom_objects.read` or `custom_objects.write` on
   * one object reaches that object's records, next to a grant on the whole
   * organization.
   */
  readonly objectScope?: string;
};

export const customObjectsSqlOptions: BlockOptionsSchema<CustomObjectsSqlOptions> =
  blockOptions<CustomObjectsSqlOptions>({
    maxObjects: option.number({ default: 50 }),
    maxFields: option.number({ default: 200 }),
    objectScope: option.string(),
  });
