# 1430: Index vectors by bit and measure the recall

- Status: accepted
- Date: 2026-12-15
- Summary: `index: "binary"` stores one bit per dimension and re-scores, and `recallProbe` measures what it costs

## Context

An HNSW index keeps each vector in full, so 50,000 vectors of 1,536 dimensions
take 391 MB. The index answers fast only while it fits in memory. pgvector can
index `binary_quantize(embedding)` instead, which took 24 MB for the same rows,
and order the candidates again by the stored vector.

An approximate index can also miss rows, and nothing in the library showed how
many. A timing run for this change found another problem: `knowledge_search`
read its document filter from a materialized common table expression. That hid the
row count from the planner, which then sorted every chunk and never used the
index. At 50,000 chunks a search took 123 ms.

## Decision

`knowledge`, `memory`, `appTables.<name>.embedding` and `vectorSearch` entries
take `index: "binary"` and `rescore`. The default stays `full`. One helper, `src/sql/vector-index.ts`, writes
the index and the query for all four, because Postgres uses an expression index
only when both write the same expression.

`rescore` defaults to 4. With it the recall on clustered vectors was 99.8% or
more, against 95% without re-scoring. 10 made no
measurable difference there.

`knowledge_search` and the `vectorSearch` functions take `ef_search` for one
call and restore the caller's setting. Memory has no such setting, because a
search reads the facts of one person and those are compared exactly.

`probe_knowledge_recall` compares the index with an exact search over a sample of
stored chunks. It reports whether Postgres used the index, because an exact plan
has a recall of 100% that says nothing about the index.

`knowledge_search` repeats the document filter inside the vector query. The
search then took 2.3 ms with the full index and 2.9 ms with the binary one.

An index over every tenant's rows gives up after `hnsw.max_scan_tuples` rows. In
a table of 110,320 chunks, a filter that kept 60 chunks far from the query got 2
of 8 results, and an organization of 10,000 got 5 of 8. So all four searches
compare every row when the caller's set has at most `EXACT_SET_SIZE` (10,000)
rows, and when the index returns too few. They count at most 10,001 rows, or add
up `chunk_count`, so the count stays small for a large tenant. Comparing 10,000
vectors took 47 to 84 ms. Above that size a set far from the query can still lose
results. Forced through either index, 10,000 such chunks had a recall of 70% at
`k: 8`, and 85% with four times the candidates.

The numbers come from generated vectors, which the docs say. Random
vectors gave 17% to 43% with the full index and 12% to 18% with the binary one,
so the docs tell people to measure their own.

## Alternatives considered

- Raise `hnsw.max_scan_tuples`. It did not change the recall we measured, and
  every search would pay for it.
- Leave the choice to the planner. It picked the index for the small sets above,
  with fresh statistics.
- `halfvec` only. It halves the index, and the option already exists. Bits make
  it 16 times smaller.
- Make `binary` the default from a number of dimensions. It would rebuild an
  index on upgrade and change results without anyone asking for it.
- IVFFlat or a separate vector store. The first needs a rebuild as the data
  grows, and the second loses row level security.
