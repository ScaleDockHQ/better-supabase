import type { BlockOf } from "../define-block.ts";
import type { UsageEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { usageEvents } from "./events.ts";
import { usageSqlOptions } from "./options.ts";
import { createUsage } from "./usage.ts";

/** The `usage` block's manifest (ADR 0029). */
export const usageBlock: BlockOf<
  "usage",
  typeof createUsage,
  UsageEvents,
  Record<never, never>,
  "meter"
> = defineBlock({
  name: "usage",
  sql: ["usage"],
  events: usageEvents,
  options: { usage: usageSqlOptions },
  provides: { meter: (client) => client },
  create: createUsage,
  category: "commerce",
  entities: { usage: { mutability: "append-only", emits: { create: false } } },
  description:
    "Usage counters per tenant, meter and day with idempotent increments, quotas per tenant or plan, within_quota() for policies and consume_quota(), which raises quota_exceeded. reportable_usage() feeds reportUsageToStripe.",
  recipes: ["usage-meter"],
});
