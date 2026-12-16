import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `documentLinkPage`, `documentLinkFacets` and `documentLinkCount` accept
 * (ADR 0749). The SQL list function `list_document_links` implements them.
 */
export const documentLinkListSurface: EntityListSurface = {
  sorts: ["createdAt"],
  facets: ["sourceType", "targetType"],
  filters: ["sourceType", "sourceId", "targetType", "targetId", "live", "kind"],
  search: ["sourceId", "targetId"],
};
