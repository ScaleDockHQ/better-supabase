import type { BlockMethodHooks } from "../core/block-hooks.ts";
import type { DbError } from "../core/errors.ts";
import type { BlockEntities } from "./entity-surface.ts";

import { dbError } from "../core/errors.ts";

/**
 * Whether the active tenant is on the plan `plan`. Answer it with the
 * authorization provider's `tenantsWithPlan` set (`select ... from
 * <template>`), so the hidden methods and the policies share one gate; a throw
 * counts as off.
 */
export type EntityPlanCheck = (plan: string) => boolean | Promise<boolean>;

type AnyHooks = BlockMethodHooks<unknown[], unknown>;

/**
 * The hooks that apply the `plan` an entity declares, by method name: each
 * method in the entity's `methods` returns `not_found` while the tenant is not
 * on the plan, as `entityFlagHooks` does for `flag` (ADR 0922). A method two
 * entities list needs both plans. Pass the result to `createBlocks({ hooks })`
 * under the block's key.
 */
export function entityPlanHooks(
  entities: BlockEntities,
  isOnPlan: EntityPlanCheck,
): Readonly<Record<string, AnyHooks>> {
  const plans = new Map<string, Map<string, string>>();

  for (const [entity, surface] of Object.entries(entities)) {
    if (surface.plan === undefined) {
      continue;
    }

    for (const method of surface.methods ?? []) {
      const byPlan = plans.get(method) ?? new Map<string, string>();

      byPlan.set(surface.plan, entity);
      plans.set(method, byPlan);
    }
  }

  const hooks: Record<string, AnyHooks> = {};

  for (const [method, byPlan] of plans) {
    hooks[method] = {
      before: async (): Promise<DbError | void> => {
        for (const [plan, entity] of byPlan) {
          const on = await Promise.resolve()
            .then(() => isOnPlan(plan))
            .catch(() => false);

          if (!on) {
            return dbError("not_found", `${entity} is not available`);
          }
        }
      },
    };
  }

  return hooks;
}
