import type { BlockOf } from "../define-block.ts";
import type { SubscriptionsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { subscriptionsEvents } from "./events.ts";
import { subscriptionListSurface } from "./lists.ts";
import { subscriptionsSqlOptions } from "./options.ts";
import { subscriptionsBinding } from "./record-binding.ts";
import {
  subscriptionInputSchema,
  subscriptionPlanInputSchema,
} from "./schemas.ts";
import { createSubscriptions } from "./subscriptions.ts";

/** The `subscriptions` block's manifest (ADR 0029). */
export const subscriptionsBlock: BlockOf<
  "subscriptions",
  typeof createSubscriptions,
  SubscriptionsEvents,
  Record<never, never>,
  never,
  typeof subscriptionsBinding
> = defineBlock({
  name: "subscriptions",
  sql: ["subscriptions"],
  options: { subscriptions: subscriptionsSqlOptions },
  events: subscriptionsEvents,
  schemas: {
    subscription: { input: subscriptionInputSchema },
    subscription_plan: { input: subscriptionPlanInputSchema },
  },
  create: createSubscriptions,
  record: subscriptionsBinding,
  category: "commerce",
  entities: {
    subscription: {
      ...subscriptionListSurface,
      mutability: "state-machine",
      idempotent: ["create"],
      emits: { create: true },
    },
    subscription_plan: {
      mutability: "editable",
      expectedVersion: true,
      idempotent: ["create"],
      emits: { create: true, update: true },
    },
  },
  concerns: ["lifecycle", "search"],
  description:
    "Subscriptions for a tenant's own customers: plans billed every N weeks, months or years, one invoice per period through the invoices block, saved methods and mandates charged through the payments provider with retries, proration for upsells, a dated termination with a prorated final period, pause and resume, index corrections, a pro forma run, a failed-charge exception with dunning hooks, and MRR and retention.",
});
