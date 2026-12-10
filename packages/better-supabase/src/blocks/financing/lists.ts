import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `financingAgreementPage`, `financingAgreementFacets` and
 * `financingAgreementCount` accept (ADR 0749). The manifest declares the same
 * names, and the SQL list function `list_financing_agreements` implements
 * them.
 */
export const financingAgreementListSurface: EntityListSurface = {
  sorts: ["startsOn", "createdAt"],
  facets: ["status", "kind"],
  filters: ["status", "kind", "assetId", "partyType", "partyId"],
  search: ["title"],
};
