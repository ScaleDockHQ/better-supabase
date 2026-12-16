import type { EInvoiceParty } from "better-supabase/e-invoicing";

import { toUbl } from "better-supabase/e-invoicing";

import { bsb } from "../../../../../lib/supabase/server";

/** The example's own company; an app reads it from its organization settings. */
const SELLER: EInvoiceParty = {
  name: "Example B.V.",
  endpoint: { scheme: "0106", id: "12345678" },
  address: {
    street: "Main 1",
    city: "Utrecht",
    postalCode: "3511 AA",
    country: "NL",
  },
  vatId: "NL123456789B01",
  // XRechnung requires a contact with all three; Peppol BIS doesn't.
  contact: {
    name: "Accounts receivable",
    phone: "+31 30 1234567",
    email: "invoices@example.com",
  },
};

const country = (query: URLSearchParams, fallback: string): string =>
  query.get("country") ?? fallback;

/** What the two profiles take from the query, or what is missing. */
function termsOf(query: URLSearchParams) {
  if (query.get("profile") !== "xrechnung-3.0") {
    return {
      profile: "peppol-bis-3" as const,
      address: { country: country(query, "NL") },
    };
  }

  const city = query.get("city");
  const postalCode = query.get("postalCode");
  const buyerReference = query.get("reference");

  return city === null || postalCode === null || buyerReference === null
    ? undefined
    : {
        profile: "xrechnung-3.0" as const,
        address: { country: country(query, "DE"), city, postalCode },
        buyerReference,
      };
}

/**
 * `POST
 * /api/invoices/:id/ubl?scheme=0208&endpoint=0123456789&name=Buyer&country=BE`:
 * issues a draft and returns it as a Peppol BIS Billing 3.0 UBL document, for
 * the app's access point to send. With `profile=xrechnung-3.0` it is a German
 * XRechnung, which also needs the buyer's `city`, `postalCode` and `reference`
 * (the Leitweg-ID of a public buyer).
 */
export const POST = bsb.route<{ id: string }, true>(
  async (request, { db, params }) => {
    const query = new URL(request.url).searchParams;
    const endpoint = query.get("endpoint");

    if (endpoint === null) {
      return Response.json(
        { error: "Pass the buyer's Peppol endpoint" },
        { status: 400 },
      );
    }

    const terms = termsOf(query);

    if (terms === undefined) {
      return Response.json(
        { error: "XRechnung needs city, postalCode and reference" },
        { status: 400 },
      );
    }

    const { address, ...options } = terms;

    const invoice = await db.invoices.issue({ invoiceId: params.id });

    if (!invoice.ok) {
      return invoice;
    }

    const document = toUbl(invoice.data, {
      ...options,
      seller: SELLER,
      buyer: {
        name: query.get("name") ?? invoice.data.title,
        endpoint: { scheme: query.get("scheme") ?? "0088", id: endpoint },
        address,
      },
      payment: { iban: "NL91ABNA0417164300" },
    });

    return new Response(document.xml, {
      headers: {
        "content-type": "application/xml",
        "content-disposition": `attachment; filename="${document.id}.xml"`,
        "cache-control": "no-store",
      },
    });
  },
  { requireTenant: true, permission: "invoices.write" },
);
