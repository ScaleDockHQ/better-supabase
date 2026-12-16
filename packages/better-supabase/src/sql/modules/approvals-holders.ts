import type { BlockSqlContext } from "../context.ts";

import { activeMembership } from "../shared.ts";

/**
 * The CTE body of `holders` of `otherDecider`: the active members of the
 * tenants `tenants` (a subquery of tenant ids) who hold `permission`, one
 * access check per member and tenant.
 */
export function approverHolders(
  ctx: BlockSqlContext,
  tenants: string,
  permission: string,
): string {
  const members = ctx.of("memberships");
  const m = (column: string): string => members.col("memberships", column);

  return `select hm.${m("tenant")} as bsb_tenant, hm.${m("user")} as bsb_user
    from ${members.table("memberships")} hm
    where hm.${m("tenant")} in (${tenants})${activeMembership(ctx, "hm")}
      and ${ctx.scope.canUser(`hm.${m("user")}`, `hm.${m("tenant")}`, permission)}`;
}
