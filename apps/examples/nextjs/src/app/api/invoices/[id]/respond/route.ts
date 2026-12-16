import type { InvoiceResponseReasonCode } from "better-supabase/e-invoicing";

import { validate } from "better-supabase";
import { INVOICE_RESPONSE_REASONS } from "better-supabase/e-invoicing";
import * as v from "valibot";

import { accessPoint } from "@/features/e-invoicing/access-point";
import { bsb } from "@/lib/supabase/server";

const isReason = (value: unknown): value is InvoiceResponseReasonCode =>
  typeof value === "string" && Object.hasOwn(INVOICE_RESPONSE_REASONS, value);

const answer = v.object({
  code: v.picklist(["IP", "UQ", "CA", "AP", "RE", "PD"]),
  reasons: v.optional(
    v.array(
      v.object({
        code: v.custom<InvoiceResponseReasonCode>(isReason),
        text: v.optional(v.pipe(v.string(), v.maxLength(500)), ""),
      }),
    ),
    [],
  ),
});

/**
 * `POST /api/invoices/:id/respond`: answers the supplier of a purchase bill
 * that arrived as an e-invoice, such as `{ "code": "RE", "reasons": [{ "code":
 * "PRI", "text": "We agreed on 100 euros" }] }`.
 */
export const POST = bsb.route<{ id: string }, true>(
  async (request, { db, params, tenant }) => {
    const json: unknown = await request.json().catch(() => undefined);
    const body = await validate(answer, json, "answer");

    if (!body.ok) {
      return body;
    }

    const responded = await db.invoices.respondToEInvoice({
      organizationId: tenant,
      invoiceId: params.id,
      channel: accessPoint,
      answer: body.data,
    });

    return responded.ok ? Response.json(responded.data.delivery) : responded;
  },
  { requireTenant: true, permission: "invoices.send" },
);
