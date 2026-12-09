import type { BlockMethodHooks } from "../core/block-hooks.ts";
import type { DbError } from "../core/errors.ts";
import type { BlockEntities } from "./entity-surface.ts";

import { dbError } from "../core/errors.ts";

/**
 * Whether the feature flag `key` is on. Takes the flags block's evaluation, an
 * OpenFeature client or any lookup the app has; a throw counts as off.
 */
export type EntityFlagCheck = (key: string) => boolean | Promise<boolean>;

type AnyHooks = BlockMethodHooks<unknown[], unknown>;

/**
 * Whether the active tenant is on the plan `plan`. Answer it with the
 * authorization provider's `tenantsWithPlan` set (`select ... from
 * <template>`), so the hidden methods and the policies share one gate; a throw
 * counts as off.
 */
export type EntityPlanCheck = (plan: string) => boolean | Promise<boolean>;

/**
 * The hooks that apply the `flag` an entity declares (ADR 0922), by method
 * name: each method in the entity's `methods` returns `not_found` while its
 * flag is off. A method two entities list needs both flags on.
 */
export function entityFlagHooks(
  entities: BlockEntities,
  isEnabled: EntityFlagCheck,
): Readonly<Record<string, AnyHooks>> {
  return gateHooks(entities, "flag", isEnabled);
}

/**
 * The hooks that apply the `plan` an entity declares, as `entityFlagHooks` does
 * for `flag`: each method in the entity's `methods` returns `not_found` while
 * the tenant is not on the plan.
 */
export function entityPlanHooks(
  entities: BlockEntities,
  isOnPlan: EntityPlanCheck,
): Readonly<Record<string, AnyHooks>> {
  return gateHooks(entities, "plan", isOnPlan);
}

function gateHooks(
  entities: BlockEntities,
  field: "flag" | "plan",
  isEnabled: (key: string) => boolean | Promise<boolean>,
): Readonly<Record<string, AnyHooks>> {
  const flags = new Map<string, Map<string, string>>();

  for (const [entity, surface] of Object.entries(entities)) {
    const gate = surface[field];

    if (gate === undefined) {
      continue;
    }

    for (const method of surface.methods ?? []) {
      const byFlag = flags.get(method) ?? new Map<string, string>();

      byFlag.set(gate, entity);
      flags.set(method, byFlag);
    }
  }

  const hooks: Record<string, AnyHooks> = {};

  for (const [method, byFlag] of flags) {
    hooks[method] = {
      before: async (): Promise<DbError | void> => {
        for (const [key, entity] of byFlag) {
          const on = await Promise.resolve()
            .then(() => isEnabled(key))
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
