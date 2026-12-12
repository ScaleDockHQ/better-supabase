import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `subscriptionPage`, `subscriptionFacets` and `subscriptionCount` accept
 * for a subscription (ADR 0749). The manifest declares the same names, and the
 * SQL list function `list_subscriptions` implements them.
 */
export const subscriptionListSurface: EntityListSurface = {
  sorts: ["createdAt", "nextInvoiceDate"],
  facets: ["status", "planId", "inException"],
  filters: ["status", "planId", "partyType", "partyId", "inException"],
  search: ["title"],
};
