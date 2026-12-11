import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { columnCheck, lowerCheck, lowercaseStep } from "../codes.ts";
import { recurringOn } from "./bookings-public.ts";

/** The tables that keep a customer's email, in lower case. */
const customerEmailTables = (
  ctx: BlockSqlContext,
): readonly ("bookings" | "waitlist" | "series")[] => [
  "bookings",
  "waitlist",
  ...(recurringOn(ctx) ? (["series"] as const) : []),
];

/** The lower-case checks on the customer emails the module stores. */
export function customerEmailChecks(ctx: BlockSqlContext): string {
  return customerEmailTables(ctx)
    .map((table) =>
      columnCheck(
        ctx,
        table,
        "customerEmail",
        `bsb_bookings_${table}_customer_email_lower`,
        lowerCheck,
      ),
    )
    .filter((sql) => sql !== "")
    .map((sql) => `\n${sql}`)
    .join("");
}

/** Version 1 to 2: lowercases the stored customer emails, then checks them. */
export const customerEmailUpgrade: BlockSqlUpgrade = {
  from: 1,
  description:
    "Lowercases stored customer emails of bookings, waitlist entries and series, then checks them",
  sql: (ctx) =>
    customerEmailTables(ctx)
      .map((table) => lowercaseStep(ctx, table, "customerEmail"))
      .filter((sql) => sql !== "")
      .join("\n"),
};
