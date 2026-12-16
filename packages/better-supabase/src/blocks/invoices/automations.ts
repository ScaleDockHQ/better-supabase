import type { DefaultAutomation } from "../../core/automation.ts";

/**
 * Drafts an invoice for each fulfilled order through `invoices.from_order`.
 * Ships turned off when orders is installed.
 */
export const ORDER_TO_INVOICE: DefaultAutomation = {
  key: "invoices.order_to_invoice",
  name: "Invoice each fulfilled order",
  description:
    "Creates a draft invoice for what the order delivered and no invoice has yet, for the order's buyer.",
  trigger: "order.fulfilled",
  subjectType: "order",
  actions: [{ kind: "invoices.from_order" }],
  enabled: false,
  requires: ["orders"],
};

/** The automations the invoices block ships. */
export const INVOICES_AUTOMATIONS: readonly DefaultAutomation[] = [
  ORDER_TO_INVOICE,
];
