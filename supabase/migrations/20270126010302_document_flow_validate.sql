-- Validates the two link checks the previous migration added NOT VALID, in its
-- own transaction.
SET lock_timeout = '5s';

ALTER TABLE "better_supabase"."document_links"
  VALIDATE CONSTRAINT "bsb_document_links_check2";

ALTER TABLE "better_supabase"."document_links"
  VALIDATE CONSTRAINT "bsb_document_links_kind_check";
