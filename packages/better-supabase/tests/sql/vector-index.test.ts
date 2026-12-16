import { describe, expect, it } from "vitest";

import type { VectorIndexTarget } from "../../src/sql/vector-index.ts";

import {
  efSearchSql,
  EXACT_SET_SIZE,
  nearestHitsSql,
  nearestSql,
  vectorIndexOptions,
  vectorIndexSql,
} from "../../src/sql/vector-index.ts";

const full: VectorIndexTarget = {
  vector: '"extensions"',
  distance: "<=>",
  dimensions: 1536,
};

const binary: VectorIndexTarget = { ...full, index: "binary", rescore: 4 };

const index = {
  table: '"app"."chunks"',
  column: '"embedding"',
  opclass: '"extensions".vector_cosine_ops',
  fullName: "chunks_embedding_idx",
  binaryName: "chunks_embedding_bit_idx",
};

const query = {
  columns: [["t.id", "id"]],
  from: '"app"."chunks" t',
  column: 't."embedding"',
  query: "q",
  where: "true",
  limit: "k",
} as const;

describe("vectorIndexOptions", () => {
  it("defaults to the full vector", () => {
    expect(vectorIndexOptions("x", undefined, undefined)).toEqual({
      index: "full",
      rescore: 4,
    });
    expect(vectorIndexOptions("x", "binary", 8)).toEqual({
      index: "binary",
      rescore: 8,
    });
  });

  it("refuses another index, and a rescore it can't use", () => {
    expect(() => vectorIndexOptions("x", "bit", undefined)).toThrow(
      'x.index must be "full" or "binary"',
    );
    expect(() => vectorIndexOptions("x", undefined, 4)).toThrow(
      'x.rescore needs index: "binary"',
    );

    for (const rescore of [0, 101, 1.5, "4"]) {
      expect(() => vectorIndexOptions("x", "binary", rescore)).toThrow(
        "x.rescore must be a whole number from 1 to 100",
      );
    }
  });
});

describe("vectorIndexSql", () => {
  it("indexes the vector or its bits", () => {
    expect(vectorIndexSql(full, index)).toBe(
      'create index if not exists chunks_embedding_idx on "app"."chunks" using hnsw ("embedding" "extensions".vector_cosine_ops);',
    );
    expect(vectorIndexSql(binary, index)).toBe(
      'create index if not exists chunks_embedding_bit_idx on "app"."chunks" using hnsw (("extensions".binary_quantize("embedding")::bit(1536)) "extensions".bit_hamming_ops);',
    );
  });

  it("drops the other index only after it made the new one", () => {
    expect(
      vectorIndexSql(binary, { ...index, dropFrom: '"app"' }).split("\n")[1],
    ).toBe('drop index if exists "app".chunks_embedding_idx;');
    expect(
      vectorIndexSql(full, { ...index, dropFrom: '"app"' }).split("\n")[1],
    ).toBe('drop index if exists "app".chunks_embedding_bit_idx;');
  });
});

describe("nearestSql", () => {
  it("orders by the stored vector alone for a full index", () => {
    const sql = nearestSql(full, query);

    expect(sql).toContain(
      'order by t."embedding" operator("extensions".<=>) q',
    );
    expect(sql).not.toContain("binary_quantize");
  });

  it("takes more candidates by bits and orders them by the stored vector", () => {
    const sql = nearestSql(binary, query);

    expect(sql).toContain(
      'order by ("extensions".binary_quantize(t."embedding")::bit(1536)) operator("extensions".<~>) "extensions".binary_quantize(q)::bit(1536)',
    );
    expect(sql).toContain("limit least((k) * 4, 4000)");
    expect(sql.trimEnd().endsWith("limit k")).toBe(true);
    expect(sql.indexOf("<~>")).toBeLessThan(
      sql.lastIndexOf('order by n.stored_vector operator("extensions".<=>) q'),
    );
  });
});

describe("nearestHitsSql", () => {
  it("uses the index for a large set only, and compares every row when it finds too few", () => {
    const [indexed, exact] = nearestHitsSql(full, query).split(
      "vector_hits as materialized",
    );

    expect(EXACT_SET_SIZE).toBe(10_000);
    expect(indexed).toContain(
      'select count(*) from (select 1 from "app"."chunks" t where true limit 10001) s) > 10000',
    );
    expect(exact).toContain(
      "select * from index_hits where (select count(*) from index_hits) >= k",
    );
    // `+ 0` keeps the index out of the exact search.
    expect(exact).toContain(
      'order by (t."embedding" operator("extensions".<=>) q) + 0',
    );
    expect(exact).toContain("where (select count(*) from index_hits) < k");
  });

  it("takes a known size, and another filter for the exact search", () => {
    const sql = nearestHitsSql(binary, {
      ...query,
      setSize: "v_size",
      exactWhere: "t.doc = any(v_docs)",
    });

    expect(sql).toContain("and v_size > 10000");
    expect(sql.match(/t\.doc = any\(v_docs\)/gu)).toHaveLength(1);
    expect(sql).toContain("<~>");
  });
});

describe("efSearchSql", () => {
  it("bounds the value and puts the old one back", () => {
    const sql = efSearchSql("f.ef_search");

    expect(sql.set).toContain("least(greatest(f.ef_search, 1), 1000)");
    expect(sql.restore).toContain("coalesce(nullif(v_ef_search, ''), '40')");
  });
});
