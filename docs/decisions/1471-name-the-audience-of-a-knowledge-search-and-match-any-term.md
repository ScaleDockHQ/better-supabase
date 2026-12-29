# 1471: Name the audience of a knowledge search and match any term

- Status: accepted
- Date: 2026-12-29
- Summary: A knowledge search names the audiences it answers for and SQL enforces them for every caller; text search matches any term per chunk language, hits carry the similarity with an optional floor, text weight, neighbours and chunk context; memory searches a list of namespaces; audit rows leave vectors out

## Context

An app that answers customers from the knowledge block had to write its own
search function, for six reasons.

1. `knowledge_search` parsed the question with `websearch_to_tsquery`, which
   wants every term in one chunk. A question is a sentence, so the text half
   found little, and the one `textSearch` configuration stemmed every chunk
   as one language.
2. A hit carried only the fused rank score. Nothing told a caller how close
   the hit was, so a question without an answer returned the nearest
   unrelated chunks.
3. Row level security decides what a member reads. An assistant that answers
   a customer runs as a member or as the service role, both of which read the
   staff handbook. Nothing kept an internal document out of a customer
   answer.
4. A chunk cut from the middle of a page lost its subject, and a hit came
   without the chunks around it.
5. `memory_search` read one namespace, so an agent that recalls the user's
   and the organization's memory searched twice and merged two rankings.
6. An audited table with an embedding wrote the whole vector into each audit
   row unless the app listed the column in `ignore`.

The evaluation set behind the numbers below has 111 chunks in English, Dutch
and German and 48 questions, 6 of which have no answer in the set, embedded
with a model of 1,536 dimensions. Recall is the share of the 42 answerable
questions with the right chunk in the first five hits, and MRR is the mean
of `1 / rank` of that chunk. Every run has a similarity floor of 0.52 and
`k` 8.

| Search                          | Recall at 5 | MRR   |
| ------------------------------- | ----------- | ----- |
| Text only, any term             | 0.738       | 0.712 |
| Vector only                     | 1.000       | 0.984 |
| Rank fusion, any term           | 1.000       | 0.944 |
| Rank fusion, half of the terms  | 1.000       | 0.960 |
| Rank fusion, text rank weighted | 1.000       | 0.960 |
| Score fusion, weight 0.02 - 0.2 | 1.000       | 0.984 |
| Score fusion, weight 0.3        | 1.000       | 0.960 |

## Decision

**Audience.** `knowledge_collections` gets `audience text not null default
'internal'`, a lowercase slug (`knowledge-collections.ts`). `knowledge_search`
takes `audiences text[]` and reads a document only when its collection has
one of them; a document outside every collection counts as `internal`. The
function raises `KNOWLEDGE_AUDIENCE_REQUIRED` when the list is null or
empty, and the TypeScript client returns the same hint before it calls. The
filter is part of the function body, and the function stays `security
invoker`. A member therefore reads what row level security allows and the
audience allows, and the service role, which skips row level security,
still reads one audience. `collections` narrows the search and never widens
it. Audiences have no order: a search names each one it may quote.
`searchTool`, `createAgentRuntime` and `supabaseMemory` take the audience as
a required option, so no caller gets a default.

**Text matching.** `knowledge-text-search.ts` builds the query in SQL: the
question is split into words, words with a quote or a backslash and stop
words are dropped, and the rest become one "or" query per configured
language. A chunk has a `language` (default `textSearch`, one of the new
`languages` option) and its generated `tsv` uses that configuration through
an immutable `case`. A chunk matches the query of its own language. It ranks
by `ts_rank_cd` with length normalisation, and next to a query embedding it
needs at least half of the terms.

**Similarity.** A hit carries `similarity`, `1 - cosine distance`, when the
chunk has a vector of the query's model. `min_similarity` drops hits whose
similarity is known and below it, before `k`. The similarity goes to every
caller, because a caller who reads a chunk can already read its `embedding`
column.

**Fusion.** Reciprocal rank fusion stays the default. `text_weight` switches
to `similarity + text_weight * share`, with `share` the part of the terms a
chunk holds. It is null by default because its useful range, like the floor,
depends on the embedding model.

**Neighbours and context.** `neighbours` (0 to 5) adds the chunks before and
after each hit. A chunk has a `context` that is embedded and indexed with
the content; the embedding hash covers both. `createKnowledge` takes
`prepareChunks`, which runs on every ingest path after the document exists,
and `headingContext` is the built-in one.

**Memory.** `memory_search` takes `ns` as one namespace or a list of up to 20. Each is checked as a single one was, all share the `tenant` argument,
and the service role may name one `owner_id` per search.

**Audit.** `audit-entry.ts` adds `better_supabase.audit_vector_columns` of
the table to the ignore list when a trigger runs, so `vector`, `halfvec`,
`sparsevec` and `tsvector` columns are left out for existing registrations,
declarative triggers and later columns.

The knowledge module is at version 11 (`knowledge-upgrades.ts` adds the
columns and rebuilds `tsv`), memory at 8 and audit at 18.

## Alternatives considered

- **Audience as a visibility value or a grant.** Visibility and grants answer
  who may find a collection. A customer assistant runs as someone who may
  find everything, so a second, independent attribute is needed.
- **Default the audience to `internal`.** A search that forgets the audience
  would then leak the handbook the day a customer route is added. A required
  argument costs existing apps one line and fails closed.
- **A hierarchy (`internal` includes `customer`).** It saves staff searches
  one array element and makes every new audience a decision about order.
- **`security definer` search to enforce the audience.** It would drop row
  level security, which the search relies on for scopes and grants.
- **`websearch_to_tsquery` with `or`.** It reads quotes and `-` as operators,
  so a pasted sentence changes meaning, and it gives no term count.
- **A language on the document.** Documents mix languages, and mapped
  document tables differ more than chunk tables. `prepareChunks` receives
  the document and sets the chunk language from it.
- **Score fusion as the default.** It has the best MRR here, equal to vector
  only, but the weight is on the scale of one model's similarities. Rank
  fusion needs no scale, so it stays the default and the weight is opt-in.
- **Weighted rank fusion.** Halving the text rank's weight left the MRR at
  0.960: the damage comes from the first text rank, not from its weight.
- **An opt-out for vectors in audit rows.** No report reads a 1,536-number
  array from an audit row, and the table holds the current value.

## Consequences

Apps pass `audience` to every knowledge search; the 0.128 to 0.129 upgrade
step lists the call sites. A text only search returns more hits than before.
The rebuild of `tsv` rewrites the chunks table once.

Text only search is weaker than vectors on this set (0.738 against 1.000),
which is expected for paraphrased questions; it is there for exact terms
and for chunks that have no vector yet. A chunk without a vector has no
similarity, so the floor does not drop it.

Generic `vector-search` tables and the text half of `memory_search` still
match every term. The audit update trigger's `WHEN` clause does not know the
vector columns, so an update of only a vector fires the trigger and writes
nothing; name the column in `ignore` to skip the call too. We would revisit
the default fusion when a second model shows the same weight range.
