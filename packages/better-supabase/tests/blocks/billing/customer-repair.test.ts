import { describe, expect, it } from "vitest";

import type {
  BlockTransport,
  StripeClient,
} from "../../../src/blocks/billing/index.ts";
import type { LogFields, Logger } from "../../../src/core/logger.ts";

import { createBilling } from "../../../src/blocks/billing/index.ts";
import {
  isDeletedCustomer,
  isMissingCustomer,
  retryKey,
} from "../../../src/blocks/billing/stripe-helpers.ts";
import { EventHub } from "../../../src/core/events.ts";

const missing = (id: string, param = "customer") =>
  Object.assign(new Error(`No such customer: '${id}'`), {
    type: "StripeInvalidRequestError",
    code: "resource_missing",
    param,
    statusCode: 404,
  });

type Answer = (fn: string, args: Record<string, unknown>) => unknown;

function setup({
  stored = "cus_seed",
  replaced,
  answer,
  stripe: overrides = {},
}: {
  stored?: string;
  replaced?: (args: Record<string, unknown>) => unknown;
  answer?: Answer;
  stripe?: Record<string, unknown>;
}) {
  const calls: [string, Record<string, unknown>][] = [];
  let current = stored;

  const transport: BlockTransport = {
    async call(_schema, fn, args) {
      calls.push([fn, { ...args }]);

      const own = answer?.(fn, { ...args });

      if (own !== undefined) {
        return own;
      }

      switch (fn) {
        case "billing_customer": {
          return current;
        }

        case "replace_billing_customer": {
          if (replaced !== undefined) {
            return replaced({ ...args });
          }

          if (current === args["previous"]) {
            current = String(args["customer"]);
          }

          return current;
        }

        case "link_billing_customer": {
          return current;
        }

        default: {
          return null;
        }
      }
    },
  };

  const stripeCalls: [string, ...unknown[]][] = [];
  let created = 0;

  const stripe = {
    customers: {
      create: async (params: unknown, options: unknown) => {
        stripeCalls.push(["customers.create", params, options]);
        created += 1;

        return { id: created === 1 ? "cus_new" : `cus_new_${created}` };
      },
    },
    checkout: {
      sessions: {
        create: async (params: Record<string, unknown>, options: unknown) => {
          stripeCalls.push(["checkout.create", params, options]);

          if (params["customer"] === stored) {
            throw missing(stored);
          }

          return { id: "cs_1", url: "https://checkout.stripe.com/c/1" };
        },
      },
    },
    billingPortal: {
      sessions: {
        create: async (params: Record<string, unknown>) => {
          stripeCalls.push(["portal.create", params]);

          if (params["customer"] === stored) {
            throw missing(stored);
          }

          return { id: "bps_1", url: "https://billing.stripe.com/p/1" };
        },
      },
    },
    subscriptionItems: { update: async () => ({ id: "si_1" }) },
    subscriptions: { cancel: async () => ({ id: "sub_1" }) },
    billing: { meterEvents: { create: async () => ({}) } },
    ...overrides,
  };

  const warnings: [string, LogFields | undefined][] = [];

  const logger: Logger = {
    debug: () => {},
    info: () => {},
    warn: (message, fields) => {
      warnings.push([message, fields]);
    },
    error: () => {},
  };

  const events = new EventHub();
  const seen: unknown[] = [];
  events.on("block", (event) => {
    seen.push({ type: event.type, data: event.data });
  });

  const billing = createBilling({
    transport,
    // SAFETY: the fake implements every method these tests reach.
    stripe: stripe as unknown as StripeClient,
    events,
    logger,
  });

  return { billing, calls, stripeCalls, warnings, seen };
}

const checkoutOptions = {
  price: "price_1",
  mode: "payment" as const,
  successUrl: "https://a/ok",
  email: "a@b.test",
  name: "Acme",
  idempotencyKey: "k1",
};

describe("billing when Stripe has no linked customer", () => {
  it("links a new customer and opens checkout once more", async () => {
    const t = setup({});

    const session = await t.billing
      .checkout({ organizationId: "org", options: checkoutOptions })
      .orThrow();

    expect(session).toEqual({
      id: "cs_1",
      url: "https://checkout.stripe.com/c/1",
    });
    expect(t.stripeCalls.map(([name]) => name)).toEqual([
      "checkout.create",
      "customers.create",
      "checkout.create",
    ]);
    expect(t.stripeCalls[1]).toEqual([
      "customers.create",
      { email: "a@b.test", name: "Acme", metadata: { organization_id: "org" } },
      { idempotencyKey: "customer:org:cus_seed" },
    ]);
    expect(t.stripeCalls[2]?.[1]).toMatchObject({ customer: "cus_new" });
    expect(t.stripeCalls[2]?.[2]).toEqual({ idempotencyKey: "k1:cus_new" });
    expect(t.calls).toContainEqual([
      "replace_billing_customer",
      { tenant: "org", previous: "cus_seed", customer: "cus_new" },
    ]);
    expect(t.warnings).toEqual([
      [
        "billing: Stripe has no linked customer; linked a new one",
        {
          organizationId: "org",
          previousCustomerId: "cus_seed",
          customerId: "cus_new",
          created: true,
        },
      ],
    ]);
    expect(t.seen).toContainEqual({
      type: "billing.customer_linked",
      data: { organizationId: "org", customerId: "cus_new" },
    });
  });

  it("opens the portal for the new customer", async () => {
    const t = setup({});

    const portal = await t.billing
      .portal({ organizationId: "org", options: { returnUrl: "https://a" } })
      .orThrow();

    expect(portal).toEqual({ url: "https://billing.stripe.com/p/1" });
    expect(t.stripeCalls.map(([name]) => name)).toEqual([
      "portal.create",
      "customers.create",
      "portal.create",
    ]);
    expect(t.stripeCalls[2]?.[1]).toEqual({
      customer: "cus_new",
      return_url: "https://a",
    });
  });

  it("retries once and returns the second failure", async () => {
    const t = setup({
      stripe: {
        checkout: {
          sessions: {
            create: async (params: Record<string, unknown>) => {
              throw missing(String(params["customer"]));
            },
          },
        },
      },
    });

    const result = await t.billing.checkout({
      organizationId: "org",
      options: checkoutOptions,
    });

    expect(result).toMatchObject({
      ok: false,
      error: { message: "No such customer: 'cus_new'" },
    });
    expect(
      t.calls.filter(([fn]) => fn === "replace_billing_customer"),
    ).toHaveLength(1);
  });

  it("treats a deleted customer as missing", async () => {
    const updates: string[] = [];

    const t = setup({
      stripe: {
        customers: {
          create: async () => ({ id: "cus_new" }),
          update: async (id: string) => {
            updates.push(id);

            return id === "cus_seed" ? { id, deleted: true } : { id };
          },
        },
      },
    });

    const updated = await t.billing
      .updateCustomer({ organizationId: "org", update: { email: "a@b.test" } })
      .orThrow();

    expect(updated).toBe("cus_new");
    expect(updates).toEqual(["cus_seed", "cus_new"]);
  });

  it("uses the customer a concurrent request linked first", async () => {
    const t = setup({ replaced: () => "cus_winner" });

    await t.billing
      .checkout({ organizationId: "org", options: checkoutOptions })
      .orThrow();

    expect(t.stripeCalls[2]?.[1]).toMatchObject({ customer: "cus_winner" });
    expect(t.warnings[0]?.[1]).toMatchObject({
      customerId: "cus_winner",
      created: false,
    });
    expect(t.seen).not.toContainEqual(
      expect.objectContaining({ type: "billing.customer_linked" }),
    );
  });

  it("links the new customer when the row is gone", async () => {
    const t = setup({
      replaced: () => null,
      answer: (fn, args) =>
        fn === "link_billing_customer" ? args["customer"] : undefined,
    });

    await t.billing
      .portal({ organizationId: "org", options: { returnUrl: "https://a" } })
      .orThrow();

    expect(t.calls).toContainEqual([
      "link_billing_customer",
      { tenant: "org", customer: "cus_new" },
    ]);
  });

  it("does not retry when another resource is missing", async () => {
    const t = setup({
      stripe: {
        checkout: {
          sessions: {
            create: async () => {
              throw Object.assign(new Error("No such price: 'price_1'"), {
                code: "resource_missing",
                param: "line_items[0][price]",
              });
            },
          },
        },
      },
    });

    const result = await t.billing.checkout({
      organizationId: "org",
      options: checkoutOptions,
    });

    expect(result).toMatchObject({
      ok: false,
      error: { message: "No such price: 'price_1'" },
    });
    expect(t.stripeCalls).toEqual([]);
    expect(t.calls.some(([fn]) => fn === "replace_billing_customer")).toBe(
      false,
    );
  });

  it("returns other Stripe errors unchanged", async () => {
    const t = setup({
      stripe: {
        billingPortal: {
          sessions: {
            create: async () => {
              throw new Error("stripe down");
            },
          },
        },
      },
    });

    const result = await t.billing.portal({
      organizationId: "org",
      options: { returnUrl: "https://a" },
    });

    expect(result).toMatchObject({
      ok: false,
      error: { message: "stripe down" },
    });
    expect(t.stripeCalls).toEqual([]);
  });
});

describe("customer error helpers", () => {
  it("recognizes only the missing stored customer", () => {
    expect(isMissingCustomer(missing("cus_1"), "cus_1")).toBe(true);
    expect(isMissingCustomer(missing("cus_1", "id"), "cus_1")).toBe(true);
    expect(isMissingCustomer(missing("cus_old"), "cus_1")).toBe(false);
    expect(
      isMissingCustomer({ code: "resource_missing", param: "price" }, "cus_1"),
    ).toBe(false);
    expect(isMissingCustomer(new Error("No such customer"), "cus_1")).toBe(
      false,
    );
    expect(isMissingCustomer("cus_1", "cus_1")).toBe(false);
  });

  it("recognizes a deleted customer", () => {
    expect(isDeletedCustomer({ id: "cus_1", deleted: true }, "cus_1")).toBe(
      true,
    );
    expect(isDeletedCustomer({ id: "txi_1", deleted: true }, "cus_1")).toBe(
      false,
    );
    expect(isDeletedCustomer({ id: "cus_1" }, "cus_1")).toBe(false);
  });

  it("keys a retried request by its new customer", () => {
    expect(retryKey("k", { customer: "cus_2" }, true)).toBe("k:cus_2");
    expect(retryKey("k", { customer: "cus_2" }, false)).toBe("k");
    expect(retryKey(undefined, { customer: "cus_2" }, true)).toBeUndefined();
    expect(retryKey("k", { customer_account: "acct_1" }, true)).toBe("k");
  });
});
