import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.knowledge.options`. */
export type KnowledgeSqlOptions = {
  readonly dimensions?: number;
  readonly type?: string;
  /**
   * `"binary"` indexes one bit per dimension instead of the vector, for a much
   * smaller index, and re-scores candidates on the stored vector. Measure the
   * recall before you choose it. Default `"full"`.
   */
  readonly index?: "full" | "binary";
  /** With `index: "binary"`: candidates per requested row. Default 4. */
  readonly rescore?: number;
  /**
   * The text search configuration of a chunk without a language. Default
   * `"simple"`.
   */
  readonly textSearch?: string;
  /**
   * The text search configurations a chunk may name as its language, such as
   * `["english", "dutch"]`. A chunk is indexed and searched in its own
   * language; `textSearch` is always one of them.
   */
  readonly languages?: readonly string[];
  readonly embedQueue?: string;
  readonly ingestQueue?: string;
  /** Sends pending chunks to an embedding worker with pg_net (ADR 0229). */
  readonly autoEmbed?: boolean;
  /**
   * The order collections rank in: `"desc"` (the default) puts a higher
   * priority first, `"asc"` a lower one, for a priority where 1 comes before 100.
   * Search, `list_knowledge_collections` and the collections page follow it,
   * and a document without a collection ranks last either way.
   */
  readonly priorityDirection?: "asc" | "desc";
  /**
   * `"uuid"` gives each chunk a uuid in the chunks table's `id` column, which
   * search returns as `chunk_id`. The block adds the column to its own table;
   * over yours, map `columns.chunks.id`. Default `"key"`: the document id and
   * idx joined by `#`.
   */
  readonly chunkIds?: "key" | "uuid";
  /**
   * `true` lets a document name the drive node it was made from, in the
   * `driveNode` column (`drive_node_id`): `create_knowledge_document` takes
   * `drive_node_id` and, with the drive block, checks the node is the tenant's.
   * Default `false`.
   */
  readonly driveNodes?: boolean;
  /**
   * Status written by `invalidateEmbeddings`: `"pending"` (default) enqueues
   * documents on the embed queue; `"stale"` applies only to a mapped documents
   * table and leaves reprocessing to the app.
   */
  readonly invalidateStatus?: "pending" | "stale";
  /**
   * Optional JSONB metadata key set to `true` by `invalidateEmbeddings` on
   * affected documents (for example `"platformReembed"`), preserving all other
   * metadata keys. Requires the `metadata` column on the documents table.
   */
  readonly invalidateMetadataFlag?: string;
};

export const knowledgeSqlOptions: BlockOptionsSchema<KnowledgeSqlOptions> =
  blockOptions<KnowledgeSqlOptions>({
    dimensions: option.number({ default: 1536 }),
    type: option.string({ default: "vector" }),
    index: option.string<"full" | "binary">({ default: "full" }),
    rescore: option.number(),
    textSearch: option.string({ default: "simple" }),
    languages: option.strings(),
    embedQueue: option.string({ default: "knowledge_embed" }),
    ingestQueue: option.string({ default: "knowledge_ingest" }),
    autoEmbed: option.boolean({ default: false }),
    priorityDirection: option.string<"asc" | "desc">({ default: "desc" }),
    chunkIds: option.string<"key" | "uuid">({ default: "key" }),
    driveNodes: option.boolean({ default: false }),
    invalidateStatus: option.string<"pending" | "stale">({
      default: "pending",
    }),
    invalidateMetadataFlag: option.string(),
  });
