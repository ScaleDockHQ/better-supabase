import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `rentalPage`, `rentalFacets` and `rentalCount` accept for a rental (ADR
 * 0749). The manifest declares the same names, and the SQL list function
 * `list_rentals` implements them.
 */
export const rentalListSurface: EntityListSurface = {
  sorts: ["startsAt", "createdAt"],
  facets: ["status", "kind", "assetId"],
  filters: ["status", "kind", "assetId", "partyType", "partyId"],
  search: ["title"],
};
