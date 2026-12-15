import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.sso.options`. */
export type SsoSqlOptions = {
  readonly txtPrefix?: string;
  readonly defaultRole?: string;
  readonly roleOrder?: readonly string[];
  /**
   * SCIM group names to roles, for every organization. Needs
   * `groupRolesByName`; prefer a mapping per organization (`updateGroupRole`).
   */
  readonly groupRoles?: unknown;
  /**
   * Gives a group the role its name matches (`groupRoles`, or an assignable
   * role with that name) when the organization mapped it to none. Default
   * `false`: only the organization's own mapping grants a role.
   */
  readonly groupRolesByName?: boolean;
  /** Adds `scim_sync_log` and its functions, for `sqlScimSyncLog`. */
  readonly syncLog?: boolean;
};

export const ssoSqlOptions: BlockOptionsSchema<SsoSqlOptions> =
  blockOptions<SsoSqlOptions>({
    txtPrefix: option.string({ default: "_better-supabase" }),
    defaultRole: option.string({ default: "member" }),
    roleOrder: option.strings(),
    groupRoles: option.unknown(),
    groupRolesByName: option.boolean({ default: false }),
    syncLog: option.boolean({ default: false }),
  });
