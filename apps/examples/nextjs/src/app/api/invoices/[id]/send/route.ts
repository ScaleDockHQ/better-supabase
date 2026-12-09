import { channelValidator } from "better-supabase/e-invoicing";

import { accessPoint, bis3 } from "@/features/e-invoicing/access-point";

import { bsb } from "../../../../../lib/supabase/server";

/**
 * `POST /api/invoices/:id/send`: issues a draft, sends it to its buyer's
 * participant id and logs the delivery: `ready`, then `queued` once the access
 * point took it. With eConnect configured the access point validates the
 * document first. The buyer's company needs an id set with
 * `db.invoices.setEInvoiceEndpoint`.
 */
export const POST = bsb.route<{ id: string }, true>(
  async (_request, { db, params }) => {
    const invoice = await db.invoices.issue({ invoiceId: params.id });

    if (!invoice.ok) {
      return invoice;
    }

    const sent = await db.invoices.sendEInvoice({
      invoice: invoice.data,
      format: bis3,
      channel: accessPoint,
      validator:
        accessPoint.validate === undefined
          ? undefined
          : channelValidator(accessPoint),
    });

    return sent.ok ? Response.json(sent.data.delivery) : sent;
  },
  { requireTenant: true, permission: "invoices.send" },
);
