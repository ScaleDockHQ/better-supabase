import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `page`, `facets` and `count` accept for a call (ADR 0749). The manifest
 * declares the same names, and the SQL list function `page_calls` implements
 * them. `callDirection` filters the direction of the call; `direction` is the
 * sort direction.
 */
export const callListSurface: EntityListSurface = {
  sorts: ["startedAt", "durationSeconds"],
  facets: ["status", "direction"],
  filters: ["callDirection", "status", "subjectType", "subjectId"],
  search: ["fromNumber", "toNumber", "summary"],
};
