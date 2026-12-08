import type { Rule } from "./rules.ts";

import { FUNCTION_INVENTORY_RULES } from "./function-inventory.ts";
import { POLICY_COUNT_RULES } from "./policy-count.ts";
import { POOL_FAN_OUT_RULES } from "./pool-fan-out.ts";

/**
 * The rules that report how a schema and its load grow: policies per table, the
 * function inventory (ADR 1216) and the request fan-out against the PostgREST
 * pool (ADR 1312).
 */
export const SCALE_RULES: readonly Rule[] = [
  ...POLICY_COUNT_RULES,
  ...FUNCTION_INVENTORY_RULES,
  ...POOL_FAN_OUT_RULES,
];
