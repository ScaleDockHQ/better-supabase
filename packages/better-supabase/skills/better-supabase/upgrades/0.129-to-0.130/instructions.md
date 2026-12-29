---
from: "0.129"
to: "0.130"
breaking:
  block-manifests: "A function under `sharedFunctions` can't call `operation_permission` or `data_lifecycle_credentials`."
  one-hashed-contract: "`gen` writes `contract.json` instead of `generated.meta.js` and `generated.functions.js`, and `gen.serverTables` is gone."
  knowledge-search-gaps: "A knowledge search needs an audience, text search matches any term of a question, and knowledge_search and create_knowledge_collection have longer signatures."
codemods: []
---

# 0.129 to 0.130

## block-manifests

For an app with `sharedFunctions` in its authorization provider, or with an
index or generated column that calls `operation_permission`. That function is
now `stable security definer`, and Postgres allows only `immutable` functions
in an index.

Search your SQL for both names. In a shared function, write the permission key
as a literal or use a `permissionFilters` helper. Change an index or column
before you run `better-supabase upgrade` and generate the migration.

## one-hashed-contract

Remove `gen.serverTables` from `better-supabase.config.ts`; the config check
refuses it. Then run `better-supabase gen` and commit `contract.*` and
`contract.objects.json` beside `generated.ts`.

Imports of `generated.ts` stay the same. Search for direct imports of
`generated.meta` or `generated.functions`: read `schema.meta` and
`schema.meta.functions` instead. A bundler that copies files by name, such as a
Dockerfile or an Edge Function `static_files` list, needs `contract.json` and
`contract.js`.

## knowledge-search-gaps

For apps that use the `knowledge` block, `searchTool` of
`better-supabase/ai-sdk/embeddings`, `createAgentRuntime` with `knowledge`,
or `supabaseMemory` of `better-supabase/eve` with `knowledge`. The type
checker finds every change below except the ones marked "behaviour".

The `knowledge` SQL module moves to version 11, `memory` to 8 and `audit` to
18, so run `better-supabase upgrade`, then generate and apply a migration.
On the block's own tables the knowledge step adds `audience` to
`knowledge_collections` and `context` and `language` to `knowledge_chunks`,
and drops and rebuilds the generated `tsv` column and its index. The rebuild
rewrites the chunks table under a lock, so apply it in a quiet hour on a
large table. Deploy the migration and the new release together: the old
release calls the dropped function signatures.

On a `knowledge_collections` table the app owns, add the column in your own
migration first. The search filters on it, so it cannot be mapped away:

```sql
alter table public.knowledge_collections
  add column audience text not null default 'internal'
  check (audience ~ '^[a-z0-9][a-z0-9_-]{0,49}$');
```

On a `knowledge_chunks` table the app owns, add `context text` and
`language text not null default '<textSearch>'` and build your `tsv` from
both, or map the two columns away and keep one language:

```ts
blocks: [
  {
    block: "knowledge",
    columns: { chunks: { context: null, language: null } },
  },
],
```

### The audience of a search

Search for `knowledge.search(`, `.knowledge.search(`, `searchTool(`,
`knowledge:` inside `createAgentRuntime` and `supabaseMemory(`.

```ts
// Before
await knowledge.search({ organizationId, query });
searchTool(knowledge, organizationId);
createAgentRuntime({ knowledge: { knowledge, organizationId } });
supabaseMemory({ memory, knowledge });

// Now
await knowledge.search({ organizationId, audience: "internal", query });
searchTool(knowledge, organizationId, { audience: "internal" });
createAgentRuntime({
  knowledge: { knowledge, organizationId, options: { audience: "internal" } },
});
supabaseMemory({ memory, knowledge, knowledgeAudience: "internal" });
```

Existing collections become `internal`, and a document outside every
collection counts as `internal`, so `audience: "internal"` returns what the
search returned before. Do not add it blindly to a search that answers
someone outside the organization, such as a customer portal or a public
assistant: give the collections those answers may quote their own audience
and name that one.

```ts
await knowledge.collections
  .update({ collectionId, patch: { audience: "customer" } })
  .orThrow();

await knowledge.search({ organizationId, audience: "customer", query });
```

Decide the audience in server code, never from a value the browser sends.
A search without one fails with `invalid_input` and the hint
`KNOWLEDGE_AUDIENCE_REQUIRED`.

### SQL callers

Search your SQL, RPC calls and tests for `knowledge_search(` and
`create_knowledge_collection(`.

| Before                                                     | Now                                                 |
| ---------------------------------------------------------- | --------------------------------------------------- |
| `knowledge_search(tenant, embedding, text, ...)`           | the same call with `audiences => '{internal}'`      |
| `create_knowledge_collection(tenant, name, ..., priority)` | the same call; `audience => 'customer'` is optional |

`knowledge_search` also takes `min_similarity`, `neighbours` and
`text_weight`. A function of your own that wraps the old signature has to
pass `audiences`.

### Text matching (behaviour)

- The text half of a search matches a chunk that holds any term of the
  question, ranked by how many terms it holds and how close they stand. It
  used to need every term. A text only search therefore returns more hits;
  lower `k` or read fewer of them if you showed all.
- Next to a query embedding, a text match counts only when the chunk holds
  at least half of the terms.
- Quotes, `-` and `or` in a question are words now, not query syntax.
- The text a chunk is embedded from is its `context` and its `content`. A
  chunk without a context keeps its embedding.

### New hit fields

`KnowledgeHit` has `context`, `language`, `source`, `collectionId` and
`similarity`, all `undefined` when they do not apply. A test that compares a
hit with `toEqual` needs them; `toMatchObject` does not.

### Memory and audit

- `memory.archival.search` takes a list of namespaces in `ns`. A single
  namespace works as before.
- Behaviour: audit entries no longer hold `vector`, `halfvec`, `sparsevec`
  and `tsvector` columns, and an update of only such columns leaves no
  entry. Remove them from your `ignore` lists if you like; keeping them does
  no harm. A report that read an embedding from `old_record` or
  `new_record` has to read the table instead.
