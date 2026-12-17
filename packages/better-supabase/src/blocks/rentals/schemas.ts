import type { EntitySchema } from "../entity-schema.ts";
import type { RentalInput, RentalRateInput } from "./rentals.ts";

import { entitySchema, moneyField } from "../entity-schema.ts";

const UNITS = ["hour", "day", "night", "week", "month"] as const;

const BILLING = ["on_close", "day", "week", "month"] as const;

/** What `create` takes, with the bounds the SQL checks. */
export const rentalInputSchema: EntitySchema<RentalInput> =
  entitySchema<RentalInput>({
    title: "RentalInput",
    fields: {
      assetId: { kind: "uuid", description: "The asset rented." },
      party: { kind: "json", description: "The renter: `{ type, id }`." },
      startsAt: { kind: "instant" },
      endsAt: { kind: "instant" },
      rateId: { kind: "uuid", optional: true },
      unitPrice: { ...moneyField, optional: true },
      deposit: { ...moneyField, optional: true },
      turnoverMinutes: { kind: "integer", optional: true, minimum: 0 },
      quote: { kind: "boolean", optional: true },
      billingInterval: { kind: "enum", values: BILLING, optional: true },
      billingAnchor: { kind: "plainDate", optional: true },
      title: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      metadata: { kind: "json", optional: true },
      fields: {
        kind: "json",
        optional: true,
        description: "The extra columns to set.",
      },
    },
  });

/** What `saveRate` takes. */
export const rentalRateInputSchema: EntitySchema<RentalRateInput> =
  entitySchema<RentalRateInput>({
    title: "RentalRateInput",
    fields: {
      id: { kind: "uuid", optional: true },
      assetId: { kind: "uuid", optional: true },
      assetKind: { kind: "string", optional: true, maxLength: 100 },
      name: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      unit: { kind: "enum", values: UNITS },
      price: moneyField,
      minUnits: { kind: "integer", optional: true, minimum: 1 },
      seasonFrom: { kind: "plainDate", optional: true },
      seasonTo: { kind: "plainDate", optional: true },
      includedUsage: { kind: "number", optional: true },
      usageUnit: { kind: "string", optional: true, maxLength: 41 },
      overagePrice: { ...moneyField, optional: true },
      latePrice: { ...moneyField, optional: true },
      graceMinutes: { kind: "integer", optional: true, minimum: 0 },
      fuelPrice: { ...moneyField, optional: true },
      deposit: { ...moneyField, optional: true },
      turnoverMinutes: { kind: "integer", optional: true, minimum: 0 },
      billingInterval: { kind: "enum", values: BILLING, optional: true },
      active: { kind: "boolean", optional: true },
    },
  });
