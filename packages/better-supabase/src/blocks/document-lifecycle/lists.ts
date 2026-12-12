import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `lifecycleDocumentPage`, `lifecycleDocumentFacets` and
 * `lifecycleDocumentCount` accept (ADR 0749). The SQL list function
 * `list_lifecycle_documents` implements them.
 */
export const lifecycleDocumentListSurface: EntityListSurface = {
  sorts: ["createdAt"],
  facets: ["documentType", "docstatus"],
  filters: ["documentType", "docstatus", "amendedFrom"],
  search: ["name"],
};
