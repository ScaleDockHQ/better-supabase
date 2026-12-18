import { importOptionalPeer } from "../core/optional-peer.ts";
import { VERSION } from "../core/version.ts";

/**
 * The part of the Stripe SDK (`stripe`, an optional peer) the billing and usage
 * blocks call, typed structurally so the blocks never import it.
 */
export interface StripeClient {
  readonly customers: {
    create(
      params: {
        readonly email?: string;
        readonly name?: string;
        readonly metadata?: Readonly<Record<string, string>>;
      },
      options?: { readonly idempotencyKey?: string },
    ): Promise<{ readonly id: string }>;
    /** Used by `billing.updateCustomer`. */
    update?(
      id: string,
      params: Readonly<Record<string, unknown>>,
    ): Promise<{ readonly id: string }>;
    /** Used by `billing.taxIds`. */
    listTaxIds?(
      id: string,
      params?: { readonly limit?: number },
    ): Promise<{ readonly data: readonly StripeTaxId[] }>;
    /** Used by `billing.addTaxId`. */
    createTaxId?(
      id: string,
      params: { readonly type: string; readonly value: string },
    ): Promise<StripeTaxId>;
    /** Used by `billing.removeTaxId`. */
    deleteTaxId?(
      id: string,
      taxId: string,
    ): Promise<{ readonly id: string; readonly deleted?: boolean }>;
  };
  readonly checkout: {
    readonly sessions: {
      create(
        params: Readonly<Record<string, unknown>>,
        options?: { readonly idempotencyKey?: string },
      ): Promise<{ readonly id: string; readonly url: string | null }>;
    };
  };
  readonly billingPortal: {
    readonly sessions: {
      create(params: {
        readonly customer?: string;
        readonly customer_account?: string;
        readonly return_url?: string;
      }): Promise<{ readonly id: string; readonly url: string }>;
    };
  };
  readonly subscriptionItems: {
    update(
      id: string,
      params: {
        readonly quantity: number;
        readonly proration_behavior?: string;
      },
      options?: { readonly idempotencyKey?: string },
    ): Promise<{ readonly id: string; readonly quantity?: number | null }>;
  };
  readonly subscriptions: {
    cancel(id: string): Promise<{ readonly id: string }>;
    /** Used by `billing.changePlan` and `billing.cancelAtPeriodEnd`. */
    update?(
      id: string,
      params: Readonly<Record<string, unknown>>,
      options?: { readonly idempotencyKey?: string },
    ): Promise<{ readonly id: string }>;
    /** A separate monthly metered subscription when mixed intervals are refused. */
    create?(
      params: Readonly<Record<string, unknown>>,
      options?: { readonly idempotencyKey?: string },
    ): Promise<{ readonly id: string }>;
  };
  /** Yearly contract phases. Optional: only `billing.acceptContract` calls it. */
  readonly subscriptionSchedules?: {
    create(
      params: Readonly<Record<string, unknown>>,
      options?: { readonly idempotencyKey?: string },
    ): Promise<{
      readonly id: string;
      readonly subscription?: string | { readonly id: string } | null;
    }>;
  };
  /** Used to read a plan price before offering a contract. */
  readonly prices?: {
    retrieve(
      id: string,
    ): Promise<{
      readonly id: string;
      readonly unit_amount: number | null;
      readonly currency: string;
    }>;
  };
  /** `credit_note.created` carries the note; retrieve is for a later read. */
  readonly creditNotes?: {
    retrieve(id: string): Promise<{ readonly id: string }>;
  };
  /** Used by `billing.voidInvoice` and `billing.markInvoiceUncollectible`. */
  readonly invoices?: {
    voidInvoice(
      id: string,
    ): Promise<{ readonly id: string; readonly status?: string | null }>;
    markUncollectible(
      id: string,
    ): Promise<{ readonly id: string; readonly status?: string | null }>;
  };
  readonly billing: {
    readonly meterEvents: {
      create(
        params: {
          readonly event_name: string;
          readonly payload: Readonly<Record<string, string>>;
          readonly identifier?: string;
          readonly timestamp?: number;
        },
        options?: { readonly idempotencyKey?: string },
      ): Promise<unknown>;
    };
  };
  /**
   * Stripe's v2 API. `billing` with `customerAccounts` creates the tenant's
   * Accounts v2 account through it.
   */
  readonly v2?: {
    readonly core: {
      readonly accounts: {
        create(
          params: Readonly<Record<string, unknown>>,
          options?: { readonly idempotencyKey?: string },
        ): Promise<{ readonly id: string }>;
      };
    };
  };
  readonly webhooks: {
    constructEventAsync(
      payload: string,
      header: string,
      secret: string,
    ): Promise<{
      readonly id: string;
      readonly type: string;
      readonly data: { readonly object: unknown };
    }>;
  };
}

/** A customer tax id as Stripe returns it (`eu_vat`, `DE123456789`). */
export interface StripeTaxId {
  readonly id: string;
  readonly type: string;
  readonly value: string;
  readonly country?: string | null;
  readonly verification?: { readonly status?: string | null } | null;
  readonly created?: number | null;
}

/**
 * A Stripe client, a function that returns a client (`stripeFromKey()` from
 * `better-supabase/stripe` in a bundled app), or the secret key to create one
 * from the `stripe` package: the plain Node shortcut, which needs a runtime
 * that resolves `stripe` when the call runs. The function runs on every Stripe
 * call, so it can create the client lazily, pick a per-request or per-tenant
 * client (Stripe Connect), or read a rotated key; cache inside it when needed.
 * `C` is the part of the SDK the caller uses (`StripeClient` for billing and
 * usage).
 */
export type StripeSource<C extends object = StripeClient> =
  | C
  | { readonly secretKey: string; readonly apiVersion?: string }
  | (() => C | Promise<C>);

interface StripeModule {
  readonly default: {
    new (
      key: string,
      options: {
        readonly httpClient: unknown;
        readonly apiVersion?: string;
        readonly appInfo?: {
          readonly name: string;
          readonly version?: string;
          readonly url?: string;
        };
      },
    ): object;
    createFetchHttpClient(): unknown;
  };
}

const isModule = (value: unknown): value is StripeModule =>
  typeof value === "object" &&
  value !== null &&
  "default" in value &&
  typeof value.default === "function" &&
  "createFetchHttpClient" in value.default;

/**
 * Loads `stripe` on first use. The specifier is a variable so bundlers leave
 * the optional peer out of apps that pass their own client; a missing install
 * returns `undefined` and the caller explains how to add it.
 */
const getStripeModule = (): Promise<unknown> => importOptionalPeer("stripe");

/**
 * The client `source` names: itself, or one created with Stripe's fetch HTTP
 * client so it runs on every WinterTC runtime.
 */
export async function stripeClient<C extends object = StripeClient>(
  source: StripeSource<NoInfer<C>>,
  load: () => Promise<unknown> = getStripeModule,
): Promise<C> {
  if (typeof source === "function") {
    return source();
  }

  if (!("secretKey" in source)) {
    return source;
  }

  const loaded = await load();

  if (!isModule(loaded)) {
    throw new TypeError(
      "Stripe calls need the stripe package in a runtime that can resolve it: pnpm add stripe, and in a bundled app pass `stripe: stripeFromKey({ secretKey })` from better-supabase/stripe, or a Stripe client",
    );
  }

  const Stripe = loaded.default;

  // SAFETY: the Stripe SDK implements every structural subset callers name
  // as C (tests/blocks/stripe.test.ts and the commerce tests check each one).
  return new Stripe(source.secretKey, {
    httpClient: Stripe.createFetchHttpClient(),
    appInfo: {
      name: "better-supabase",
      version: VERSION,
      url: "https://bettersupabase.com",
    },
    ...(source.apiVersion === undefined
      ? {}
      : { apiVersion: source.apiVersion }),
  }) as C;
}

/** Resolves the client once, on first use; a function source runs on every use. */
export function lazyStripe<C extends object = StripeClient>(
  source: StripeSource<NoInfer<C>>,
): () => Promise<C> {
  if (typeof source === "function") {
    return async () => source();
  }

  let client: Promise<C> | undefined;

  return () => (client ??= stripeClient<C>(source));
}
