import type { Money } from "../../commerce/money.ts";
import type { RecordRef } from "../../schema/types.ts";
import type { EntitySchema } from "../entity-schema.ts";

import { entitySchema } from "../entity-schema.ts";

/** Every key `issue` reads, for the three shapes of its input. */
interface ValueIssueKeys {
  readonly walletId?: string;
  readonly party?: RecordRef;
  readonly kind?: "credit" | "pack" | "gift_card";
  readonly unit?: string;
  readonly quantity: bigint;
  readonly expiresAt?: Temporal.Instant;
  readonly paid?: Money;
  readonly source?: "purchase" | "grant" | "adjustment" | "migration";
  readonly reference?: RecordRef;
  readonly requestKey?: string;
  readonly note?: string;
  readonly name?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

/** What `issue` takes, with the bounds the SQL checks. */
export const valueIssueInputSchema: EntitySchema<ValueIssueKeys> =
  entitySchema<ValueIssueKeys>({
    title: "ValueIssueInput",
    fields: {
      walletId: { kind: "uuid", optional: true },
      party: {
        kind: "json",
        optional: true,
        description: "The owner: `{ type, id }`.",
      },
      kind: {
        kind: "enum",
        values: ["credit", "pack", "gift_card"],
        optional: true,
      },
      unit: { kind: "string", optional: true, minLength: 1, maxLength: 41 },
      quantity: {
        kind: "bigint",
        description: "Above zero, in minor units for money.",
      },
      expiresAt: { kind: "instant", optional: true },
      paid: { kind: "json", optional: true },
      source: {
        kind: "enum",
        values: ["purchase", "grant", "adjustment", "migration"],
        optional: true,
      },
      reference: { kind: "json", optional: true },
      requestKey: { kind: "string", optional: true, maxLength: 200 },
      note: { kind: "string", optional: true, maxLength: 2000 },
      name: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      metadata: { kind: "json", optional: true },
    },
  });
