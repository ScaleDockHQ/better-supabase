import type { Invoice } from "../blocks/invoices/invoices.ts";
import type { EInvoiceContext, EInvoiceFormat } from "./channel.ts";
import type { EInvoiceParty } from "./party.ts";
import type { UblProfile } from "./profiles.ts";
import type { UblOptions, UblTaxCode } from "./ubl.ts";

import { toUbl } from "./ubl.ts";

/** What `peppolBis3Format` and `xrechnungFormat` ask the app for. */
export interface PeppolBis3FormatOptions {
  /**
   * The seller and the buyer of the invoice, with their Peppol participant ids.
   * The invoices block's `eInvoiceParties` returns them.
   */
  readonly parties: (
    invoice: Invoice,
    context: EInvoiceContext,
  ) =>
    | { readonly seller: EInvoiceParty; readonly buyer: EInvoiceParty }
    | Promise<{
        readonly seller: EInvoiceParty;
        readonly buyer: EInvoiceParty;
      }>;
  /**
   * The tax codes the invoice's lines name, such as the tax block's codes of
   * the organization: each line's VAT category follows from its code's type
   * (`vatCategoryOf`). A line whose category is unknown fails the render.
   */
  readonly taxCodes?: (
    invoice: Invoice,
    context: EInvoiceContext,
  ) => readonly UblTaxCode[] | Promise<readonly UblTaxCode[]>;
  /** The rest of the `toUbl` options, such as `payment` or `attachments`. */
  readonly options?: (
    invoice: Invoice,
    context: EInvoiceContext,
  ) => Omit<UblOptions, "seller" | "buyer" | "profile">;
}

/** The format key of `peppolBis3Format`. */
export const PEPPOL_BIS_3_FORMAT = "peppol-bis-3";

/** The format key of `xrechnungFormat`. */
export const XRECHNUNG_FORMAT = "xrechnung-3.0";

/** Renders an issued invoice or credit note as Peppol BIS Billing 3.0 UBL. */
export function peppolBis3Format(
  config: PeppolBis3FormatOptions,
): EInvoiceFormat {
  return ublFormat(PEPPOL_BIS_3_FORMAT, config);
}

/**
 * Renders an issued invoice or credit note as XRechnung 3.0 UBL, for a German
 * public or business buyer. The invoice's `buyerReference` carries the
 * Leitweg-ID of a public buyer.
 */
export function xrechnungFormat(
  config: PeppolBis3FormatOptions,
): EInvoiceFormat {
  return ublFormat(XRECHNUNG_FORMAT, config);
}

function ublFormat(
  profile: UblProfile,
  config: PeppolBis3FormatOptions,
): EInvoiceFormat {
  return {
    apiVersion: 1,
    key: profile,
    async render(invoice, context) {
      const parties = await config.parties(invoice, context);
      const taxCodes = await config.taxCodes?.(invoice, context);
      const options = config.options?.(invoice, context);

      return toUbl(invoice, {
        ...options,
        profile,
        ...(taxCodes === undefined
          ? {}
          : { taxCodes: [...(options?.taxCodes ?? []), ...taxCodes] }),
        ...parties,
      });
    },
  };
}
