import type { ListParams } from "../ir/args.ts";
import type { AnyModels } from "../schema/types.ts";

/** `db.$search(table, args)`: the `k` rows nearest to `vector`. */
export type TextSearchParams<M extends AnyModels, T extends keyof M> = Pick<
  ListParams<M, T>,
  "select" | "include" | "where" | "signal"
> & {
  /**
   * The query embedding, as numbers or pgvector text (`'[0.1,0.2]'`). Leave it
   * out (or pass `null`) with `text` on a `hybrid` entry to rank by full-text
   * search alone, such as when the embedding call failed.
   */
  readonly vector?: readonly number[] | string | null;
  /** Rows to return. Defaults to 10. */
  readonly k?: number;
  /**
   * Values for the entry's `prefilter` columns, applied before ranking: a value
   * or a list (`null` matches a null column).
   */
  readonly filter?: Readonly<Record<string, unknown>>;
  /** The text query a `hybrid` entry ranks with full-text search. */
  readonly text?: string;
  /**
   * `hnsw.ef_search` for this search, 1 to 1000 (pgvector's default is 40). A
   * higher value finds more of the true neighbours and takes longer.
   */
  readonly efSearch?: number;
  /**
   * Embedding model name for entries configured with `modelColumn`. Required on
   * vector queries for those entries.
   */
  readonly model?: string;
  /** Adds `$score` to each row: the entry's similarity, fused and boosted. */
  readonly score?: boolean;
};

/** What `db.$search` adds to each row with `score: true`. */
export type SearchScore<A> = A extends { readonly score: true }
  ? { readonly $score: number }
  : unknown;

export interface SearchInput {
  readonly vector?: readonly number[] | string | null;
  readonly k?: number;
  readonly filter?: Readonly<Record<string, unknown>>;
  readonly text?: string;
  readonly efSearch?: number;
  readonly model?: string;
  readonly score?: boolean;
  readonly select?: readonly string[];
  readonly include?: Readonly<Record<string, unknown>>;
  readonly where?: unknown;
  readonly signal?: AbortSignal;
}

/** Pgvector's text form, or `undefined` for anything that isn't a finite vector. */
export function vectorLiteral(
  vector: readonly number[] | string,
): string | undefined {
  if (typeof vector === "string") {
    return /^\[[^\]]+\]$/.test(vector.trim()) ? vector.trim() : undefined;
  }

  if (vector.length === 0 || !vector.every(Number.isFinite)) {
    return undefined;
  }

  return `[${vector.join(",")}]`;
}
