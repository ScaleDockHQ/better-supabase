import type { DbError, Result } from "better-supabase";
import type { Money } from "better-supabase/commerce";

import { dbError, err, ok } from "better-supabase";
import { money, parseMoney, toDecimal } from "better-supabase/commerce";

/** A parsed JSON object whose fields are read defensively. */
export type Json = Readonly<Record<string, unknown>>;

export const obj = (value: unknown): Json =>
  typeof value === "object" && value !== null && !Array.isArray(value)
    ? { ...value }
    : {};

export const str = (value: unknown): string | undefined =>
  typeof value === "string" && value.length > 0 ? value : undefined;

export const list = (value: unknown): readonly Json[] =>
  Array.isArray(value) ? value.map((item) => obj(item)) : [];

const badAmount = (message: string): DbError =>
  dbError("invalid_input", message, { hint: "MOLLIE_AMOUNT_INVALID" });

/** `Money` from a Mollie amount `{ currency, value: "10.00" }`. */
export function readAmount(value: unknown): Result<Money> {
  const fields = obj(value);
  const currency = str(fields["currency"]);
  const decimal = str(fields["value"]);

  if (currency === undefined || decimal === undefined) {
    return err(badAmount("Mollie sent an amount without a currency or value"));
  }

  try {
    return ok(parseMoney(decimal, currency));
  } catch (cause) {
    return err(
      badAmount(cause instanceof Error ? cause.message : String(cause)),
    );
  }
}

/** A zero amount in `currency`. */
export const zero = (currency: string): Money => money(0n, currency);

/** The Mollie amount for `value`: `{ currency: "EUR", value: "10.00" }`. */
export const mollieAmount = (
  value: Money,
): { readonly currency: string; readonly value: string } => ({
  currency: value.currency,
  value: toDecimal(value),
});
