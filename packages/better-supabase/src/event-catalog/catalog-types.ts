/** One event of `catalog.generated.ts`. */
export interface CatalogEvent {
  /** The blocks that record it. */
  readonly blocks: readonly string[];
  /** Its data schema, by name in `CATALOG_SCHEMAS`. */
  readonly schema: string;
  /**
   * The collection its subject starts with: `orders` in `orders/<id>`. Unset
   * for an event only a client reports, which the outbox never holds.
   */
  readonly subject?: string;
  /** The version of the data, when it is past 1. */
  readonly version?: number;
  /** Set on an event meant for webhook subscribers. */
  readonly public?: boolean;
}
