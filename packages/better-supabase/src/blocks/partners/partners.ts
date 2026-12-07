import type { BlockOptions } from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { applyTemporal, blockCall } from "../shared.ts";

export interface PartnersOptions extends Pick<
  BlockOptions,
  "transport" | "schema" | "mappers" | "temporal"
> {
  readonly hooks?: BlockHooks<Partners>;
  readonly logger?: Logger;
}

/** Assigns tenants to partners and disables a partner or one of its members. */
export interface Partners {
  assign(input: {
    readonly tenant: string;
    readonly partner: string;
  }): AsyncResult<void>;
  detach(tenant: string): AsyncResult<void>;
  disable(partner: string): AsyncResult<void>;
  disableMember(input: {
    readonly partner: string;
    readonly user: string;
  }): AsyncResult<void>;
}

/**
 * The `partners` block's client over `assign_tenant_partner`,
 * `detach_tenant_partner`, `disable_partner` and `disable_partner_member`. The
 * functions check the platform permission themselves.
 */
export function createPartners(options: PartnersOptions): Partners {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const done = (): void => undefined;

  const client: Partners = {
    assign: ({ tenant, partner }) =>
      call("assign_tenant_partner", { tenant, partner }, done).map(
        () => undefined,
      ),
    detach: (tenant) =>
      call("detach_tenant_partner", { tenant }, done).map(() => undefined),
    disable: (partner) =>
      call("disable_partner", { partner }, done).map(() => undefined),
    disableMember: ({ partner, user }) =>
      call("disable_partner_member", { partner, subject: user }, done).map(
        () => undefined,
      ),
  };

  return withBlockHooks(client, options.hooks);
}
