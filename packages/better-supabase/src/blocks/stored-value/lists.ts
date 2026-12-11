import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `walletPage`, `walletFacets` and `walletCount` accept for a wallet (ADR
 * 0749). The manifest declares the same names, and the SQL list function
 * `list_value_wallets` implements them.
 */
export const valueWalletListSurface: EntityListSurface = {
  sorts: ["createdAt"],
  facets: ["kind", "unit", "status"],
  filters: ["kind", "unit", "status", "partyType", "partyId"],
  search: ["name"],
};
