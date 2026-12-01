-- The Stripe Sync Engine's tables, reduced to the columns the billing block reads,
-- in 0.48's shape (a column per field). A deployment that syncs Stripe replaces
-- them with the engine's own schema; here they stay empty so the block's functions
-- resolve their relations. billing.integration.test.ts swaps in 1.x's shape
-- (`_raw_data` and generated columns) inside its transaction.
create schema if not exists stripe;
