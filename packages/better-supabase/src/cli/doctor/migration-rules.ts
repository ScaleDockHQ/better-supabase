import type { Rule } from "./rules.ts";

import { SHIM_RULES } from "./shims.ts";

/** Rules about code the library replaced: the shims. */
export const MIGRATION_RULES: readonly Rule[] = [...SHIM_RULES];
