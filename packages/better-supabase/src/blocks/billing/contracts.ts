import type { Result } from "../../core/result.ts";
import type { StripeClient } from "../stripe.ts";
import type { AcceptContractInput, AcceptedContract } from "./types.ts";

import { toStripeAmount } from "../../commerce/stripe-shared.ts";
import { dbError } from "../../core/errors.ts";
import { err, ok } from "../../core/result.ts";
import { isRecord } from "../shared.ts";

/**
 * One yearly phase of inline price data, released when the term ends.
 * `unitAmount` is the yearly price as Stripe takes it (`toStripeAmount`).
 */
export function contractSchedule(
  input: AcceptContractInput,
  unitAmount: number,
): Readonly<Record<string, unknown>> {
  return {
    customer: input.customer,
    start_date: input.startDate ?? Math.floor(Date.now() / 1000),
    end_behavior: "release",
    phases: [
      {
        items: [
          {
            price_data: {
              product: input.product,
              currency: input.unitAmount.currency.toLowerCase(),
              unit_amount: unitAmount,
              recurring: { interval: "year" },
            },
          },
        ],
        iterations: input.termYears,
      },
    ],
  };
}

function mixedSchedule(
  input: AcceptContractInput,
  unitAmount: number,
): Readonly<Record<string, unknown>> {
  const schedule = contractSchedule(input, unitAmount);
  const phases = schedule["phases"];

  if (
    !Array.isArray(phases) ||
    !isRecord(phases[0]) ||
    input.meteredPrice === undefined
  ) {
    return schedule;
  }

  const phase = phases[0];
  const items = phase["items"];
  const yearly = Array.isArray(items) ? items.filter(isRecord) : [];

  return {
    ...schedule,
    billing_mode: { type: "flexible" },
    phases: [{ ...phase, items: [...yearly, { price: input.meteredPrice }] }],
  };
}

function scheduleIdOf(created: {
  readonly id: string;
  readonly subscription?: string | { readonly id: string } | null;
}): string {
  return created.id;
}

/**
 * Creates the schedule, then activates the contract. `auto` tries a flexible
 * mixed-interval schedule and falls back to a separate monthly subscription
 * when Stripe refuses the interval or the billing mode.
 */
export async function acceptContractOnStripe(
  stripe: StripeClient,
  input: AcceptContractInput,
  activate: (result: AcceptedContract) => Promise<Result<void>>,
): Promise<Result<AcceptedContract>> {
  const schedules = stripe.subscriptionSchedules;

  if (schedules === undefined) {
    return err(
      dbError(
        "unsupported",
        "This Stripe client has no subscriptionSchedules.create",
        { code: "BILLING_STRIPE_SCHEDULES" },
      ),
    );
  }

  const unitAmount = toStripeAmount(input.unitAmount);

  if (!unitAmount.ok) {
    return unitAmount;
  }

  const mode = input.metered ?? "auto";
  const wantsMetered = input.meteredPrice !== undefined && mode !== "separate";

  const create = async (
    params: Readonly<Record<string, unknown>>,
    key: string,
  ): Promise<Result<string>> => {
    try {
      const created = await schedules.create(params, { idempotencyKey: key });

      return ok(scheduleIdOf(created));
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : "";

      return err(
        dbError(
          "unexpected",
          message || "Stripe refused the contract schedule",
          { code: "BILLING_STRIPE_SCHEDULE" },
        ),
      );
    }
  };

  let scheduleId: string | undefined;
  let storedMode: AcceptedContract["mode"] = "none";

  if (wantsMetered) {
    const mixed = await create(
      mixedSchedule(input, unitAmount.data),
      `contract:${input.contractId}:mixed`,
    );

    if (mixed.ok) {
      scheduleId = mixed.data;
      storedMode = "mixed";
    } else if (mode === "mixed") {
      return mixed;
    }
  }

  if (scheduleId === undefined) {
    const yearly = await create(
      contractSchedule(input, unitAmount.data),
      `contract:${input.contractId}`,
    );

    if (!yearly.ok) {
      return yearly;
    }

    scheduleId = yearly.data;

    if (
      input.meteredPrice !== undefined &&
      stripe.subscriptions.create !== undefined
    ) {
      await stripe.subscriptions.create(
        { customer: input.customer, items: [{ price: input.meteredPrice }] },
        { idempotencyKey: `contract-metered:${input.contractId}` },
      );
      storedMode = "separate";
    }
  }

  const accepted: AcceptedContract = { scheduleId, mode: storedMode };
  const stored = await activate(accepted);

  if (!stored.ok) {
    return stored;
  }

  return ok(accepted);
}

/**
 * Net plan amount on an invoice: plan lines only, tax excluded, discounts
 * removed.
 */
export function planBaseAmount(
  invoice: Readonly<Record<string, unknown>>,
  planPrice: string,
): number {
  const lines = invoice["lines"];

  if (!isRecord(lines) || !Array.isArray(lines["data"])) {
    return 0;
  }

  let total = 0;

  for (const line of lines["data"]) {
    if (!isRecord(line)) {
      continue;
    }

    const price = line["price"];

    const priceId =
      typeof price === "string"
        ? price
        : isRecord(price)
          ? price["id"]
          : undefined;

    if (priceId !== planPrice) {
      continue;
    }

    const excluding =
      typeof line["amount_excluding_tax"] === "number"
        ? line["amount_excluding_tax"]
        : typeof line["amount"] === "number"
          ? line["amount"]
          : 0;

    const discounts = Array.isArray(line["discount_amounts"])
      ? line["discount_amounts"]
      : [];

    const discount = discounts.reduce((sum: number, entry: unknown) => {
      if (!isRecord(entry) || typeof entry["amount"] !== "number") {
        return sum;
      }

      return sum + entry["amount"];
    }, 0);

    total += excluding - discount;
  }

  return total;
}
