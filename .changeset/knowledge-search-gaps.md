---
"better-supabase": minor
---

Breaking: a knowledge search names the audience it answers for, and the knowledge, memory and audit blocks close six retrieval gaps.

Knowledge (`better-supabase/blocks/knowledge`, SQL module version 11):

- Breaking: `knowledge.search` needs `audience`, one audience or several. A collection has an `audience` (`internal` by default, a lowercase slug such as `customer`), a document outside every collection counts as `internal`, and `knowledge_search` reads only the collections of the audiences the search names. The filter is in SQL and applies to every caller, the service role included, next to row level security. A search without an audience fails with `KNOWLEDGE_AUDIENCE_REQUIRED`, and naming `collections` does not read past the audience.
- Breaking: `searchTool(knowledge, organizationId, options)` of `better-supabase/ai-sdk/embeddings` needs `options.audience`, `createAgentRuntime({ knowledge })` needs `knowledge.options.audience`, and `supabaseMemory({ knowledge })` of `better-supabase/eve` needs `knowledgeAudience`.
- Breaking: the text half of a search matches a chunk that holds any term of the question and ranks by how many it holds, instead of every term. Next to a query embedding a text match needs at least half of the terms. Operators and quotes in a question are read as words.
- Breaking: `knowledge_search` has four more arguments (`audiences`, `min_similarity`, `neighbours`, `text_weight`) and `create_knowledge_collection` has `audience`; the shorter signatures are dropped.
- A chunk has a `language`, the text search configuration its `tsv` is built with. The new `languages` option lists the configurations next to `textSearch`, and a question is parsed once per language and matched with the parse of each chunk's own. A language outside the list fails with `KNOWLEDGE_LANGUAGE`.
- A hit carries `similarity`, the cosine similarity of its vector to the question, next to the fused `score`, and `context`, `language`, `source` and `collectionId`. `minSimilarity` drops the hits under a floor before `k` applies, so a question without an answer returns no hit.
- `textWeight` fuses by score (`similarity + textWeight * share of terms held`) instead of by rank, which keeps a closer vector ahead of the best text match. On our evaluation set of 48 questions rank fusion has an MRR of 0.960 and a text weight from 0.02 to 0.2 has 0.984, both with a recall of 1.000 in the first five hits.
- `neighbours` adds up to five chunks before and after each hit, from the same document.
- A chunk has a `context`, a short prefix that is embedded and indexed with the content and returned next to it. `prepareChunks` on `createKnowledge` sets it (and the language) before the chunks are written, in `ingest.text`, `ingest.file` and `ingestJob()`, and `headingContext` fills it with the document title and the nearest heading.

Memory (`better-supabase/blocks/memory`, SQL module version 8):

- `memory.archival.search` takes a list of up to 20 namespaces in `ns` and searches them as one set, such as the user's own and the organization's. Every namespace is checked as before, all of them belong to the one tenant of the call, and the service role may name one user per search. An empty list fails with `MEMORY_NAMESPACE`.

Audit (SQL module version 18):

- Audit entries leave out every `vector`, `halfvec`, `sparsevec` and `tsvector` column of a table, without an `ignore` list, for row and statement triggers and for columns added after the table was registered. An update that changes only such columns leaves no entry. `better_supabase.audit_vector_columns(regclass)` lists the columns.

To migrate, run `better-supabase upgrade`, then generate and apply a migration, and pass `audience` to every knowledge search. The upgrade guide has the steps.
