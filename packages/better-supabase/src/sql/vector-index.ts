/** How an embedding column is indexed. */
export interface VectorIndexOptions {
  /**
   * `full` (the default) indexes the vector as it is stored. `binary` indexes
   * one bit per dimension and re-scores the nearest candidates on the stored
   * vector.
   */
  readonly index?: "full" | "binary";
  /**
   * With `index: "binary"`: how many candidates the bit index supplies per
   * requested row, 1 to 100. Default 4.
   */
  readonly rescore?: number;
}

export interface VectorIndexTarget extends VectorIndexOptions {
  /** The quoted schema pgvector is in. */
  readonly vector: string;
  /** The distance operator without its schema, such as `<=>`. */
  readonly distance: string;
  readonly dimensions: number;
}

/** The most candidates one search re-scores. */
const MAX_CANDIDATES = 4000;

/** Checks `index` and `rescore` of the config entry named by `where`. */
export function vectorIndexOptions(
  where: string,
  index: unknown,
  rescore: unknown,
): { readonly index: "full" | "binary"; readonly rescore: number } {
  if (index !== undefined && index !== "full" && index !== "binary") {
    throw new TypeError(`${where}.index must be "full" or "binary"`);
  }

  if (rescore !== undefined && index !== "binary") {
    throw new TypeError(`${where}.rescore needs index: "binary"`);
  }

  if (
    rescore !== undefined &&
    (typeof rescore !== "number" ||
      !Number.isInteger(rescore) ||
      rescore < 1 ||
      rescore > 100)
  ) {
    throw new TypeError(
      `${where}.rescore must be a whole number from 1 to 100`,
    );
  }

  return { index: index ?? "full", rescore: rescore ?? 4 };
}

/** The bits of a vector, as the index and the query have to write them. */
const bits = (target: VectorIndexTarget, vector: string): string =>
  `${target.vector}.binary_quantize(${vector})::bit(${String(target.dimensions)})`;

/**
 * The hnsw index of an embedding column: `fullName` over the vector, or
 * `binaryName` over its bits. A layout that applies files in order also drops
 * the index of the other kind, after the new one exists; a declarative schema
 * leaves that to its diff.
 */
export function vectorIndexSql(
  target: VectorIndexTarget,
  input: {
    readonly table: string;
    /** The quoted column. */
    readonly column: string;
    readonly opclass: string;
    readonly fullName: string;
    readonly binaryName: string;
    /** The table's quoted schema, to drop the index of the other kind. */
    readonly dropFrom?: string | undefined;
  },
): string {
  const binary = target.index === "binary";

  const create = binary
    ? `create index if not exists ${input.binaryName} on ${input.table} using hnsw ((${bits(target, input.column)}) ${target.vector}.bit_hamming_ops);`
    : `create index if not exists ${input.fullName} on ${input.table} using hnsw (${input.column} ${input.opclass});`;

  return input.dropFrom === undefined
    ? create
    : `${create}\ndrop index if exists ${input.dropFrom}.${binary ? input.fullName : input.binaryName};`;
}

/**
 * The rows of one table nearest to `query`, with their `distance`. With a
 * binary index it takes `limit * rescore` rows by Hamming distance and orders
 * those by the real one.
 */
export function nearestSql(
  target: VectorIndexTarget,
  input: {
    /** The columns to return, as `expression as name`. */
    readonly columns: readonly (readonly [expression: string, name: string])[];
    readonly from: string;
    /** The quoted column with its alias, such as `t."embedding"`. */
    readonly column: string;
    readonly query: string;
    readonly where: string;
    readonly limit: string;
  },
): string {
  const operator = `operator(${target.vector}.${target.distance})`;

  const columns = input.columns.map(
    ([expression, name]) => `${expression} as ${name}`,
  );

  if (target.index !== "binary") {
    return `select ${[...columns, `${input.column} ${operator} ${input.query} as distance`].join(", ")}
    from ${input.from}
    where ${input.where}
    order by ${input.column} ${operator} ${input.query}
    limit ${input.limit}`;
  }

  const names = input.columns.map(([, name]) => `n.${name}`);

  return `select ${[...names, `n.stored_vector ${operator} ${input.query} as distance`].join(", ")}
    from (
      select ${[...columns, `${input.column} as stored_vector`].join(", ")}
      from ${input.from}
      where ${input.where}
      order by (${bits(target, input.column)}) operator(${target.vector}.<~>) ${bits(target, input.query)}
      limit least((${input.limit}) * ${String(target.rescore ?? 4)}, ${String(MAX_CANDIDATES)})
    ) n
    order by n.stored_vector ${operator} ${input.query}
    limit ${input.limit}`;
}

/**
 * `set` raises or lowers `hnsw.ef_search` for one call when `argument` is
 * given, and `restore` puts it back, so the rest of the caller's transaction
 * keeps its own setting. pgvector takes 1 to 1000.
 */
export function efSearchSql(argument: string): {
  readonly declare: string;
  readonly set: string;
  readonly restore: string;
} {
  return {
    declare: "v_ef_search text := current_setting('hnsw.ef_search', true);",
    set: `if ${argument} is not null then
    perform set_config('hnsw.ef_search', least(greatest(${argument}, 1), 1000)::text, true);
  end if;`,
    restore: `if ${argument} is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;`,
  };
}
