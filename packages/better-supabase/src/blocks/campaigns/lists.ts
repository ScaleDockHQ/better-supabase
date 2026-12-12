import type { EntityListSurface } from "../../core/entity-list.ts";

/**
 * What `page`, `facets` and `count` accept for a campaign (ADR 0749). The
 * manifest declares the same names, and the SQL list function `page_campaigns`
 * implements them.
 */
export const campaignListSurface: EntityListSurface = {
  sorts: ["createdAt", "name", "launchedAt"],
  facets: ["status", "channel"],
  filters: ["status", "channel"],
  search: ["name", "key"],
};
