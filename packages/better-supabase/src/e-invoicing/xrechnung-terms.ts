import type { EInvoiceAddress, EInvoiceParty } from "./party.ts";

/** The parts of `toUbl`'s options that XRechnung's `BR-DE` rules read. */
interface XrechnungSource {
  readonly seller: EInvoiceParty;
  readonly buyer: EInvoiceParty;
  readonly delivery?: { readonly location?: EInvoiceAddress };
  readonly payment?: { readonly iban?: string };
  readonly attachments?: readonly (
    | { readonly filename: string }
    | { readonly uri: string }
  )[];
}

const filled = (value: string | undefined): boolean =>
  value !== undefined && value.trim() !== "";

/**
 * Refuses an XRechnung without a term its `BR-DE` rules require, naming each
 * one, since a German receiver rejects the document otherwise.
 */
export function requireXrechnungTerms(
  options: XrechnungSource,
  buyerReference: string | undefined,
  paymentCode: string | undefined,
): void {
  const { seller, buyer, delivery, payment } = options;
  const location = delivery?.location;
  const transfer = paymentCode === "30" || paymentCode === "58";

  const filenames = (options.attachments ?? []).flatMap((item) =>
    "filename" in item ? [item.filename] : [],
  );

  const required: readonly (readonly [string, string, boolean])[] = [
    ["BR-DE-1", "payment (payment instructions)", paymentCode !== undefined],
    ["BR-DE-3", "seller.address.city", filled(seller.address.city)],
    ["BR-DE-4", "seller.address.postalCode", filled(seller.address.postalCode)],
    ["BR-DE-5", "seller.contact.name", filled(seller.contact?.name)],
    ["BR-DE-6", "seller.contact.phone", filled(seller.contact?.phone)],
    ["BR-DE-7", "seller.contact.email", filled(seller.contact?.email)],
    ["BR-DE-8", "buyer.address.city", filled(buyer.address.city)],
    ["BR-DE-9", "buyer.address.postalCode", filled(buyer.address.postalCode)],
    [
      "BR-DE-10",
      "delivery.location.city",
      location === undefined || filled(location.city),
    ],
    [
      "BR-DE-11",
      "delivery.location.postalCode",
      location === undefined || filled(location.postalCode),
    ],
    [
      "BR-DE-15",
      "buyerReference (the Leitweg-ID of a public buyer)",
      filled(buyerReference),
    ],
    [
      "BR-DE-22",
      "a unique filename per attachment",
      new Set(filenames).size === filenames.length,
    ],
    [
      "BR-DE-23-a",
      "payment.iban for a credit transfer",
      !transfer || filled(payment?.iban),
    ],
  ];

  const missing = required
    .filter(([, , present]) => !present)
    .map(([rule, field]) => `${field} (${rule})`);

  if (missing.length > 0) {
    throw new TypeError(`toUbl: XRechnung needs ${missing.join(", ")}`);
  }
}
