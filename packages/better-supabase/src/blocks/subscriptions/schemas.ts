import type { EntitySchema } from "../entity-schema.ts";
import type { SubscriptionInput, SubscriptionPlanInput } from "./types.ts";

import { entitySchema, moneyField } from "../entity-schema.ts";

const UNITS = ["week", "month", "year"] as const;
const MODES = ["prepaid", "postpaid"] as const;

/** What `create` takes, with the bounds the SQL checks. */
export const subscriptionInputSchema: EntitySchema<SubscriptionInput> =
  entitySchema<SubscriptionInput>({
    title: "SubscriptionInput",
    fields: {
      planId: { kind: "uuid", description: "The plan to subscribe to." },
      idempotencyKey: {
        kind: "string",
        optional: true,
        minLength: 1,
        maxLength: 255,
        description: "Makes a retry return the first subscription.",
      },
      party: { kind: "json", description: "The customer: `{ type, id }`." },
      partyRole: {
        kind: "enum",
        values: ["company", "contact"],
        optional: true,
      },
      title: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      startDate: { kind: "plainDate", optional: true },
      endDate: { kind: "plainDate", optional: true },
      currency: { kind: "string", optional: true, minLength: 3, maxLength: 3 },
      pricelist: { kind: "string", optional: true, maxLength: 100 },
      quantity: { kind: "number", optional: true, minimum: 0 },
      addons: { kind: "json", array: true, optional: true },
      autopay: { kind: "boolean", optional: true },
      customerRef: { kind: "string", optional: true, maxLength: 200 },
      paymentMethodRef: { kind: "string", optional: true, maxLength: 200 },
      mandateRef: { kind: "string", optional: true, maxLength: 200 },
      metadata: { kind: "json", optional: true },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });

/** What `savePlan` takes. */
export const subscriptionPlanInputSchema: EntitySchema<SubscriptionPlanInput> =
  entitySchema<SubscriptionPlanInput>({
    title: "SubscriptionPlanInput",
    fields: {
      id: { kind: "uuid", optional: true },
      idempotencyKey: {
        kind: "string",
        optional: true,
        minLength: 1,
        maxLength: 255,
        description: "Makes a retry of a create return the first plan.",
      },
      expectedVersion: {
        kind: "instant",
        optional: true,
        description:
          "The plan's `updatedAt` as you read it; a newer plan is a `STALE_WRITE` conflict.",
      },
      code: { kind: "string", minLength: 1, maxLength: 100 },
      name: { kind: "string", minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 2000 },
      price: moneyField,
      intervalUnit: { kind: "enum", values: UNITS, optional: true },
      intervalCount: { kind: "integer", optional: true, minimum: 1 },
      billingMode: { kind: "enum", values: MODES, optional: true },
      alignToPeriodStart: { kind: "boolean", optional: true },
      graceDays: { kind: "integer", optional: true, minimum: 0 },
      closeAfterDays: { kind: "integer", optional: true, minimum: 0 },
      termsDays: { kind: "integer", optional: true, minimum: 0 },
      active: { kind: "boolean", optional: true },
      metadata: { kind: "json", optional: true },
    },
  });
