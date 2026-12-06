-- The Stripe Sync Engine 1.x tables, reduced to the columns the billing block
-- reads: the object in `_raw_data`, the sync metadata, and a generated column
-- per field (integers as bigint, objects as jsonb, expandable references as the
-- id). A deployment that syncs Stripe replaces them with the engine's own
-- schema; here they stay empty so the block's functions resolve their
-- relations.
create schema if not exists stripe;
