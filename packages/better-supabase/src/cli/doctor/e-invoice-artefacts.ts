import type { EInvoiceArtefactSet } from "../../e-invoicing/index.ts";
import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { E_INVOICE_ARTEFACTS } from "../../e-invoicing/index.ts";

/** Today as `YYYY-MM-DD` in UTC. */
const today = (): string => new Date().toISOString().slice(0, 10);

/**
 * The artefact sets whose next release is due by `on` while an invoices block
 * keeps its e-invoice delivery tables (BS740).
 */
export function dueArtefacts(
  context: Pick<DoctorContext, "config">,
  on: string,
  sets: Readonly<Record<string, EInvoiceArtefactSet>> = E_INVOICE_ARTEFACTS,
): FindingInput[] {
  const delivering = Object.values(context.config.instances).filter(
    (instance) =>
      instance.block === "invoices" &&
      instance.config.tables?.["eDeliveries"] !== null &&
      instance.config.tables?.["eEndpoints"] !== null,
  );

  if (delivering.length === 0) {
    return [];
  }

  return Object.entries(sets)
    .filter(([, set]) => set.nextDue <= on)
    .map(([key, set]) => ({
      message: `better-supabase checks e-invoices against the ${set.publisher} validation artefacts ${set.version} (published ${set.published}), and ${set.publisher} usually publishes the next set by ${set.nextDue}. Check ${set.url} for a newer set and its mandatory date, upgrade better-supabase once it pins that set, and until then rely on your access point's validator (channelValidator), which follows the network.`,
      target: `e-invoicing.${key}`,
    }));
}

export const E_INVOICE_ARTEFACT_RULES: readonly Rule[] = [
  {
    code: "BS740",
    severity: "warning",
    title: "A newer e-invoice validation artefact set is due",
    description:
      "An invoices block keeps its e-invoice delivery tables, and the date by which OpenPeppol, the Dutch Peppol Authority or KoSIT usually publishes its next validation artefact set (Peppol BIS Billing 3.0, NLCIUS, XRechnung) has passed. Those sets become mandatory on the network about three months after release, and a document the old rules accept can then be refused. Upgrade better-supabase once it pins the newer set (`SPEC_PINS.peppolBisArtefacts`, `SPEC_PINS.nlciusArtefacts`, `SPEC_PINS.xrechnungArtefacts`), and validate with the access point (`channelValidator`) meanwhile.",
    check: (context) => dueArtefacts(context, today()),
  },
];
