-- @bsb-migration reviewed_upgrade 0.115.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- knowledge: version 9 to 10. knowledge_chunks gains an optional embedding_model column, backfilled from knowledge_documents.embedding_model for stored vectors; vectors without a known model are cleared and their documents marked pending. search, recall probes and set_knowledge_embeddings enforce the chunk model and reject late writes after a model switch. Adds count_knowledge_embedded_by_model and invalidate_knowledge_embeddings.
alter table "better_supabase"."knowledge_chunks" add column if not exists "embedding_model" text;
update "better_supabase"."knowledge_chunks" t set "embedding_model" = x."embedding_model"
from "better_supabase"."knowledge_documents" x
where t."document_id" = x."id" and t."embedding" is not null and t."embedding_model" is null and x."embedding_model" is not null;

with unpinned as (
  update "better_supabase"."knowledge_chunks" t set "embedding" = null, "embedding_hash" = null, "embedding_model" = null
  where t."embedding" is not null and t."embedding_model" is null
  returning t."document_id" as id
)
update "better_supabase"."knowledge_documents" x set "status" = 'pending', "updated_at" = now()
where x."id" in (select distinct u.id from unpinned u);
