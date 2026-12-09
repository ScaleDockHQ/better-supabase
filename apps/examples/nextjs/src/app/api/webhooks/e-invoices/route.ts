import { eInvoiceWebhook } from "better-supabase/e-invoicing";

import { env } from "@/env";
import { accessPoint } from "@/features/e-invoicing/access-point";
import { bsb } from "@/lib/supabase/server";

/**
 * `POST /api/webhooks/e-invoices`: eConnect's hook. It verifies the HMAC
 * signature and moves each delivery along the log (`pending`, `delivered`,
 * `approved`, `rejected`). A received document is acknowledged and left for a
 * scheduled `receiveEInvoices`. Answers 503 without eConnect credentials.
 */
export async function POST(request: Request): Promise<Response> {
  if (
    accessPoint.webhook === undefined ||
    env.ECONNECT_WEBHOOK_SECRET === undefined
  ) {
    return new Response("e-invoicing is not configured", { status: 503 });
  }

  const handle = eInvoiceWebhook({
    channel: accessPoint,
    invoices: bsb.admin().invoices,
  });

  return handle(request);
}
