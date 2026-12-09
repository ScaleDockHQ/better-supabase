import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.profiles.options`. */
export type ProfilesSqlOptions = {
  /** Which avatar column authors read: `url` (default) or `path`. */
  readonly avatarSource?: "path" | "url";
  readonly columnGrants?: boolean;
  /**
   * A permission key: `profile_emails(organization)` returns the emails of the
   * organization's members to a caller who holds it there. Pair it with
   * `privateColumns: ["email"]`.
   */
  readonly emailReadPermission?: string;
  readonly metadata?: unknown;
  readonly mirrorEmail?: boolean;
  /**
   * Profile columns, such as `email`, that the `authenticated` role can't
   * select, so other users never read them through the table. The user reads
   * their own through `my_profile()`. Default none: the whole row is granted.
   */
  readonly privateColumns?: readonly string[];
  readonly readPolicy?: unknown;
  readonly reservedUsernames?: readonly string[];
  readonly serviceColumns?: readonly string[];
  readonly splitName?: boolean;
  readonly syncTrigger?: boolean;
  readonly updatable?: readonly string[];
  readonly username?: boolean;
  readonly usernameFrom?: unknown;
  readonly usernameMaxLength?: number;
  readonly usernameMinLength?: number;
};

export const profilesSqlOptions: BlockOptionsSchema<ProfilesSqlOptions> =
  blockOptions<ProfilesSqlOptions>({
    avatarSource: option.string({ default: "url" }),
    columnGrants: option.boolean(),
    emailReadPermission: option.string(),
    metadata: option.unknown(),
    mirrorEmail: option.boolean({ default: true }),
    privateColumns: option.strings(),
    readPolicy: option.unknown(),
    reservedUsernames: option.strings(),
    serviceColumns: option.strings(),
    splitName: option.boolean({ default: true }),
    syncTrigger: option.boolean({ default: true }),
    updatable: option.strings(),
    username: option.boolean({ default: true }),
    usernameFrom: option.unknown(),
    usernameMaxLength: option.number({ default: 32 }),
    usernameMinLength: option.number({ default: 3 }),
  });
