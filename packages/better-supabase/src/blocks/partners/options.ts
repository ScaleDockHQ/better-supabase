import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.partners.options`. */
export type PartnersSqlOptions = {
  /** `schema.table.column` of the tenant id. Default `public.organizations.id`. */
  readonly tenantKey?: unknown;
  /** Platform permission for assign and detach. Default `partners.assign`. */
  readonly assignPermission?: unknown;
  /** Role to permission keys, used when no provider resolves the partner scope. */
  readonly roles?: unknown;
};

export const partnersSqlOptions: BlockOptionsSchema<PartnersSqlOptions> =
  blockOptions<PartnersSqlOptions>({
    tenantKey: option.unknown(),
    assignPermission: option.unknown(),
    roles: option.unknown(),
  });
