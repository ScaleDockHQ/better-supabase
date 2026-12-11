import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `paymentPage`, `paymentFacets` and `paymentCount` accept (ADR 0749). The
 * manifest declares the same names, and the SQL list function `list_payments`
 * implements them.
 */
export const paymentListSurface: EntityListSurface = {
  sorts: ["createdAt"],
  facets: ["status", "provider"],
  filters: ["status", "provider", "subjectType", "subjectId"],
  search: ["reference", "description"],
};
