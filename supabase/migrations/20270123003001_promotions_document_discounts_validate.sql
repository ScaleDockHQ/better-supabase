-- Validates the redemption target check the previous migration added NOT
-- VALID, in its own transaction.
SET lock_timeout = '5s';

ALTER TABLE "better_supabase"."promotion_redemptions"
  VALIDATE CONSTRAINT "bsb_promotions_redemption_target";
