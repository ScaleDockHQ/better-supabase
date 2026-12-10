import type { BlockOf } from "../define-block.ts";
import type { RentalsEvents } from "./events.ts";

import { defineBlock } from "../define-block.ts";
import { rentalsEvents } from "./events.ts";
import { rentalListSurface } from "./lists.ts";
import { rentalsSqlOptions } from "./options.ts";
import { rentalsBinding } from "./record-binding.ts";
import { createRentals } from "./rentals.ts";
import { rentalInputSchema, rentalRateInputSchema } from "./schemas.ts";

/** The `rentals` block's manifest (ADR 0029). */
export const rentalsBlock: BlockOf<
  "rentals",
  typeof createRentals,
  RentalsEvents,
  Record<never, never>,
  never,
  typeof rentalsBinding
> = defineBlock({
  name: "rentals",
  sql: ["rentals"],
  options: { rentals: rentalsSqlOptions },
  events: rentalsEvents,
  schemas: {
    rental: { input: rentalInputSchema },
    rental_rate: { input: rentalRateInputSchema },
  },
  create: createRentals,
  record: rentalsBinding,
  category: "commerce",
  entities: {
    rental: {
      ...rentalListSurface,
      mutability: "state-machine",
      emits: { create: true },
    },
    rental_rate: {
      mutability: "editable",
      emits: { create: true, update: true },
    },
  },
  concerns: ["lifecycle", "search"],
  description:
    "Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied.",
});
