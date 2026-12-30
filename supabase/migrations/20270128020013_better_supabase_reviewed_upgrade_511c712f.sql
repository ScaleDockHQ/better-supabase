-- @bsb-migration reviewed_upgrade 0.128.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed
-- knowledge_chunks.tsv is a generated column, so the upgrade drops it and adds
-- it with the new expression; its index follows. The fixture's table is small.
-- squawk-ignore-file ban-drop-column, adding-field-with-default, require-concurrent-index-creation

-- knowledge: version 10 to 11. knowledge_search names the audiences it answers for: knowledge_collections gains audience (a lowercase slug, default internal), only collections with a named audience are read, a document outside any collection counts as internal, and a search without audiences fails with KNOWLEDGE_AUDIENCE_REQUIRED. The text half matches any term of the query in each chunk's language (knowledge_chunks.language, one of options.languages) and, with a query embedding, needs at least half of the terms. knowledge_chunks gains context, a prefix the embedding and the full-text index cover; the tsv column is rebuilt for both. Hits carry similarity, context, language, collection_id and source; min_similarity drops hits below it and neighbours adds the chunks around a hit. create_knowledge_collection takes an audience (the upgrade drops the five-argument function) and knowledge_search three more arguments (the upgrade drops the ten-argument function). Chunks keep their embeddings.
alter table "better_supabase"."knowledge_collections" add column if not exists "audience" text not null default 'internal' constraint bsb_knowledge_collections_audience_check check ("audience" ~ '^[a-z0-9][a-z0-9_-]{0,49}$');
alter table "better_supabase"."knowledge_chunks" add column if not exists "context" text constraint bsb_knowledge_chunks_context_check check (length("context") <= 4000);
alter table "better_supabase"."knowledge_chunks" add column if not exists "language" text not null default 'simple' constraint bsb_knowledge_chunks_language_check check ("language" in ('simple', 'english', 'dutch'));
alter table "better_supabase"."knowledge_chunks" drop column if exists "tsv";
alter table "better_supabase"."knowledge_chunks" add column if not exists "tsv" tsvector generated always as (case "language" when 'english' then to_tsvector('english'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end) when 'dutch' then to_tsvector('dutch'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end) else to_tsvector('simple'::regconfig, case when "context" is null then "content" else "context" || ' ' || "content" end) end) stored;
create index if not exists knowledge_chunks_tsv_idx on "better_supabase"."knowledge_chunks" using gin ("tsv");
