import type { BlockSqlContext } from "./context.ts";
import type { BlockSqlLayout } from "./module-types.ts";
import type { VectorIndexTarget } from "./vector-index.ts";

import { vectorIndexOptions } from "./vector-index.ts";
import { vectorSchemaOf } from "./vector-schema.ts";

/** The most dimensions an hnsw index takes for each type. */
const MAX_DIMENSIONS = { vector: 2000, halfvec: 4000 } as const;

export interface EmbeddingColumn {
  /** The quoted vector type with its dimensions, e.g. `extensions.vector(1536)`. */
  readonly column: string;
  /** The quoted type without dimensions, for function arguments. */
  readonly type: string;
  /** The hnsw operator class for cosine distance. */
  readonly opclass: string;
  /** The cosine distance operator. */
  readonly distance: string;
  readonly dimensions: number;
  /** How the column is indexed, for `nearestSql` and `vectorIndexSql`. */
  readonly target: VectorIndexTarget;
  /** The end of the index name of that kind. */
  readonly indexName: "embedding_idx" | "embedding_bit_idx";
}

/** The embedding column a module's `dimensions` and `type` options describe. */
export function embeddingColumn(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): EmbeddingColumn {
  const vector = vectorSchemaOf(layout);
  const type = ctx.text("type", "vector");

  if (type !== "vector" && type !== "halfvec") {
    throw new TypeError(
      `blocks.${ctx.module}.options.type must be "vector" or "halfvec"`,
    );
  }

  const dimensions = ctx.number("dimensions", 1536);

  if (
    !Number.isInteger(dimensions) ||
    dimensions < 1 ||
    dimensions > MAX_DIMENSIONS[type]
  ) {
    throw new TypeError(
      `blocks.${ctx.module}.options.dimensions must be a whole number from 1 to ${String(MAX_DIMENSIONS[type])} for ${type}`,
    );
  }

  const options = vectorIndexOptions(
    `blocks.${ctx.module}.options`,
    ctx.option("index"),
    ctx.option("rescore"),
  );

  return {
    target: { ...options, vector, distance: "<=>", dimensions },
    indexName:
      options.index === "binary" ? "embedding_bit_idx" : "embedding_idx",
    column: `${vector}.${type}(${String(dimensions)})`,
    type: `${vector}.${type}`,
    opclass: `${vector}.${type}_cosine_ops`,
    distance: `operator(${vector}.<=>)`,
    dimensions,
  };
}
