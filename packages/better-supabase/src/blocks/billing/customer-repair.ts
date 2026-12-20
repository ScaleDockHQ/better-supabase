import type { BlockCall } from "../../core/block-helpers.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { StripeClient } from "../stripe.ts";
import type { BillingParty } from "./stripe-helpers.ts";
import type { CustomerDetails } from "./types.ts";

import { AsyncResult, err, ok, toDbError } from "../../core/result.ts";
import { optionalText } from "../shared.ts";
import {
  customerParams,
  isDeletedCustomer,
  isMissingCustomer,
  stripeCall,
} from "./stripe-helpers.ts";

export type CustomerWork<T> = (
  client: StripeClient,
  customerId: string,
  retried: boolean,
) => Promise<T>;

export type WithCustomer = <T>(input: {
  readonly organizationId: string;
  readonly customerId: string;
  readonly details?: CustomerDetails | undefined;
  readonly work: CustomerWork<T>;
}) => AsyncResult<T>;

export type WithParty = <T>(input: {
  readonly organizationId: string;
  readonly party: BillingParty;
  readonly details?: CustomerDetails | undefined;
  readonly work: (
    client: StripeClient,
    party: BillingParty,
    retried: boolean,
  ) => Promise<T>;
}) => AsyncResult<T>;

type Attempt<T> =
  | { readonly ok: true; readonly data: T }
  | { readonly ok: false; readonly cause: unknown };

export function customerRepair({
  stripe,
  call,
  link,
  linked,
  logger,
  enabled,
}: {
  readonly stripe: () => Promise<StripeClient>;
  readonly call: BlockCall;
  readonly link: (
    organizationId: string,
    customerId: string,
  ) => AsyncResult<string>;
  readonly linked: (organizationId: string, customerId: string) => void;
  readonly logger: Logger;
  readonly enabled: boolean;
}): { readonly withCustomer: WithCustomer; readonly withParty: WithParty } {
  const replace = (
    organizationId: string,
    previous: string,
    details: CustomerDetails,
  ): AsyncResult<string> =>
    stripeCall(async () =>
      (await stripe()).customers.create(
        customerParams(organizationId, details),
        { idempotencyKey: `customer:${organizationId}:${previous}` },
      ),
    ).andThen(async (created) => {
      const replaced = await call(
        "replace_billing_customer",
        { tenant: organizationId, previous, customer: created.id },
        optionalText,
      );

      if (!replaced.ok) {
        return replaced;
      }

      const current =
        replaced.data === undefined
          ? await link(organizationId, created.id)
          : ok(replaced.data);

      if (!current.ok) {
        return current;
      }

      logger.warn("billing: Stripe has no linked customer; linked a new one", {
        organizationId,
        previousCustomerId: previous,
        customerId: current.data,
        created: current.data === created.id,
      });

      if (current.data === created.id) {
        linked(organizationId, current.data);
      }

      return ok(current.data);
    });

  const attempt = async <T>(
    work: (client: StripeClient) => Promise<T>,
  ): Promise<Attempt<T>> => {
    try {
      return { ok: true, data: await work(await stripe()) };
    } catch (cause) {
      return { ok: false, cause };
    }
  };

  const settle = <T>(done: Attempt<T>): Result<T> =>
    done.ok ? ok(done.data) : err(toDbError(done.cause));

  const withCustomer: WithCustomer = ({
    organizationId,
    customerId,
    details = {},
    work,
  }) =>
    AsyncResult.from(async () => {
      const first = await attempt(async (client) =>
        work(client, customerId, false),
      );

      const gone = first.ok
        ? isDeletedCustomer(first.data, customerId)
        : isMissingCustomer(first.cause, customerId);

      if (!gone || !enabled) {
        return settle(first);
      }

      const replaced = await replace(organizationId, customerId, details);

      if (!replaced.ok) {
        return replaced;
      }

      return settle(
        await attempt(async (client) => work(client, replaced.data, true)),
      );
    });

  const withParty: WithParty = ({ organizationId, party, details, work }) =>
    "customer" in party
      ? withCustomer({
          organizationId,
          customerId: party.customer,
          details,
          work: async (client, customer, retried) =>
            work(client, { customer }, retried),
        })
      : stripeCall(async () => work(await stripe(), party, false));

  return { withCustomer, withParty };
}
