-- ==== alone: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:01ba4719c80b6fe911b091a7c05124b64eeece964e09c058ef8f9805daca546b
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.



-- ==== alone: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:b959c78042199b2eb0884be14b2a11623136278fdc66e906d1d7602ab5ba935a
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.



-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.record_shares deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"record_share","event_prefix":"record_share"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:01ba4719c80b6fe911b091a7c05124b64eeece964e09c058ef8f9805daca546b
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.



-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:01ba4719c80b6fe911b091a7c05124b64eeece964e09c058ef8f9805daca546b
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.



-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:01ba4719c80b6fe911b091a7c05124b64eeece964e09c058ef8f9805daca546b
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.



-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block record-shares@1 managed
-- @bsb-hash sha256:01ba4719c80b6fe911b091a7c05124b64eeece964e09c058ef8f9805daca546b
-- Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.



-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_188_record_shares.sql
-- better-supabase module: record-shares
-- @bsb-block-data record-shares
-- @bsb-hash sha256:d0d028b490fd5ac7ab34eab7855e93738f6b3252c27d7f8c0311d165c86a4f02
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
