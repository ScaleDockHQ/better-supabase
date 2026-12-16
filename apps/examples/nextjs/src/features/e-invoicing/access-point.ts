import "server-only";
import type { EInvoiceChannel } from "better-supabase/e-invoicing";

import {
  eInvoiceChannelOf,
  peppolBis3Format,
} from "better-supabase/e-invoicing";
import { econnectChannel } from "better-supabase/e-invoicing/econnect";

import { env } from "@/env";

/**
 * A stand-in access point that accepts every document, for a deployment without
 * eConnect credentials.
 */
const standIn: EInvoiceChannel = eInvoiceChannelOf({
  apiVersion: 1,
  key: "example",
  send: () => Promise.resolve({ messageId: crypto.randomUUID() }),
  respond: () => Promise.resolve(),
});

/** The sandbox party every call acts for, when one is set. */
const partyOf = (party: string | undefined) =>
  party === undefined ? undefined : () => party;

/**
 * The eConnect acceptance sandbox when `ECONNECT_CLIENT_ID` and
 * `ECONNECT_CLIENT_SECRET` are set, else the stand-in. `ECONNECT_PARTY_ID` is
 * the sandbox party (`0106:…`) that `status` and `receive` act for, and
 * `ECONNECT_WEBHOOK_SECRET` the secret of the hook registered for
 * `/api/webhooks/e-invoices`.
 */
export const accessPoint: EInvoiceChannel =
  env.ECONNECT_CLIENT_ID !== undefined &&
  env.ECONNECT_CLIENT_SECRET !== undefined
    ? econnectChannel({
        clientId: env.ECONNECT_CLIENT_ID,
        clientSecret: env.ECONNECT_CLIENT_SECRET,
        environment: "acceptance",
        webhookSecret: env.ECONNECT_WEBHOOK_SECRET,
        partyId: partyOf(env.ECONNECT_PARTY_ID),
      })
    : standIn;

/** Peppol BIS Billing 3.0 with the stored participant ids. */
export const bis3 = peppolBis3Format({
  parties: (invoice, { endpoints }) => ({
    seller: {
      name: "Example B.V.",
      endpoint: endpoints?.seller ?? { scheme: "0106", id: "12345678" },
      address: {
        street: "Kerkstraat 1",
        city: "Utrecht",
        postalCode: "3511 AA",
        country: "NL",
      },
      vatId: "NL123456789B01",
      legalId: { id: "12345678", scheme: "0106" },
    },
    buyer: {
      name: invoice.title,
      endpoint: endpoints?.buyer ?? { scheme: "0088", id: "0000000000000" },
      address: { country: "NL" },
    },
  }),
});
