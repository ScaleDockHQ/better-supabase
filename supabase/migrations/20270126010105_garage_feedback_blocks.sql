-- The checks on rental_rates and rentals cover billing_interval, a column this migration adds
-- with the default 'on_close', so every existing row passes and the scan rejects nothing.
-- rentals_billing_idx is a partial index over rentals billed per period, none of which exist
-- before this migration, and the rentals table stays small (one row per booking).
-- squawk-ignore-file constraint-missing-not-valid, require-concurrent-index-creation
-- maintenance_jobs and the rentals checks are dropped and created again further down in this
-- migration, with the new rentals checks renumbered. launch_campaign, submit_public_form and
-- form_submission_save are replaced by versions with one more defaulted argument, so a call
-- with the old arguments still resolves.
-- squawk-ignore-file ban-drop-view, ban-drop-constraint, ban-drop-function
-- rental_periods.currency is an ISO 4217 code of three letters, like the other money columns.
-- squawk-ignore-file ban-char-field
SET local check_function_bodies = off;

DROP VIEW "better_supabase"."maintenance_jobs";

ALTER TABLE "better_supabase"."rentals"
  DROP CONSTRAINT "bsb_rentals_check1";

ALTER TABLE "better_supabase"."rentals"
  DROP CONSTRAINT "bsb_rentals_check2";

DROP FUNCTION "api"."launch_campaign"(uuid, timestamp WITH time zone);

DROP FUNCTION "api"."submit_public_form"(text, jsonb, text, uuid);

DROP FUNCTION "better_supabase"."form_submission_save"(uuid, jsonb, text, text, uuid, text, boolean, uuid);

DROP FUNCTION "better_supabase"."launch_campaign"(uuid, timestamp WITH time zone);

DROP FUNCTION "better_supabase"."submit_public_form"(text, jsonb, text, uuid);

CREATE TABLE "better_supabase"."campaign_test_sends" (
  "id"          uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "campaign_id" uuid                     NOT NULL,
  "tenant_id"   uuid                     NOT NULL,
  "address"     text                     NOT NULL,
  "sent_by"     uuid,
  "created_at"  timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_campaign_test_sends_address_check" CHECK (((length(address) >= 1) AND (length(address) <= 320))),
  CONSTRAINT "campaign_test_sends_pkey" PRIMARY KEY (id)
);

ALTER TABLE "better_supabase"."campaign_test_sends"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."credit_accounts" (
  "tenant_id"       uuid                     NOT NULL,
  "low_threshold"   numeric,
  "low_notified_at" timestamp with time zone,
  "updated_at"      timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_credit_accounts_low_threshold_check" CHECK (((low_threshold IS NULL) OR (low_threshold >= (0)::numeric))),
  CONSTRAINT "credit_accounts_pkey" PRIMARY KEY (tenant_id)
);

ALTER TABLE "better_supabase"."credit_accounts"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."credit_allowances" (
  "id"         uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "tenant_id"  uuid,
  "plan"       text                     NOT NULL,
  "amount"     numeric                  NOT NULL,
  "period"     text                     NOT NULL DEFAULT 'billing'::text,
  "created_at" timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_credit_allowances_amount_check" CHECK ((amount > (0)::numeric)),
  CONSTRAINT "bsb_credit_allowances_period_check" CHECK ((period = ANY (ARRAY['day'::text, 'week'::text, 'month'::text, 'year'::text, 'billing'::text]))),
  CONSTRAINT "bsb_credit_allowances_plan_check" CHECK (((length(plan) >= 1) AND (length(plan) <= 100))),
  CONSTRAINT "credit_allowances_pkey" PRIMARY KEY (id),
  CONSTRAINT "credit_allowances_tenant_id_plan_key" UNIQUE NULLS NOT DISTINCT (tenant_id, plan)
);

ALTER TABLE "better_supabase"."credit_allowances"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."credit_grants" (
  "id"               uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "tenant_id"        uuid                     NOT NULL,
  "kind"             text                     NOT NULL,
  "amount"           numeric                  NOT NULL,
  "remaining"        numeric                  NOT NULL,
  "expires_at"       timestamp with time zone,
  "period_starts_at" timestamp with time zone,
  "status"           text                     NOT NULL DEFAULT 'active'::text,
  "reason"           text,
  "reference_type"   text,
  "reference_id"     text,
  "request_key"      text,
  "created_by"       uuid,
  "created_at"       timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_credit_grants_amount_check" CHECK ((amount > (0)::numeric)),
  CONSTRAINT "bsb_credit_grants_check1" CHECK (((kind = 'allowance'::text) = (period_starts_at IS NOT NULL))),
  CONSTRAINT "bsb_credit_grants_check2" CHECK (((kind <> 'adjustment'::text) OR (reason IS NOT NULL))),
  CONSTRAINT "bsb_credit_grants_check" CHECK ((remaining <= amount)),
  CONSTRAINT "bsb_credit_grants_kind_check" CHECK ((kind = ANY (ARRAY['allowance'::text, 'top_up'::text, 'adjustment'::text]))),
  CONSTRAINT "bsb_credit_grants_reason_check" CHECK (((reason IS NULL) OR (length(reason) <= 2000))),
  CONSTRAINT "bsb_credit_grants_reference_id_check" CHECK (((reference_id IS NULL) OR (length(reference_id) <= 200))),
  CONSTRAINT "bsb_credit_grants_reference_type_check" CHECK (((reference_type IS NULL) OR (length(reference_type) <= 100))),
  CONSTRAINT "bsb_credit_grants_remaining_check" CHECK ((remaining >= (0)::numeric)),
  CONSTRAINT "bsb_credit_grants_request_key_check" CHECK (((request_key IS NULL) OR (length(request_key) <= 200))),
  CONSTRAINT "bsb_credit_grants_status_check" CHECK ((status = ANY (ARRAY['active'::text, 'exhausted'::text, 'expired'::text, 'revoked'::text]))),
  CONSTRAINT "credit_grants_pkey" PRIMARY KEY (id)
);

ALTER TABLE "better_supabase"."credit_grants"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."credit_rates" (
  "meter"      text                     NOT NULL,
  "credits"    numeric                  NOT NULL,
  "per"        numeric                  NOT NULL DEFAULT 1,
  "unit"       text,
  "label"      text,
  "updated_at" timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_credit_rates_credits_check" CHECK ((credits >= (0)::numeric)),
  CONSTRAINT "bsb_credit_rates_label_check" CHECK (((label IS NULL) OR (length(label) <= 200))),
  CONSTRAINT "bsb_credit_rates_meter_check" CHECK ((meter ~ '^[a-z][a-z0-9_.:-]{0,99}$'::text)),
  CONSTRAINT "bsb_credit_rates_per_check" CHECK ((per > (0)::numeric)),
  CONSTRAINT "bsb_credit_rates_unit_check" CHECK (((unit IS NULL) OR (length(unit) <= 40))),
  CONSTRAINT "credit_rates_pkey" PRIMARY KEY (meter)
);

ALTER TABLE "better_supabase"."credit_rates"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."credit_transactions" (
  "id"            uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "tenant_id"     uuid                     NOT NULL,
  "kind"          text                     NOT NULL,
  "amount"        numeric                  NOT NULL,
  "uncovered"     numeric                  NOT NULL DEFAULT 0,
  "grant_id"      uuid,
  "meter"         text,
  "quantity"      numeric,
  "slices"        jsonb                    NOT NULL DEFAULT '[]'::jsonb,
  "balance_after" numeric                  NOT NULL DEFAULT 0,
  "reason"        text,
  "request_key"   text,
  "actor_id"      uuid,
  "created_at"    timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT "bsb_credit_transactions_kind_check" CHECK ((kind = ANY (ARRAY['grant'::text, 'consume'::text, 'adjust'::text, 'expire'::text, 'revoke'::text]))),
  CONSTRAINT "bsb_credit_transactions_reason_check" CHECK (((reason IS NULL) OR (length(reason) <= 2000))),
  CONSTRAINT "bsb_credit_transactions_request_key_check" CHECK (((request_key IS NULL) OR (length(request_key) <= 200))),
  CONSTRAINT "bsb_credit_transactions_uncovered_check" CHECK ((uncovered >= (0)::numeric)),
  CONSTRAINT "credit_transactions_pkey" PRIMARY KEY (id)
);

ALTER TABLE "better_supabase"."credit_transactions"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."rental_periods" (
  "id"           uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "tenant_id"    uuid                     NOT NULL,
  "rental_id"    uuid                     NOT NULL,
  "starts_at"    timestamp with time zone NOT NULL,
  "ends_at"      timestamp with time zone NOT NULL,
  "days"         integer                  NOT NULL,
  "nominal_days" integer                  NOT NULL,
  "amount"       bigint                   NOT NULL,
  "currency"     character(3)             NOT NULL,
  "invoice_id"   uuid,
  "created_by"   uuid,
  "created_at"   timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_rental_periods_amount_check" CHECK ((amount >= 0)),
  CONSTRAINT "bsb_rental_periods_check" CHECK ((ends_at > starts_at)),
  CONSTRAINT "bsb_rental_periods_days_check" CHECK ((days >= 0)),
  CONSTRAINT "bsb_rental_periods_nominal_days_check" CHECK ((nominal_days >= 1)),
  CONSTRAINT "rental_periods_pkey" PRIMARY KEY (id),
  CONSTRAINT "rental_periods_rental_id_starts_at_key" UNIQUE (rental_id, starts_at)
);

ALTER TABLE "better_supabase"."rental_periods"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "better_supabase"."form_submissions"
  ADD COLUMN "attribution" jsonb;

ALTER TABLE "better_supabase"."rental_lines"
  ADD COLUMN "invoice_id" uuid;

ALTER TABLE "better_supabase"."rental_rates"
  ADD COLUMN "billing_interval" text NOT NULL DEFAULT 'on_close'::text;

ALTER TABLE "better_supabase"."rentals"
  ADD COLUMN "billing_interval" text NOT NULL DEFAULT 'on_close'::text;

ALTER TABLE "better_supabase"."rentals"
  ADD COLUMN "billing_anchor" date;

ALTER TABLE "better_supabase"."rentals"
  ADD COLUMN "billed_until" timestamp WITH time zone;

CREATE OR REPLACE FUNCTION api.activity_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."activity_updated_at"($1) $function$;

CREATE OR REPLACE FUNCTION api.adjust_credits (
  tenant      uuid,
  amount      numeric,
  reason      text,
  request_key text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."adjust_credits"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.bill_due_rentals()
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."bill_due_rentals"() $function$;

CREATE OR REPLACE FUNCTION api.claim_campaign_test_send (
  campaign  uuid,
  addresses text[] DEFAULT NULL::text[]
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."claim_campaign_test_send"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.credit_balance (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."credit_balance"($1) $function$;

CREATE OR REPLACE FUNCTION api.deal_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."deal_updated_at"($1) $function$;

CREATE OR REPLACE FUNCTION api.delete_credit_allowance (
  tenant uuid,
  plan   text
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."delete_credit_allowance"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.delete_credit_rate (
  meter text
)
  RETURNS boolean
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."delete_credit_rate"($1) $function$;

CREATE OR REPLACE FUNCTION api.estimate_credits (
  tenant  uuid,
  actions jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."estimate_credits"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.expire_credits (
  max_rows integer DEFAULT 500
)
  RETURNS integer
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."expire_credits"($1) $function$;

CREATE OR REPLACE FUNCTION api.grant_credits (
  tenant uuid,
  item   jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."grant_credits"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.import_activity (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."import_activity"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.import_deal (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."import_deal"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.import_pipeline (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."import_pipeline"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.import_pipeline_stage (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."import_pipeline_stage"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.launch_campaign (
  campaign        uuid,
  at              timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  confirmed_count integer                  DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."launch_campaign"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.list_credit_allowances (
  tenant uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_credit_allowances"($1) $function$;

CREATE OR REPLACE FUNCTION api.list_credit_grants (
  tenant         uuid,
  include_closed boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_credit_grants"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.list_credit_rates()
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_credit_rates"() $function$;

CREATE OR REPLACE FUNCTION api.list_credit_transactions (
  tenant   uuid,
  max_rows integer                  DEFAULT 50,
  before   timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_credit_transactions"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.list_rental_periods (
  rental_id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_rental_periods"($1) $function$;

CREATE OR REPLACE FUNCTION api.metric_status (
  p_metric text,
  p_tenant uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."metric_status"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.metrics_backfill (
  p_metric     text                     DEFAULT NULL::text,
  p_tenant     uuid                     DEFAULT NULL::uuid,
  p_before     timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_max_chunks integer                  DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."metrics_backfill"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.metrics_rollup_range (
  p_metric text,
  p_since  timestamp with time zone,
  p_until  timestamp with time zone,
  p_tenant uuid                     DEFAULT NULL::uuid
)
  RETURNS integer
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."metrics_rollup_range"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.pipeline_id (
  tenant uuid,
  item   jsonb
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."pipeline_id"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.pipeline_stage_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."pipeline_stage_updated_at"($1) $function$;

CREATE OR REPLACE FUNCTION api.pipeline_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."pipeline_updated_at"($1) $function$;

CREATE OR REPLACE FUNCTION api.preview_campaign_audience (
  campaign    uuid,
  sample_size integer DEFAULT 5,
  refresh     boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."preview_campaign_audience"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.request_campaign_launch_approval (
  campaign        uuid,
  confirmed_count integer DEFAULT NULL::integer,
  reason          text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."request_campaign_launch_approval"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.revoke_credit_grant (
  grant_id uuid,
  reason   text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."revoke_credit_grant"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.run_rental_billing (
  tenant      uuid,
  as_of       date    DEFAULT NULL::date,
  pro_forma   boolean DEFAULT false,
  only_rental uuid    DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."run_rental_billing"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.set_credit_allowance (
  tenant uuid,
  plan   text,
  amount numeric,
  period text    DEFAULT 'billing'::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_credit_allowance"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.set_credit_rate (
  meter   text,
  credits numeric,
  per     numeric DEFAULT 1,
  unit    text    DEFAULT NULL::text,
  label   text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_credit_rate"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION api.set_credit_threshold (
  tenant    uuid,
  threshold numeric
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."set_credit_threshold"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.spend_credits (
  tenant          uuid,
  actions         jsonb,
  idempotency_key text  DEFAULT NULL::text,
  source          text  DEFAULT NULL::text,
  metadata        jsonb DEFAULT NULL::jsonb,
  actor           uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."spend_credits"($1, $2, $3, $4, $5, $6) $function$;

CREATE OR REPLACE FUNCTION api.submit_public_form (
  token         text,
  answers       jsonb,
  bot_token     text  DEFAULT NULL::text,
  submission_id uuid  DEFAULT NULL::uuid,
  attribution   jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."submit_public_form"($1, $2, $3, $4, $5) $function$;

CREATE OR REPLACE FUNCTION better_supabase.activity_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select x."updated_at" from "better_supabase"."activities" x
  where x."id" = better_supabase.try_column_type(activity_updated_at.subject_id, (null::"better_supabase"."activities")."id")
$function$;

CREATE OR REPLACE FUNCTION better_supabase.add_rental_line (
  rental_id   uuid,
  kind        text,
  description text,
  quantity    numeric DEFAULT 1,
  unit_price  bigint  DEFAULT 0
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."tenant_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.adjust_credits (
  tenant      uuid,
  amount      numeric,
  reason      text,
  request_key text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "better_supabase"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "better_supabase"."credit_transactions" x where x."tenant_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "better_supabase"."credit_lock"(adjust_credits.tenant);
  perform "better_supabase"."credit_sync"(adjust_credits.tenant);
  v_out := "better_supabase"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.archive_form_submission (
  submission_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = archive_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to archive submissions' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft isn''t submitted yet' using errcode = '55000', hint = 'FORM_SUBMISSION_DRAFT';
  end if;
  update "better_supabase"."form_submissions" x set
    "archived_at" = now(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('form_submission.archived', jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id"), 'form-submissions/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/forms');
  perform better_supabase.audit_event(
    event_type => 'form_submission.archived',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.bill_due_rentals()
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_bills jsonb;
begin
  v_bills := "better_supabase"."rental_bill_due"(null, current_date, null);
  return jsonb_build_object('rentals', jsonb_array_length(v_bills));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_rental_asset (
  tenant    uuid,
  asset_id  uuid,
  starts_at timestamp with time zone,
  ends_at   timestamp with time zone,
  reason    text                     DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."tenant_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('rental.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.created',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'blocked an asset',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.campaign_audience (
  campaign uuid
)
  RETURNS TABLE (
    subject_id text,
    address    text,
    variables  jsonb,
    reason     text
  )
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = campaign_audience.campaign;
  if v_row."id" is null or v_row."segment_id" is null then
    return;
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    return;
  end if;
  raise exception 'No campaign audience is configured for the segment''s subject type; set blocks.campaigns.options.addresses' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_UNKNOWN';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.cancel_rental (
  rental_id uuid,
  reason    text   DEFAULT NULL::text,
  fee       bigint DEFAULT 0
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "better_supabase"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.cancelled', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.cancelled',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'cancelled a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.check_in_rental (
  rental_id uuid,
  handover  jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "better_supabase"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end loop;
  perform "better_supabase".emit_event('rental.returned', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.returned',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'checked in a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.check_out_rental (
  rental_id uuid,
  handover  jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "better_supabase"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  perform "better_supabase".emit_event('rental.started', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.started',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'checked out a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.claim_campaign_test_send (
  campaign  uuid,
  addresses text[] DEFAULT NULL::text[]
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."campaigns";
  v_to text[];
  v_self text;
  v_used integer;
  v_tenant_used integer;
  v_retry integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = claim_campaign_test_send.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.write'), false)) then
    raise exception 'You need campaigns.write to send a test' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  v_to := array(
    select distinct lower(btrim(e)) from unnest(coalesce(claim_campaign_test_send.addresses, '{}'::text[])) e
    where nullif(btrim(e), '') is not null
  );
  if cardinality(v_to) = 0 then
    select case when v_row."channel" = 'email' then u.email else u.phone end into v_self
    from auth.users u where u.id = auth.uid();
    if nullif(btrim(v_self), '') is null then
      raise exception 'Pass the addresses to send the test to; your account has no address on this channel' using errcode = '22023', hint = 'CAMPAIGN_TEST_NO_ADDRESS';
    end if;
    v_to := array[lower(btrim(v_self))];
  end if;
  if cardinality(v_to) > 5 then
    raise exception 'A test goes to at most 5 addresses' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  if exists (select 1 from unnest(v_to) e where length(e) > 320) then
    raise exception 'An address has at most 320 characters' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  select count(*) into v_used from "better_supabase"."campaign_test_sends" y
  where y."campaign_id" = v_row."id" and y."created_at" > now() - interval '1 hour';
  select count(*) into v_tenant_used from "better_supabase"."campaign_test_sends" y
  where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
  if v_used + cardinality(v_to) > 20 or v_tenant_used + cardinality(v_to) > 100 then
    select greatest(1, ceil(extract(epoch from min(y."created_at") + interval '1 hour' - now())))::integer into v_retry
    from "better_supabase"."campaign_test_sends" y
    where y."tenant_id" = v_row."tenant_id" and y."created_at" > now() - interval '1 hour';
    raise exception 'Too many test messages in the last hour' using errcode = 'BS429', hint = 'CAMPAIGN_TEST_RATE_LIMITED', detail = 'retry after ' || coalesce(v_retry, 3600);
  end if;
  insert into "better_supabase"."campaign_test_sends" ("campaign_id", "tenant_id", "address", "sent_by")
  select v_row."id", v_row."tenant_id", e, auth.uid() from unnest(v_to) e;
  perform "better_supabase".emit_event('campaign.test_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'addressCount', cardinality(v_to)), 'campaigns/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/campaigns');
  perform better_supabase.audit_event(
    event_type => 'campaign.test_sent',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'addressCount', cardinality(v_to))
  );
  return jsonb_build_object(
    'campaignId', v_row."id", 'campaignKey', v_row."key", 'organizationId', v_row."tenant_id",
    'channel', v_row."channel", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text",
    'bodyHtml', v_row."body_html", 'addresses', to_jsonb(v_to));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.close_rental (
  rental_id     uuid,
  apply_deposit boolean DEFAULT true
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  -- A rental billed every period invoices the rest of its rent and its other
  -- charges, so none of them posts on the rental's receivable.
  if v_row."billing_interval" <> 'on_close' then
    perform "better_supabase"."rental_bill"(v_row."id", v_row."ends_at", true);
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.closed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.closed',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'closed a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.compile_report (
  definition   jsonb,
  tenant       text,
  extra_filter jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_def jsonb := compile_report.definition;
  v_entities constant jsonb := '{}'::jsonb;
  v_aggs constant jsonb := '{"text":["count_distinct","min","max"],"number":["count_distinct","sum","avg","min","max"],"boolean":["count_distinct"],"date":["count_distinct","min","max"],"timestamp":["count_distinct","min","max"]}'::jsonb;
  v_buckets constant jsonb := '["day","week","month","quarter","year"]'::jsonb;
  v_cfg jsonb;
  v_cols jsonb;
  v_entity text;
  v_where text[];
  v_item jsonb;
  v_kind text;
  v_field text;
  v_ctype text;
  v_bucket text;
  v_agg text;
  v_key text;
  v_col text;
  v_expr text;
  v_keys text[] := array[]::text[];
  v_aliases jsonb := '{}'::jsonb;
  v_selects text[] := array[]::text[];
  v_group_aliases text[] := array[]::text[];
  v_rows text[] := array[]::text[];
  v_columns text[] := array[]::text[];
  v_values text[] := array[]::text[];
  v_totals text[] := array[]::text[];
  v_meta jsonb := '[]'::jsonb;
  v_order text[] := array[]::text[];
  v_limit integer;
  v_i integer;
  v_n integer := 0;
  v_m integer := 0;
  v_from text;
  v_condition text;
  v_base text;
begin
  if jsonb_typeof(v_def) is distinct from 'object' then
    raise exception 'a definition must be an object' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  v_entity := v_def ->> 'entity';
  v_cfg := v_entities -> v_entity;
  if v_cfg is null then
    raise exception 'no report entity has this key' using errcode = '22023', hint = 'REPORT_ENTITY_UNKNOWN';
  end if;
  v_cols := v_cfg -> 'columns';
  if jsonb_typeof(v_def -> 'measures') is distinct from 'array' or jsonb_array_length(v_def -> 'measures') not between 1 and 8 then
    raise exception 'a definition needs 1 to 8 measures' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'rows') = 'array' then v_def -> 'rows' end), 0)
    + coalesce(jsonb_array_length(case when jsonb_typeof(v_def -> 'columns') = 'array' then v_def -> 'columns' end), 0) > 4 then
    raise exception 'rows and columns together have at most 4 groupings' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  if (v_def ? 'rows' and jsonb_typeof(v_def -> 'rows') is distinct from 'array') or (v_def ? 'columns' and jsonb_typeof(v_def -> 'columns') is distinct from 'array') then
    raise exception 'rows and columns must be lists' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  foreach v_kind in array array['rows', 'columns'] loop
    for v_item in select e.value from jsonb_array_elements(coalesce(v_def -> v_kind, '[]'::jsonb)) e loop
      v_field := v_item ->> 'field';
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a grouping names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      v_bucket := v_item ->> 'bucket';
      v_col := 't.' || quote_ident(v_field);
      if v_bucket is not null then
        if not v_buckets ? v_bucket or v_ctype not in ('date', 'timestamp') then
          raise exception 'a bucket applies to a date or timestamp column and is one of the known buckets' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
        end if;
        v_expr := case v_ctype
          when 'date' then 'to_char(date_trunc(' || quote_literal(v_bucket) || ', ' || v_col || '), ''YYYY-MM-DD'')'
          else 'to_char(date_trunc(' || quote_literal(v_bucket) || ', ' || v_col || ' at time zone ' || quote_literal(v_cfg ->> 'tz') || '), ''YYYY-MM-DD'')'
        end;
        v_key := v_field || '_' || v_bucket;
      else
        v_expr := v_col;
        v_key := v_field;
      end if;
      v_n := v_n + 1;
      v_keys := v_keys || v_key;
      v_aliases := v_aliases || jsonb_build_object(v_key, 'g' || v_n::text);
      v_selects := v_selects || (v_expr || ' as g' || v_n::text);
      v_group_aliases := v_group_aliases || ('g' || v_n::text);
      if v_kind = 'rows' then
        v_rows := v_rows || ('q.g' || v_n::text);
      else
        v_columns := v_columns || ('q.g' || v_n::text);
      end if;
      v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', case when v_kind = 'rows' then 'row' else 'column' end,
        'field', v_field, 'bucket', v_bucket, 'type', case when v_bucket is null then v_ctype else 'date' end, 'label', coalesce(v_item ->> 'label', v_key));
    end loop;
  end loop;

  for v_item in select e.value from jsonb_array_elements(v_def -> 'measures') e loop
    v_agg := v_item ->> 'agg';
    v_field := v_item ->> 'field';
    if v_agg is null or v_agg not in ('count', 'count_distinct', 'sum', 'avg', 'min', 'max') then
      raise exception 'a measure needs an aggregate: count, count_distinct, sum, avg, min or max' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    if v_field is null then
      if v_agg <> 'count' then
        raise exception 'this aggregate needs a column' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_expr := 'count(*)';
      v_key := coalesce(v_item ->> 'key', 'count');
    else
      v_ctype := v_cols ->> v_field;
      if v_ctype is null then
        raise exception 'a measure names a column that the report entity does not open up' using errcode = '22023', hint = 'REPORT_FIELD_UNKNOWN';
      end if;
      if v_agg <> 'count' and not (v_aggs -> v_ctype) ? v_agg then
        raise exception 'this aggregate does not apply to the column''s type' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_col := 't.' || quote_ident(v_field);
      v_expr := case v_agg
        when 'count' then 'count(' || v_col || ')'
        when 'count_distinct' then 'count(distinct ' || v_col || ')'
        else v_agg || '(' || v_col || ')'
      end;
      v_key := coalesce(v_item ->> 'key', v_field || '_' || v_agg);
    end if;
    if v_key !~ '^[a-z][a-z0-9_]{0,62}$' or v_key = any (v_keys) then
      raise exception 'a grouping or measure key is not a plain name, or is used twice' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_m := v_m + 1;
    v_keys := v_keys || v_key;
    v_aliases := v_aliases || jsonb_build_object(v_key, 'm' || v_m::text);
    v_selects := v_selects || (v_expr || ' as m' || v_m::text);
    v_values := v_values || (quote_literal(v_key) || ', q.m' || v_m::text);
    v_totals := v_totals || (quote_literal(v_key) || ', ' || v_expr);
    v_meta := v_meta || jsonb_build_object('key', v_key, 'kind', 'measure', 'field', v_field, 'agg', v_agg, 'label', coalesce(v_item ->> 'label', v_key));
  end loop;

  v_limit := coalesce((v_def ->> 'limit')::integer, 1000);
  if v_limit < 1 or v_limit > least(10000, 5000) then
    raise exception 'limit must be from 1 to 5000' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;

  if jsonb_typeof(v_def -> 'sort') = 'array' then
    for v_item in select e.value from jsonb_array_elements(v_def -> 'sort') e loop
      v_key := v_item ->> 'by';
      if v_key is null or not v_aliases ? v_key then
        raise exception 'a sort names a grouping or measure key' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      if coalesce(v_item ->> 'dir', 'asc') not in ('asc', 'desc') then
        raise exception 'a sort direction is asc or desc' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
      end if;
      v_order := v_order || ('q.' || (v_aliases ->> v_key) || ' ' || coalesce(v_item ->> 'dir', 'asc') || ' nulls last');
    end loop;
  elsif v_def ? 'sort' and jsonb_typeof(v_def -> 'sort') <> 'null' then
    raise exception 'sort must be a list' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
  end if;
  foreach v_key in array v_group_aliases loop
    v_order := v_order || ('q.' || v_key || ' asc nulls last');
  end loop;

  v_from := (v_cfg ->> 'table') || ' t';
  v_where := array['t.' || quote_ident(v_cfg ->> 'tenant') || ' = ' || quote_nullable(compile_report.tenant)];
  select v_where || coalesce(array_agg(e.value), array[]::text[]) into v_where from jsonb_array_elements_text(v_cfg -> 'where') e;
  v_base := array_to_string(v_where, ' and ');
  if v_def ? 'filter' and jsonb_typeof(v_def -> 'filter') <> 'null' then
    select count(*) into v_i from jsonb_path_query(v_def -> 'filter', 'strict $.**.type');
    if v_i > 100 then
      raise exception 'a filter has at most 100 nodes' using errcode = '22023', hint = 'REPORT_DEFINITION_INVALID';
    end if;
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, v_def -> 'filter', 1);
  end if;
  if compile_report.extra_filter is not null and jsonb_typeof(compile_report.extra_filter) <> 'null' then
    v_where := v_where || "better_supabase"."report_filter_sql"(v_cfg, compile_report.extra_filter, 1);
  end if;
  v_condition := array_to_string(v_where, ' and ');

  return jsonb_build_object(
    'entity', v_entity,
    'permission', v_cfg -> 'permission',
    'limit', v_limit,
    'columns', v_meta,
    'cells', 'select coalesce(jsonb_agg(jsonb_build_object(''rows'', jsonb_build_array(' || coalesce(nullif(array_to_string(v_rows, ', '), ''), '') || '), ''columns'', jsonb_build_array(' || coalesce(nullif(array_to_string(v_columns, ', '), ''), '') || '), ''values'', jsonb_build_object(' || array_to_string(v_values, ', ') || '))' || case when cardinality(v_order) > 0 then ' order by ' || array_to_string(v_order, ', ') else '' end || '), ''[]''::jsonb) from (select ' || array_to_string(v_selects, ', ') || ' from ' || v_from || ' where ' || v_condition
      || case when cardinality(v_group_aliases) > 0 then ' group by ' || (select string_agg(i::text, ', ') from generate_series(1, cardinality(v_group_aliases)) i) else '' end
      || ' limit ' || (v_limit + 1)::text || ') q',
    'totals', 'select jsonb_build_object(' || array_to_string(v_totals, ', ') || ') from ' || v_from || ' where ' || v_condition,
    'matched', 'select exists (select 1 from ' || v_from || ' where ' || v_condition || ')',
    'any', 'select exists (select 1 from ' || v_from || ' where ' || v_base || ')'
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.confirm_rental (
  rental_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "better_supabase"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.confirmed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.confirmed',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'confirmed a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_rental (
  tenant     uuid,
  asset_id   uuid,
  party_type text,
  party_id   text,
  starts_at  timestamp with time zone,
  ends_at    timestamp with time zone,
  options    jsonb                    DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."tenant_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not (case create_rental.party_type
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (create_rental.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (create_rental.party_id)::uuid and s."id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (create_rental.party_id)::uuid and s."tenant_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (create_rental.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (create_rental.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (create_rental.party_id)::uuid and s."organization_id" = better_supabase.try_column_type(create_rental.tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"(create_rental.party_type, create_rental.party_id, 'read')) then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing not in ('on_close', 'day', 'week', 'month') then
    raise exception 'billingInterval is on_close, day, week or month' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('rental.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.created',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'created a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_allowance_for (
  tenant uuid
)
  RETURNS TABLE (
    amount numeric,
    period text
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select x."amount", x."period" from "better_supabase"."credit_allowances" x
  where x."tenant_id" = credit_allowance_for.tenant
     or (x."tenant_id" is null and (x."plan" = '*' or x."plan" = any (better_supabase.tenant_entitlements(tenant))))
  order by (x."tenant_id" is not null) desc, x."amount" desc
  limit 1
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_available (
  tenant uuid
)
  RETURNS numeric
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "better_supabase"."credit_pending_allowance"(credit_available.tenant) p), 0)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_balance (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_balance.tenant;
  select * into v_allowance from "better_supabase"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "better_supabase"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "better_supabase"."credit_transactions" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "better_supabase"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "better_supabase"."credit_transactions" x
      where x."tenant_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_debit (
  tenant      uuid,
  amount      numeric,
  meter       text,
  quantity    numeric,
  kind        text,
  reason      text,
  request_key text,
  enforce     boolean
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "better_supabase"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  perform "better_supabase"."credit_post"(credit_debit.tenant, v_tx."id", v_tx."amount");
  perform "better_supabase".emit_event('credit_transaction.consumed', jsonb_build_object('organizationId', v_tx."tenant_id", 'id', v_tx."id", 'kind', v_tx."kind", 'amount', (-v_tx."amount")::text,
      'uncovered', v_tx."uncovered"::text, 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text, 'balance', v_tx."balance_after"::text), 'credit-transactions/' || v_tx."id"::text, (v_tx."tenant_id")::text, null, 'better-supabase/credits');
  perform "better_supabase"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_grant_add (
  tenant         uuid,
  kind           text,
  amount         numeric,
  expires_at     timestamp with time zone,
  period_start   timestamp with time zone,
  reason         text,
  reference_type text,
  reference_id   text,
  request_key    text,
  fields         jsonb                    DEFAULT NULL::jsonb
)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "better_supabase"."credit_grants" ("tenant_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  perform "better_supabase"."credit_post"(credit_grant_add.tenant, v_tx, credit_grant_add.amount);
  perform "better_supabase".emit_event('credit_grant.created', jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason"), 'credit-grants/' || v_grant."id"::text, (v_grant."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_grant.created',
    category => 'billing',
    target_type => 'credit_grant',
    record_id => v_grant."id"::text,
    summary => 'granted credits',
    tenant => (v_grant."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason")
  );
  update "better_supabase"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."tenant_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_grant_close (
  grant_id uuid,
  status   text,
  reason   text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "better_supabase"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."tenant_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = v_grant."tenant_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    perform "better_supabase"."credit_post"(v_grant."tenant_id", v_tx, -v_left);
  end if;
  if credit_grant_close.status = 'expired' then
    perform "better_supabase".emit_event('credit_grant.expired', jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason"), 'credit-grants/' || v_grant."id"::text, (v_grant."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_grant.expired',
    category => 'billing',
    target_type => 'credit_grant',
    record_id => v_grant."id"::text,
    summary => 'credits expired',
    tenant => (v_grant."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason")
  );
  else
    perform "better_supabase".emit_event('credit_grant.revoked', jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason"), 'credit-grants/' || v_grant."id"::text, (v_grant."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_grant.revoked',
    category => 'billing',
    target_type => 'credit_grant',
    record_id => v_grant."id"::text,
    summary => 'revoked credits',
    tenant => (v_grant."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason")
  );
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_lock (
  tenant uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  insert into "better_supabase"."credit_accounts" ("tenant_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_lock.tenant for update;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_low_check (
  tenant uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = v_now where x."tenant_id" = credit_low_check.tenant
    returning * into v_account;
  perform "better_supabase".emit_event('credit_account.low_balance_reached', jsonb_build_object('organizationId', credit_low_check.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text), 'credit-accounts/' || credit_low_check.tenant::text, (credit_low_check.tenant)::text, null, 'better-supabase/credits');
  if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'credit_account.low_balance_reached',
      'tenant', credit_low_check.tenant,
      'summary', 'Credits are running low',
      'permission', 'credits.manage',
      'watchers', false,
      'key', 'credits-low:' || credit_low_check.tenant::text || ':' || v_now::text,
      'data', jsonb_build_object('balance', v_balance::text, 'threshold', v_threshold::text)
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_pending_allowance (
  tenant uuid
)
  RETURNS TABLE (
    amount    numeric,
    starts_at timestamp with time zone,
    ends_at   timestamp with time zone
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select al.amount, win.starts_at, win.ends_at
  from "better_supabase"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_post (
  tenant         uuid,
  transaction_id uuid,
  amount         numeric
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if amount = 0 then
    return;
  end if;
  perform "better_supabase"."ledger_post"(credit_post.tenant, 'credits.changed',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(credit_post.tenant, 'credit_balance', 'credits:balance', 'Credits', 'credit', 2::smallint,
        null, null, null, false, 'credits.read', 'credits', null), 'amount', round(credit_post.amount * 100)::bigint),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(credit_post.tenant, 'credit_pool', 'credits:pool', 'Credits pool', 'credit', 2::smallint,
        null, null, null, true, 'credits.read', 'credits', null), 'amount', -round(credit_post.amount * 100)::bigint)),
    'credit_transactions', credit_post.transaction_id::text, null, 'credits:' || credit_post.transaction_id::text);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_price (
  actions jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "better_supabase"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_sync (
  tenant uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "better_supabase"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "better_supabase"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.credit_usage_consume()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delta numeric;
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "better_supabase"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "better_supabase"."credit_lock"(new."tenant_id");
  perform "better_supabase"."credit_sync"(new."tenant_id");
  perform "better_supabase"."credit_debit"(new."tenant_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_lifecycle_tables()
  RETURNS TABLE (
    subject  text,
    name     text,
    tbl      text,
    col      text,
    purge    boolean,
    omit     text[],
    exported boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select t.subject, t.name, t.tbl, t.col, t.purge,
    t.omit || array(
      select a.attname::text
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(t.tbl)
        and a.attnum > 0
        and not a.attisdropped
        and a.attname ~* 'token|secret|_hash|password|api_key|license_key'
        and a.attname <> t.col
        and not a.attname = any(t.omit)
      order by a.attnum
    ) as omit,
    t.exported
  from (
  select * from (values
    ('user', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'actor_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('user', 'public.memberships', '"public"."memberships"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.platform_roles', '"better_supabase"."platform_roles"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.profiles', '"better_supabase"."profiles"', 'id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_suppressions', '"better_supabase"."notification_suppressions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.user_settings', '"better_supabase"."user_settings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.guests', '"better_supabase"."guests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attachments', '"better_supabase"."attachments"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.waitlist_entries', '"better_supabase"."waitlist_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.invite_code_redemptions', '"better_supabase"."invite_code_redemptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.announcement_dismissals', '"better_supabase"."announcement_dismissals"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.streams', '"better_supabase"."streams"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definition_grants', '"better_supabase"."workflow_definition_grants"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_members', '"better_supabase"."inbox_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_team_members', '"better_supabase"."inbox_team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_chat_participants', '"better_supabase"."ai_chat_participants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_links', '"better_supabase"."ai_chat_links"', 'created_by', true, array['salt']::text[], true),
    ('user', 'better_supabase.ai_messages', '"better_supabase"."ai_messages"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_pending_inputs', '"better_supabase"."ai_pending_inputs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_message_feedback', '"better_supabase"."ai_message_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_notice_receipts', '"better_supabase"."ai_notice_receipts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_shares', '"better_supabase"."ai_chat_shares"', 'created_by', true, array['token_hash']::text[], true),
    ('user', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_steps', '"better_supabase"."ai_run_steps"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_harness_sessions', '"better_supabase"."ai_harness_sessions"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_suggestions', '"better_supabase"."ai_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memories', '"better_supabase"."memories"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agents', '"better_supabase"."agents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_ratings', '"better_supabase"."agent_ratings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.connector_sessions', '"better_supabase"."connector_sessions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.push_devices', '"better_supabase"."push_devices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.teams', '"better_supabase"."teams"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.team_members', '"better_supabase"."team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.status_history', '"better_supabase"."status_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.share_links', '"better_supabase"."share_links"', 'created_by', true, array['token_hash', 'password_hash']::text[], true),
    ('user', 'better_supabase.reminders', '"better_supabase"."reminders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bookings', '"better_supabase"."bookings"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.versions', '"better_supabase"."versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'trashed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reactions', '"better_supabase"."reactions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'approver', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'approver', true, array['token_hash']::text[], false),
    ('user', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.documents', '"better_supabase"."documents"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'actor', true, '{}'::text[], true),
    ('user', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.carts', '"better_supabase"."carts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.forms', '"better_supabase"."forms"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'respondent_id', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.signatures', '"better_supabase"."signatures"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_links', '"better_supabase"."identity_links"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_link_codes', '"better_supabase"."identity_link_codes"', 'user_id', true, '{}'::text[], false),
    ('user', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deals', '"better_supabase"."deals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.work_items', '"better_supabase"."work_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'holder_id', true, '{}'::text[], false),
    ('user', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.activities', '"better_supabase"."activities"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.quotes', '"better_supabase"."quotes"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employees', '"better_supabase"."employees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'reporter_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'notifier_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'appellant_id', true, '{}'::text[], true),
    ('user', 'better_supabase.reviews', '"better_supabase"."reviews"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.assets', '"better_supabase"."assets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_models', '"better_supabase"."score_models"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'saved_by', true, '{}'::text[], true),
    ('user', 'better_supabase.passes', '"better_supabase"."passes"', 'holder_id', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.leases', '"better_supabase"."leases"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pledges', '"better_supabase"."pledges"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.donations', '"better_supabase"."donations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'posted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shipments', '"better_supabase"."shipments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contracts', '"better_supabase"."contracts"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'collected_by', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.courses', '"better_supabase"."courses"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.conversations', '"better_supabase"."conversations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.messages', '"better_supabase"."messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'edited_by', true, '{}'::text[], true),
    ('user', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.channels', '"better_supabase"."channels"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sequences', '"better_supabase"."sequences"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.posts', '"better_supabase"."posts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'assessed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'from_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.observations', '"better_supabase"."observations"', 'performer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'read_by', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'performed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'appraisee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'calibrated_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'assignee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'opened_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'counted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.periods', '"better_supabase"."periods"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'satisfied_by', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commissions', '"better_supabase"."commissions"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referrals', '"better_supabase"."referrals"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'prescriber_id', true, '{}'::text[], true),
    ('user', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisories', '"better_supabase"."advisories"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.rentals', '"better_supabase"."rentals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_links', '"better_supabase"."document_links"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'printed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reports', '"better_supabase"."reports"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaign_test_sends', '"better_supabase"."campaign_test_sends"', 'sent_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calls', '"better_supabase"."calls"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'reported_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.connections', '"better_supabase"."connections"', 'user_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('user', 'better_supabase.payments', '"better_supabase"."payments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'created_by', true, '{}'::text[], true),
    ('organization', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'tenant_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('organization', 'public.memberships', '"public"."memberships"', 'organization_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invitations', '"better_supabase"."invitations"', 'tenant_id', true, array['token_hash']::text[], true),
    ('organization', 'better_supabase.sign_in_policies', '"better_supabase"."sign_in_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.permission_overrides', '"better_supabase"."permission_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_sessions', '"better_supabase"."support_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_requests', '"better_supabase"."support_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.outbox_events', '"better_supabase"."outbox_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_events', '"better_supabase"."notification_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_deliveries', '"better_supabase"."notification_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_delivery_events', '"better_supabase"."notification_delivery_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.webhook_endpoints', '"better_supabase"."webhook_endpoints"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.webhook_endpoint_secrets', '"better_supabase"."webhook_endpoint_secrets"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.webhook_deliveries', '"better_supabase"."webhook_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incoming_webhooks', '"better_supabase"."incoming_webhooks"', 'tenant', true, array['token_hash', 'secret', 'secret_id', 'previous_secret', 'previous_secret_id']::text[], true),
    ('organization', 'better_supabase.api_keys', '"better_supabase"."api_keys"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.organization_settings', '"better_supabase"."organization_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_counters', '"better_supabase"."usage_counters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_events', '"better_supabase"."usage_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_distinct', '"better_supabase"."usage_distinct"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_billed_periods', '"better_supabase"."usage_billed_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_quotas', '"better_supabase"."usage_quotas"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_native_subscriptions', '"better_supabase"."billing_native_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_customers', '"better_supabase"."billing_customers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_subscriptions', '"better_supabase"."billing_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_grants', '"better_supabase"."drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drive_grants', '"better_supabase"."drive_drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_node_texts', '"better_supabase"."drive_node_texts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guests', '"better_supabase"."guests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guest_grants', '"better_supabase"."guest_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.comment_tasks', '"better_supabase"."comment_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachments', '"better_supabase"."attachments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_document_types', '"better_supabase"."attachment_document_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.retention_policies', '"better_supabase"."retention_policies"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.retention_log', '"better_supabase"."retention_log"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.data_subject_requests', '"better_supabase"."data_subject_requests"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retention_settings', '"better_supabase"."fiscal_retention_settings"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retained', '"better_supabase"."fiscal_retained"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_archive', '"better_supabase"."fiscal_archive"', 'tenant_id', false, '{}'::text[], false),
    ('organization', 'better_supabase.sso_domains', '"better_supabase"."sso_domains"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sso_providers', '"better_supabase"."sso_providers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_groups', '"better_supabase"."scim_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_group_roles', '"better_supabase"."scim_group_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_steps', '"better_supabase"."enrollment_steps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invite_codes', '"better_supabase"."invite_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.streams', '"better_supabase"."streams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_credentials', '"better_supabase"."workflow_credentials"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.chat_installations', '"better_supabase"."chat_installations"', 'tenant_id', false, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.inboxes', '"better_supabase"."inboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_teams', '"better_supabase"."inbox_teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversations', '"better_supabase"."inbox_conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversation_events', '"better_supabase"."inbox_conversation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_details', '"better_supabase"."inbox_message_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_deliveries', '"better_supabase"."inbox_message_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_inbound_events', '"better_supabase"."inbox_inbound_events"', 'tenant_id', true, array['headers']::text[], true),
    ('organization', 'better_supabase.inbox_message_templates', '"better_supabase"."inbox_message_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'tenant_id', true, array['search_tsv']::text[], true),
    ('organization', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_policies', '"better_supabase"."ai_tool_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_document_reviews', '"better_supabase"."knowledge_document_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collections', '"better_supabase"."knowledge_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memories', '"better_supabase"."memories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agents', '"better_supabase"."agents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_versions', '"better_supabase"."agent_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connector_servers', '"better_supabase"."connector_servers"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_cache_entries', '"better_supabase"."ai_cache_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_provider_keys', '"better_supabase"."ai_provider_keys"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_batch_items', '"better_supabase"."ai_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_sequences', '"better_supabase"."number_sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_rules', '"better_supabase"."number_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.teams', '"better_supabase"."teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.team_members', '"better_supabase"."team_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tags', '"better_supabase"."tags"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.taggings', '"better_supabase"."taggings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_history', '"better_supabase"."status_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_stages', '"better_supabase"."status_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_lifecycles', '"better_supabase"."subject_lifecycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_definitions', '"better_supabase"."field_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_values', '"better_supabase"."field_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.share_links', '"better_supabase"."share_links"', 'tenant_id', true, array['token_hash', 'password_hash']::text[], true),
    ('organization', 'better_supabase.recurrence_rules', '"better_supabase"."recurrence_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reminders', '"better_supabase"."reminders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_records', '"better_supabase"."import_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_chunks', '"better_supabase"."import_chunks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.import_pulls', '"better_supabase"."import_pulls"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.import_mappings', '"better_supabase"."import_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_dry_run_keys', '"better_supabase"."import_dry_run_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shared_views', '"better_supabase"."shared_views"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.relations', '"better_supabase"."relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.products', '"better_supabase"."products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_options', '"better_supabase"."product_options"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_option_values', '"better_supabase"."product_option_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variants', '"better_supabase"."product_variants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_values', '"better_supabase"."product_variant_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_price_lists', '"better_supabase"."catalog_price_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_prices', '"better_supabase"."product_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_categories', '"better_supabase"."catalog_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_categories', '"better_supabase"."product_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_collections', '"better_supabase"."product_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_products', '"better_supabase"."collection_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_storefronts', '"better_supabase"."catalog_storefronts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channels', '"better_supabase"."catalog_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channel_products', '"better_supabase"."catalog_channel_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_translations', '"better_supabase"."product_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_translations', '"better_supabase"."product_variant_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_media', '"better_supabase"."product_media"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_identifiers', '"better_supabase"."product_identifiers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_relations', '"better_supabase"."product_relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_items', '"better_supabase"."supplier_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_item_mappings', '"better_supabase"."supplier_item_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_groups', '"better_supabase"."discount_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_group_parties', '"better_supabase"."discount_group_parties"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_rules', '"better_supabase"."discount_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.search_documents', '"better_supabase"."search_documents"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.metric_points', '"better_supabase"."metric_points"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.calendars', '"better_supabase"."calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_event_alarms', '"better_supabase"."calendar_event_alarms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resources', '"better_supabase"."booking_resources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_availability', '"better_supabase"."booking_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_exceptions', '"better_supabase"."booking_exceptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_services', '"better_supabase"."booking_services"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bookings', '"better_supabase"."bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_seats', '"better_supabase"."booking_seats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resource_links', '"better_supabase"."booking_resource_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_policies', '"better_supabase"."booking_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_charges', '"better_supabase"."booking_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.versions', '"better_supabase"."versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reactions', '"better_supabase"."reactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reaction_scores', '"better_supabase"."reaction_scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'tenant_id', true, array['token_hash']::text[], false),
    ('organization', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.documents', '"better_supabase"."documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_snapshots', '"better_supabase"."document_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_transactions', '"better_supabase"."ledger_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_entries', '"better_supabase"."ledger_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_balances', '"better_supabase"."ledger_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_holds', '"better_supabase"."ledger_holds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_locations', '"better_supabase"."inventory_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_levels', '"better_supabase"."stock_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_reservations', '"better_supabase"."stock_reservations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfers', '"better_supabase"."stock_transfers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfer_lines', '"better_supabase"."stock_transfer_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_orders', '"better_supabase"."purchase_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_lines', '"better_supabase"."purchase_order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_tax_lines', '"better_supabase"."purchase_order_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisitions', '"better_supabase"."purchase_requisitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisition_lines', '"better_supabase"."purchase_requisition_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipts', '"better_supabase"."inventory_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipt_lines', '"better_supabase"."inventory_receipt_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_items', '"better_supabase"."stock_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_bins', '"better_supabase"."stock_bins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lots', '"better_supabase"."stock_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_serials', '"better_supabase"."stock_serials"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_buckets', '"better_supabase"."stock_buckets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_allocations', '"better_supabase"."stock_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_counts', '"better_supabase"."stock_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_count_lines', '"better_supabase"."stock_count_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.carts', '"better_supabase"."carts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_lines', '"better_supabase"."cart_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_shipping_rates', '"better_supabase"."order_shipping_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.orders', '"better_supabase"."orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_lines', '"better_supabase"."order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_payments', '"better_supabase"."order_payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillments', '"better_supabase"."order_fulfillments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillment_lines', '"better_supabase"."order_fulfillment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_returns', '"better_supabase"."order_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_return_lines', '"better_supabase"."order_return_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_refunds', '"better_supabase"."order_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotions', '"better_supabase"."promotions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_codes', '"better_supabase"."promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_promotion_codes', '"better_supabase"."cart_promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_redemptions', '"better_supabase"."promotion_redemptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_discounts', '"better_supabase"."document_discounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forms', '"better_supabase"."forms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_answer_keys', '"better_supabase"."form_answer_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signatures', '"better_supabase"."signatures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.service_principals', '"better_supabase"."service_principals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.templates', '"better_supabase"."templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_applications', '"better_supabase"."template_applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedule_runs', '"better_supabase"."template_schedule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_kinds', '"better_supabase"."case_kinds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cases', '"better_supabase"."cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_actions', '"better_supabase"."case_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deals', '"better_supabase"."deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_contacts', '"better_supabase"."deal_contacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_lines', '"better_supabase"."deal_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_openings', '"better_supabase"."job_openings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.applications', '"better_supabase"."applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.interviews', '"better_supabase"."interviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_knockout_questions', '"better_supabase"."job_knockout_questions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_knockout_answers', '"better_supabase"."application_knockout_answers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_retention', '"better_supabase"."application_retention"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_items', '"better_supabase"."work_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.work_item_specification_lines', '"better_supabase"."work_item_specification_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_material_lines', '"better_supabase"."work_item_material_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_projects', '"better_supabase"."work_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iterations', '"better_supabase"."iterations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.milestones', '"better_supabase"."milestones"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_cadences', '"better_supabase"."iteration_cadences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_snapshots', '"better_supabase"."iteration_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipelines', '"better_supabase"."pipelines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stages', '"better_supabase"."pipeline_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_transitions', '"better_supabase"."pipeline_transitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.companies', '"better_supabase"."companies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.people', '"better_supabase"."people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.company_people', '"better_supabase"."company_people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_terms', '"better_supabase"."payment_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_delivery_preferences', '"better_supabase"."document_delivery_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.person_identities', '"better_supabase"."person_identities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_locations', '"better_supabase"."party_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_bank_accounts', '"better_supabase"."party_bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_channels', '"better_supabase"."party_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activities', '"better_supabase"."activities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activity_subjects', '"better_supabase"."activity_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternative_sets', '"better_supabase"."quote_alternative_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternatives', '"better_supabase"."quote_alternatives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_groups', '"better_supabase"."quote_line_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_terms', '"better_supabase"."quote_line_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quotes', '"better_supabase"."quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_lines', '"better_supabase"."quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_versions', '"better_supabase"."quote_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_version_lines', '"better_supabase"."quote_version_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_tax_lines', '"better_supabase"."quote_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoices', '"better_supabase"."invoices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_lines', '"better_supabase"."invoice_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_charges', '"better_supabase"."invoice_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_levels', '"better_supabase"."invoice_dunning_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_runs', '"better_supabase"."invoice_dunning_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_run_items', '"better_supabase"."invoice_dunning_run_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_history', '"better_supabase"."invoice_dunning_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_allocations', '"better_supabase"."invoice_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_open_items', '"better_supabase"."invoice_open_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_line_sources', '"better_supabase"."invoice_line_sources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approval_levels', '"better_supabase"."invoice_approval_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approvals', '"better_supabase"."invoice_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_endpoints', '"better_supabase"."e_invoice_endpoints"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_deliveries', '"better_supabase"."e_invoice_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_policies', '"better_supabase"."sla_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_calendars', '"better_supabase"."sla_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_escalations', '"better_supabase"."sla_escalations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_clocks', '"better_supabase"."sla_clocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.goals', '"better_supabase"."goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employees', '"better_supabase"."employees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_contracts', '"better_supabase"."employee_contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collection_entries', '"better_supabase"."subject_collection_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hostnames', '"better_supabase"."hostnames"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_items', '"better_supabase"."moderation_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_actions', '"better_supabase"."moderation_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_statements', '"better_supabase"."moderation_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reviews', '"better_supabase"."reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.review_stats', '"better_supabase"."review_stats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_types', '"better_supabase"."leave_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automations', '"better_supabase"."automations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_versions', '"better_supabase"."automation_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_evaluations', '"better_supabase"."automation_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_occurrences', '"better_supabase"."automation_occurrences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_locations', '"better_supabase"."asset_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assets', '"better_supabase"."assets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_assignments', '"better_supabase"."asset_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicles', '"better_supabase"."asset_vehicles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_depreciations', '"better_supabase"."asset_depreciations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_models', '"better_supabase"."score_models"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scores', '"better_supabase"."scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.passes', '"better_supabase"."passes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pass_check_ins', '"better_supabase"."pass_check_ins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rates', '"better_supabase"."time_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_invoice_entries', '"better_supabase"."time_invoice_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_card_debits', '"better_supabase"."hours_card_debits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approval_entries', '"better_supabase"."hours_approval_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charge_rules', '"better_supabase"."billing_charge_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charges', '"better_supabase"."billing_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leases', '"better_supabase"."leases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lease_charges', '"better_supabase"."lease_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_categories', '"better_supabase"."expense_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_lines', '"better_supabase"."expense_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_funds', '"better_supabase"."donation_funds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pledges', '"better_supabase"."pledges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_receipts', '"better_supabase"."donation_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donations', '"better_supabase"."donations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_stops', '"better_supabase"."dispatch_route_stops"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_phases', '"better_supabase"."work_order_phases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_dependencies', '"better_supabase"."work_order_dependencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipments', '"better_supabase"."shipments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_packages', '"better_supabase"."shipment_packages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_tracking_events', '"better_supabase"."shipment_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_lines', '"better_supabase"."shipment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.intrastat_lines', '"better_supabase"."intrastat_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contracts', '"better_supabase"."contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_obligations', '"better_supabase"."contract_obligations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_frameworks', '"better_supabase"."control_frameworks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.controls', '"better_supabase"."controls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.evidence_tasks', '"better_supabase"."evidence_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.compliance_policies', '"better_supabase"."compliance_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_components', '"better_supabase"."incident_status_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_component_history', '"better_supabase"."incident_status_component_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incidents', '"better_supabase"."incidents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_impacts', '"better_supabase"."incident_impacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortems', '"better_supabase"."incident_postmortems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortem_actions', '"better_supabase"."incident_postmortem_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_profiles', '"better_supabase"."incident_regulatory_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_pages', '"better_supabase"."incident_status_pages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.courses', '"better_supabase"."courses"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_modules', '"better_supabase"."course_modules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lessons', '"better_supabase"."course_lessons"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversations', '"better_supabase"."conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.messages', '"better_supabase"."messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_record_mentions', '"better_supabase"."message_record_mentions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_summaries', '"better_supabase"."thread_summaries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.channels', '"better_supabase"."channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timeline_entries', '"better_supabase"."timeline_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.mail_threads', '"better_supabase"."mail_threads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_messages', '"better_supabase"."mail_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracked_links', '"better_supabase"."mail_tracked_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracking_events', '"better_supabase"."mail_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_thread_subjects', '"better_supabase"."mail_thread_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segments', '"better_supabase"."segments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segment_members', '"better_supabase"."segment_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queues', '"better_supabase"."assignment_queues"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignments', '"better_supabase"."assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrichments', '"better_supabase"."enrichments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshots', '"better_supabase"."forecast_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshot_deals', '"better_supabase"."forecast_snapshot_deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_changes', '"better_supabase"."field_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sequences', '"better_supabase"."sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lead_score_checks', '"better_supabase"."lead_score_checks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.posts', '"better_supabase"."posts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_types', '"better_supabase"."qualification_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_requirements', '"better_supabase"."qualification_requirements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualifications', '"better_supabase"."qualifications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_matrices', '"better_supabase"."risk_matrices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risks', '"better_supabase"."risks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_templates', '"better_supabase"."shift_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shifts', '"better_supabase"."shifts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_codes', '"better_supabase"."tax_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_rates', '"better_supabase"."tax_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_tax_lines', '"better_supabase"."invoice_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_returns', '"better_supabase"."tax_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eu_sales_list_lines', '"better_supabase"."eu_sales_list_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_vat_filings', '"better_supabase"."tax_vat_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_schedules', '"better_supabase"."accounting_recognition_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_rows', '"better_supabase"."accounting_recognition_rows"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_settings', '"better_supabase"."accounting_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_accounts', '"better_supabase"."accounting_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_account_roles', '"better_supabase"."accounting_account_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_setup', '"better_supabase"."accounting_posting_setup"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_gaps', '"better_supabase"."accounting_posting_gaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_rgs_mappings', '"better_supabase"."accounting_rgs_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_import_reports', '"better_supabase"."accounting_import_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_journals', '"better_supabase"."accounting_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_periods', '"better_supabase"."accounting_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entries', '"better_supabase"."accounting_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entry_lines', '"better_supabase"."accounting_entry_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimensions', '"better_supabase"."accounting_dimensions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_values', '"better_supabase"."accounting_dimension_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_defaults', '"better_supabase"."accounting_dimension_defaults"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_rules', '"better_supabase"."accounting_dimension_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_blocks', '"better_supabase"."accounting_dimension_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_rules', '"better_supabase"."accounting_allocation_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_targets', '"better_supabase"."accounting_allocation_targets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_runs', '"better_supabase"."accounting_allocation_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_settings', '"better_supabase"."accounting_consolidation_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entities', '"better_supabase"."accounting_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_accounts', '"better_supabase"."accounting_interentity_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_links', '"better_supabase"."accounting_interentity_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_rates', '"better_supabase"."accounting_consolidation_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_groups', '"better_supabase"."accounting_consolidation_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_members', '"better_supabase"."accounting_consolidation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_fx_rates', '"better_supabase"."accounting_fx_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_opening_balances', '"better_supabase"."accounting_opening_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budgets', '"better_supabase"."accounting_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budget_lines', '"better_supabase"."accounting_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_assignments', '"better_supabase"."acknowledgement_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_purposes', '"better_supabase"."consent_purposes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consents', '"better_supabase"."consents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_receipts', '"better_supabase"."consent_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observation_definitions', '"better_supabase"."observation_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observations', '"better_supabase"."observations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medications', '"better_supabase"."medications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_orders', '"better_supabase"."medication_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_administrations', '"better_supabase"."medication_administrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plans', '"better_supabase"."care_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_problems', '"better_supabase"."care_plan_problems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_goals', '"better_supabase"."care_plan_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_actions', '"better_supabase"."care_plan_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_programs', '"better_supabase"."inspection_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspections', '"better_supabase"."inspections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_findings', '"better_supabase"."inspection_findings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.boms', '"better_supabase"."boms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_centers', '"better_supabase"."work_centers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_operations', '"better_supabase"."bom_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_components', '"better_supabase"."bom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_orders', '"better_supabase"."production_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_order_operations', '"better_supabase"."production_order_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_consumptions', '"better_supabase"."production_consumptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lot_links', '"better_supabase"."stock_lot_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_accounts', '"better_supabase"."bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_rules', '"better_supabase"."bank_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_statements', '"better_supabase"."bank_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_transactions', '"better_supabase"."bank_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_matches', '"better_supabase"."bank_matches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_connections', '"better_supabase"."bank_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payment_batches', '"better_supabase"."payment_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_batch_items', '"better_supabase"."payment_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meetings', '"better_supabase"."meetings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_agenda_items', '"better_supabase"."meeting_agenda_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_decisions', '"better_supabase"."meeting_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_action_items', '"better_supabase"."meeting_action_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entities', '"better_supabase"."legal_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entity_settings', '"better_supabase"."legal_entity_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_products', '"better_supabase"."funding_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_awards', '"better_supabase"."funding_awards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_deliveries', '"better_supabase"."funding_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claims', '"better_supabase"."funding_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claim_lines', '"better_supabase"."funding_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_runs', '"better_supabase"."payroll_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plans', '"better_supabase"."maintenance_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plan_parts', '"better_supabase"."maintenance_plan_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meters', '"better_supabase"."maintenance_meters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_lines', '"better_supabase"."warranty_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_renditions', '"better_supabase"."dam_renditions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_templates', '"better_supabase"."document_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_text_blocks', '"better_supabase"."document_text_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rendered_documents', '"better_supabase"."rendered_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_methods', '"better_supabase"."lims_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_competencies', '"better_supabase"."appraisal_competencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_review_ratings', '"better_supabase"."appraisal_review_ratings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_goals', '"better_supabase"."appraisal_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lines', '"better_supabase"."pick_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.count_plans', '"better_supabase"."count_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.putaway_rules', '"better_supabase"."putaway_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bin_slots', '"better_supabase"."bin_slots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.variant_sizes', '"better_supabase"."variant_sizes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_lines', '"better_supabase"."rfq_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_suppliers', '"better_supabase"."rfq_suppliers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quote_lines', '"better_supabase"."rfq_quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tills', '"better_supabase"."tills"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_rules', '"better_supabase"."care_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.periods', '"better_supabase"."periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plans', '"better_supabase"."commission_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plan_versions', '"better_supabase"."commission_plan_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_plans', '"better_supabase"."commission_payout_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commissions', '"better_supabase"."commissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referrals', '"better_supabase"."referrals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_product_versions', '"better_supabase"."advisory_product_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sbom_components', '"better_supabase"."sbom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vulnerabilities', '"better_supabase"."vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisories', '"better_supabase"."advisories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_vulnerabilities', '"better_supabase"."advisory_vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_revisions', '"better_supabase"."advisory_revisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_versions', '"better_supabase"."prompt_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_labels', '"better_supabase"."prompt_labels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_datasets', '"better_supabase"."eval_datasets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_runs', '"better_supabase"."eval_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_calibrations', '"better_supabase"."eval_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_monitors', '"better_supabase"."eval_monitors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_policies', '"better_supabase"."guardrail_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_decisions', '"better_supabase"."guardrail_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_sets', '"better_supabase"."option_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_set_items', '"better_supabase"."option_set_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_rates', '"better_supabase"."rental_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rentals', '"better_supabase"."rentals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_lines', '"better_supabase"."rental_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_periods', '"better_supabase"."rental_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_installments', '"better_supabase"."financing_installments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plans', '"better_supabase"."subscription_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plan_prices', '"better_supabase"."subscription_plan_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_lines', '"better_supabase"."subscription_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_periods', '"better_supabase"."subscription_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_events', '"better_supabase"."subscription_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_changes', '"better_supabase"."subscription_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_lots', '"better_supabase"."value_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_movements', '"better_supabase"."value_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_links', '"better_supabase"."document_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reports', '"better_supabase"."reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_panels', '"better_supabase"."report_panels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connections', '"better_supabase"."sync_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.sync_id_maps', '"better_supabase"."sync_id_maps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_states', '"better_supabase"."sync_states"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.sync_connection_cursors', '"better_supabase"."sync_connection_cursors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connection_webhook_keys', '"better_supabase"."sync_connection_webhook_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_recipients', '"better_supabase"."campaign_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_conversions', '"better_supabase"."campaign_conversions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_test_sends', '"better_supabase"."campaign_test_sends"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calls', '"better_supabase"."calls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.phone_numbers', '"better_supabase"."phone_numbers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.holiday_calendars', '"better_supabase"."holiday_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.public_holidays', '"better_supabase"."public_holidays"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_updates', '"better_supabase"."sick_leave_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rules', '"better_supabase"."time_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_lines', '"better_supabase"."time_rule_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_billing_methods', '"better_supabase"."project_billing_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_phase_fees', '"better_supabase"."project_phase_fees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budget_lines', '"better_supabase"."project_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_candidates', '"better_supabase"."duplicate_candidates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_merges', '"better_supabase"."duplicate_merges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connections', '"better_supabase"."connections"', 'tenant_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('organization', 'better_supabase.connection_syncs', '"better_supabase"."connection_syncs"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.connection_mappings', '"better_supabase"."connection_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_accounts', '"better_supabase"."payment_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payments', '"better_supabase"."payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_disputes', '"better_supabase"."payment_disputes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.credit_accounts', '"better_supabase"."credit_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.credit_grants', '"better_supabase"."credit_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.credit_transactions', '"better_supabase"."credit_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.credit_allowances', '"better_supabase"."credit_allowances"', 'tenant_id', true, '{}'::text[], true)
  ) as t(subject, name, tbl, col, purge, omit, exported)
  ) as t(subject, name, tbl, col, purge, omit, exported)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.deal_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select x."updated_at" from "better_supabase"."deals" x
  where x."id" = better_supabase.try_column_type(deal_updated_at.subject_id, (null::"better_supabase"."deals")."id")
$function$;

CREATE OR REPLACE FUNCTION better_supabase.delete_credit_allowance (
  tenant uuid,
  plan   text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = delete_credit_allowance.tenant or (x."tenant_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  perform "better_supabase".emit_event('credit_allowance.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.deleted',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'removed a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.delete_credit_rate (
  meter text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  perform "better_supabase".emit_event('credit_rate.deleted', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.deleted',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'removed a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  return true;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.estimate_credits (
  tenant  uuid,
  actions jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "better_supabase"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "better_supabase"."credit_accounts" x where x."tenant_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.expire_credits (
  max_rows integer DEFAULT 500
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."tenant_id" from "better_supabase"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "better_supabase"."credit_grants" x
      where x."tenant_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "better_supabase"."credit_lock"(v_tenant);
    perform "better_supabase"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.extend_rental (
  rental_id uuid,
  ends_at   timestamp with time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "better_supabase"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "better_supabase"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "better_supabase"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.extended', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.extended',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'extended a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.form_submission_lead (
  submission_id uuid,
  lead_config   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_sub "better_supabase"."form_submissions"%rowtype;
  v_form "better_supabase"."forms"%rowtype;
  v_tenant uuid;
  v_email text;
  v_phone text;
  v_name text;
  v_company_name text;
  v_title text;
  v_notes text;
  v_person uuid;
  v_company uuid;
  v_deal uuid;
  v_owner uuid;
  v_pipeline uuid;
  v_stage uuid;
  v_matched boolean := false;
  v_source jsonb;
  v_lead jsonb;
  v_fill jsonb;
  v_pick jsonb;
  v_claims text;
begin
  select * into v_sub from "better_supabase"."form_submissions" x where x."id" = form_submission_lead.submission_id;
  select * into v_form from "better_supabase"."forms" x where x."id" = v_sub."form_id";
  v_tenant := v_sub."tenant_id";
  v_email := lower(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'email')), ''));
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    v_email := null;
  end if;
  v_phone := nullif(better_supabase.normalize_phone(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'phone')), ''), lead_config ->> 'region'), '');
  v_name := left(coalesce(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'name')), ''), nullif(concat_ws(' ', nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'givenName')), ''), nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'lastName')), '')), ''), v_email, v_phone), 300);
  v_company_name := left(nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'company')), ''), 300);
  v_title := nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'title')), '');
  v_notes := nullif(btrim(v_sub."answers" ->> (lead_config -> 'fields' ->> 'notes')), '');
  if v_name is null then
    return null;
  end if;
  v_source := jsonb_strip_nulls(jsonb_build_object('formId', v_form."id", 'formKey', v_form."key", 'submissionId', v_sub."id", 'at', now())) || coalesce(v_sub."attribution", '{}'::jsonb);
  v_lead := jsonb_strip_nulls(jsonb_build_object('name', v_name, 'email', v_email, 'phone', v_phone, 'company', v_company_name, 'title', v_title, 'notes', v_notes, 'source', v_source));
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_form_submission_convert"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using form_submission_lead.submission_id, v_lead;
    end if;
  end;
  v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  if coalesce((lead_config ->> 'dedupe')::boolean, true) then
    if v_email is not null then
      select x."id" into v_person from "better_supabase"."people" x
      where x."tenant_id" = v_tenant and x."email" = v_email and x."archived_at" is null and x."merged_into" is null
      limit 1;
    end if;
    if v_person is null and v_phone is not null then
      select x."id" into v_person from "better_supabase"."people" x
      where x."tenant_id" = v_tenant and x."phone" = v_phone and x."archived_at" is null and x."merged_into" is null
      order by x."created_at", x."id"
      limit 1;
    end if;
  end if;
  v_matched := v_person is not null;
  if v_person is null then
    -- Without dedupe a second person never takes an email another one has.
    v_person := ("better_supabase"."upsert_person"(v_tenant, null, jsonb_strip_nulls(jsonb_build_object(
      'name', v_name,
      'email', case when not exists (
        select 1 from "better_supabase"."people" y where y."tenant_id" = v_tenant and y."email" = v_email and y."archived_at" is null) then v_email end, 'phone', v_phone, 'title', v_title, 'lifecycle', lead_config ->> 'lifecycle'))) ->> 'id')::uuid;
  else
    -- A known person keeps what it has; the lead fills only its blanks.
    select jsonb_strip_nulls(jsonb_build_object(
        'email', case when x."email" is null and not exists (
          select 1 from "better_supabase"."people" y where y."tenant_id" = v_tenant and y."email" = v_email and y."archived_at" is null) then v_email end,
        'phone', case when x."phone" is null then v_phone end,
        'title', case when x."title" is null then v_title end))
    into v_fill
    from "better_supabase"."people" x where x."id" = v_person;
    if v_fill <> '{}'::jsonb then
      perform "better_supabase"."upsert_person"(v_tenant, v_person, v_fill);
    end if;
  end if;
  update "better_supabase"."people" x set "metadata" = coalesce(x."metadata", '{}'::jsonb) || jsonb_build_object('lastLeadSource', v_source)
    || case when coalesce(x."metadata" ? 'leadSource', false) then '{}'::jsonb else jsonb_build_object('leadSource', v_source) end
  where x."id" = v_person;
  if v_company_name is not null then
    select x."id" into v_company from "better_supabase"."companies" x
    where x."tenant_id" = v_tenant and lower(x."name") = lower(v_company_name)
      and x."archived_at" is null and x."merged_into" is null
    order by x."created_at", x."id"
    limit 1;
    if v_company is null and v_email is not null then
      select x."id" into v_company from "better_supabase"."companies" x
      where x."tenant_id" = v_tenant and x."domain" = split_part(v_email, '@', 2)
        and x."archived_at" is null and x."merged_into" is null
      limit 1;
    end if;
    if v_company is null then
      v_company := ("better_supabase"."upsert_company"(v_tenant, null, jsonb_build_object('name', v_company_name)) ->> 'id')::uuid;
    end if;
    if not exists (select 1 from "better_supabase"."company_people" x where x."company_id" = v_company and x."person_id" = v_person) then
      perform "better_supabase"."set_company_person"(v_company, v_person, null,
        not exists (select 1 from "better_supabase"."company_people" x where x."company_id" = v_company and x."is_primary"));
    end if;
  end if;
  if coalesce((lead_config ->> 'assign')::boolean, true) then
    select x."owner_id" into v_owner from "better_supabase"."people" x where x."id" = v_person;
    if v_owner is null then
      v_pick := "better_supabase"."assign_subject"(v_tenant, 'person', v_person::text, (select to_jsonb(x) from "better_supabase"."people" x where x."id" = v_person));
      v_owner := case when pg_input_is_valid(coalesce(v_pick ->> 'userId', ''), 'uuid') then (v_pick ->> 'userId')::uuid end;
      if v_owner is not null then
        perform "better_supabase"."upsert_person"(v_tenant, v_person, jsonb_build_object('ownerId', v_owner));
      end if;
    end if;
  else
    select x."owner_id" into v_owner from "better_supabase"."people" x where x."id" = v_person;
  end if;
  if jsonb_typeof(lead_config -> 'deal') = 'object' then
    if lead_config -> 'deal' ? 'pipeline' then
      select x."id" into v_pipeline from "better_supabase"."pipelines" x
      where x."tenant_id" = v_tenant and x."subject_type" = 'deal' and x."scope_id" is null
        and x."key" = lead_config -> 'deal' ->> 'pipeline' and x."archived_at" is null;
    end if;
    if v_pipeline is not null and lead_config -> 'deal' ? 'stage' then
      select x."id" into v_stage from "better_supabase"."pipeline_stages" x
      where x."pipeline_id" = v_pipeline and x."key" = lead_config -> 'deal' ->> 'stage' and x."archived_at" is null;
    end if;
    select x."id" into v_deal from "better_supabase"."deals" x
    join "better_supabase"."deal_contacts" c on c."deal_id" = x."id"
    where x."tenant_id" = v_tenant and c."contact_type" = 'person' and c."contact_id" = v_person::text
      and x."outcome" = 'open' and x."archived_at" is null
      and (v_pipeline is null or x."pipeline_id" = v_pipeline)
    order by x."created_at" desc
    limit 1;
    if v_deal is null then
      v_deal := ("better_supabase"."create_deal"(v_tenant, jsonb_strip_nulls(jsonb_build_object(
        'name', left(replace(replace(replace(coalesce(lead_config -> 'deal' ->> 'name', '{company}'), '{name}', v_name), '{company}', coalesce(v_company_name, v_name)), '{form}', v_form."title"), 300),
        'closeOn', current_date + coalesce((lead_config -> 'deal' ->> 'closeInDays')::integer, 30),
        'currency', lead_config -> 'deal' ->> 'currency',
        'company', case when v_company is null then null else jsonb_build_object('type', 'company', 'id', v_company::text) end,
        'ownerId', v_owner,
        'pipelineId', v_pipeline,
        'stageId', v_stage,
        'note', v_notes, 'source', 'form:' || v_form."key")),
        jsonb_build_array(jsonb_build_object('type', 'person', 'id', v_person::text, 'primary', true))) ->> 'id')::uuid;
    end if;
  end if;
  if jsonb_typeof(lead_config -> 'activity') = 'string' then
    perform "better_supabase"."log_activity"(v_tenant, jsonb_strip_nulls(jsonb_build_object(
      'type', lead_config ->> 'activity',
      'title', left('Form: ' || v_form."title", 500),
      'body', concat_ws(E'\n\n', v_notes,
        (select string_agg(a.key || ': ' || a.value, E'\n' order by a.key) from jsonb_each_text(v_sub."answers") a),
        (select string_agg(a.key || ': ' || a.value, E'\n' order by a.key) from jsonb_each_text(v_source - 'at') a)),
      'ownerId', v_owner,
      'doneAt', now())),
      jsonb_build_array(jsonb_build_object('type', 'person', 'id', v_person::text))
        || case when v_deal is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('type', 'deal', 'id', v_deal::text)) end
        || case when v_company is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('type', 'company', 'id', v_company::text)) end);
  end if;
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  perform "better_supabase".emit_event('form_submission.converted', jsonb_build_object('organizationId', v_tenant, 'subjectType', 'person', 'subjectId', v_person::text, 'id', v_sub."id", 'formId', v_sub."form_id", 'personId', v_person, 'companyId', v_company, 'dealId', v_deal, 'matched', v_matched), 'form-submissions/' || v_sub."id"::text, (v_tenant)::text, null, 'better-supabase/forms');
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_form_submission_convert"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using form_submission_lead.submission_id, v_person;
    end if;
  end;
  return jsonb_build_object('subjectType', 'person', 'subjectId', v_person::text);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.form_submission_save (
  form_id       uuid,
  answers       jsonb,
  subject_type  text,
  subject_id    text,
  respondent    uuid,
  source        text,
  draft         boolean,
  submission_id uuid,
  attribution   jsonb   DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_form "better_supabase"."forms"%rowtype;
  v_schema jsonb;
  v_definition jsonb;
  v_grade jsonb;
  v_limit integer;
  v_errors text[];
  v_row "better_supabase"."form_submissions"%rowtype;
  v_link jsonb;
begin
  select * into v_form from "better_supabase"."forms" x where x."id" = form_submission_save.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  if v_form."status" <> 'open' then
    raise exception 'this form isn''t taking submissions' using errcode = '55000', hint = 'FORM_CLOSED';
  end if;
  if jsonb_typeof(form_submission_save.answers) is distinct from 'object' then
    raise exception 'answers must be an object' using errcode = '22023', hint = 'FORM_ANSWERS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_form_submission"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using form_submission_save.form_id, form_submission_save.answers;
    end if;
  end;
  if not form_submission_save.draft then
    select x."schema", x."definition" into v_schema, v_definition from "better_supabase"."form_versions" x where x."id" = v_form."current_version_id";
    v_errors := extensions.jsonschema_validation_errors(v_schema::json, form_submission_save.answers::json);
    if cardinality(v_errors) > 0 then
      raise exception '%.answers does not match its JSON Schema: %', 'form_submissions', array_to_string(v_errors, '; ')
      using errcode = '23514', column = 'answers', detail = to_jsonb(v_errors)::text, hint = 'JSON_SCHEMA_INVALID';
    end if;
    v_grade := "better_supabase"."form_score"(v_definition, (select a."answers" from "better_supabase"."form_answer_keys" a where a."version_id" = v_form."current_version_id"), form_submission_save.answers);
  end if;
  v_limit := (v_definition ->> 'timeLimit')::integer;
  if v_limit is not null and form_submission_save.submission_id is null then
    raise exception 'this form is timed: start it before submitting' using errcode = '55000', hint = 'FORM_TIME_NOT_STARTED';
  end if;
  if form_submission_save.submission_id is not null then
    select * into v_row from "better_supabase"."form_submissions" x where x."id" = form_submission_save.submission_id for update;
    if not found or v_row."form_id" <> form_submission_save.form_id or v_row."respondent_id" is distinct from form_submission_save.respondent then
      raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
    end if;
    if v_row."status" <> 'draft' then
      raise exception 'only a draft submission can change' using errcode = '55000', hint = 'FORM_SUBMISSION_LOCKED';
    end if;
    if v_limit is not null and now() > v_row."created_at" + make_interval(secs => v_limit + 5) then
      raise exception 'the time limit of this form has passed' using errcode = '55000', hint = 'FORM_TIME_EXPIRED';
    end if;
    update "better_supabase"."form_submissions" x set
      "version_id" = v_form."current_version_id",
      "answers" = form_submission_save.answers,
      "status" = case when form_submission_save.draft then 'draft' else 'submitted' end,
      "submitted_at" = case when form_submission_save.draft then null else now() end,
      "subject_type" = coalesce(form_submission_save.subject_type, x."subject_type"),
      "subject_id" = coalesce(form_submission_save.subject_id, x."subject_id"),
      "attribution" = coalesce(form_submission_save.attribution, x."attribution"),
      "score" = (v_grade ->> 'score')::numeric,
      "max_score" = (v_grade ->> 'maxScore')::numeric,
      "passed" = (v_grade ->> 'passed')::boolean,
      "updated_at" = now()
    where x."id" = form_submission_save.submission_id
    returning * into v_row;
  else
    insert into "better_supabase"."form_submissions" ("tenant_id", "form_id", "version_id", "subject_type", "subject_id", "respondent_id", "answers", "status", "source", "submitted_at", "score", "max_score", "passed", "attribution")
    values (v_form."tenant_id", v_form."id", v_form."current_version_id", form_submission_save.subject_type, form_submission_save.subject_id, form_submission_save.respondent, form_submission_save.answers,
      case when form_submission_save.draft then 'draft' else 'submitted' end, form_submission_save.source,
      case when form_submission_save.draft then null else now() end, (v_grade ->> 'score')::numeric, (v_grade ->> 'maxScore')::numeric, (v_grade ->> 'passed')::boolean, form_submission_save.attribution)
    returning * into v_row;
  end if;
  if not form_submission_save.draft then
    if v_row."subject_type" is null then
      case v_form."key"

        when 'contact' then v_link := "better_supabase"."form_submission_lead"(v_row."id", '{"fields":{"name":"name","email":"email","phone":"phone","company":"company","notes":"message"},"lifecycle":"lead","region":"NL","dedupe":true,"deal":{"pipeline":"sales","stage":"qualified","name":"{company}: website lead"},"assign":true,"activity":"note"}'::jsonb);
        else v_link := null;
      end case;
      if v_link ->> 'subjectType' is not null and v_link ->> 'subjectId' is not null then
        update "better_supabase"."form_submissions" x
          set "subject_type" = v_link ->> 'subjectType', "subject_id" = v_link ->> 'subjectId'
          where x."id" = v_row."id"
          returning * into v_row;
      end if;
    end if;
    perform "better_supabase".emit_event('form_submission.submitted', jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'source', v_row."source", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed"), 'form-submissions/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/forms');
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_form_submission"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_form_submission (
  submission_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = get_form_submission.submission_id;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."respondent_id" = auth.uid(), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_rental (
  rental_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.grant_credits (
  tenant uuid,
  item   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "better_supabase"."credit_grants" x where x."tenant_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(grant_credits.tenant);
  perform "better_supabase"."credit_sync"(grant_credits.tenant);
  v_id := "better_supabase"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.import_activity (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid := (import_activity.item ->> 'tenant')::uuid;
  v_data jsonb := import_activity.item -> 'data';
  v_resolved jsonb := coalesce(import_activity.item -> 'resolved', '{}'::jsonb);
  v_type text := nullif(lower(btrim(v_data ->> 'type')), '');
  v_title text := nullif(btrim(v_data ->> 'title'), '');
  v_done timestamptz := case when pg_input_is_valid(coalesce(v_data ->> 'doneAt', ''), 'timestamptz') then (v_data ->> 'doneAt')::timestamptz end;
  v_owner uuid;
  v_warnings jsonb := '[]'::jsonb;
  v_subjects jsonb;
  v_id uuid;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_type is null then
    raise exception 'an activity needs a type' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_title is null then
    v_title := initcap(replace(v_type, '_', ' '));
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_TITLE_FALLBACK', 'message', 'the activity has no title; it is named after its type'));
  end if;
  if v_done is null and coalesce((v_data ->> 'done')::boolean, false) then
    v_done := coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'dueAt', ''), 'timestamptz') then (v_data ->> 'dueAt')::timestamptz end, now());
  end if;
  if nullif(v_data ->> 'ownerId', '') is not null or nullif(v_data ->> 'ownerEmail', '') is not null then
    v_owner := case when pg_input_is_valid(coalesce(v_data ->> 'ownerId', ''), 'uuid') then (v_data ->> 'ownerId')::uuid end;
    if v_owner is null then
      select u.id into v_owner from auth.users u where lower(u.email) = lower(btrim(v_data ->> 'ownerEmail')) limit 1;
    end if;
    if v_owner is null or not exists (select 1 from "public"."memberships" om where om."organization_id" = v_tenant and om."user_id" = v_owner) then
      v_owner := null;
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_OWNER_UNKNOWN', 'message', 'the owner is not a member of this organization'));
    end if;
  end if;
  v_subjects := coalesce((
    select jsonb_agg(x.subject order by x.n)
    from (
      select 1 as n, jsonb_build_object('type', 'deal', 'id', coalesce(v_resolved ->> 'deal', v_data ->> 'dealId')) as subject
      where coalesce(v_resolved ->> 'deal', v_data ->> 'dealId') is not null
      union all
      select 2, jsonb_build_object('type', 'person', 'id', coalesce(v_resolved ->> 'person', v_data ->> 'personId'))
      where coalesce(v_resolved ->> 'person', v_data ->> 'personId') is not null
      union all
      select 3, jsonb_build_object('type', 'company', 'id', coalesce(v_resolved ->> 'company', v_data ->> 'companyId'))
      where coalesce(v_resolved ->> 'company', v_data ->> 'companyId') is not null
      union all
      select 3 + s.n::int, s.value
      from jsonb_array_elements(case when jsonb_typeof(v_data -> 'subjects') = 'array' then v_data -> 'subjects' else '[]'::jsonb end) with ordinality s(value, n)
    ) x
  ), '[]'::jsonb);
  if import_activity.subject_id is not null then
    select x."id" into v_id from "better_supabase"."activities" x
    where x."id" = better_supabase.try_column_type(import_activity.subject_id, (null::"better_supabase"."activities")."id") and x."tenant_id" = v_tenant;
  end if;
  if v_id is null then
    v_id := ("better_supabase"."log_activity"(v_tenant, jsonb_strip_nulls(jsonb_build_object('type', v_type, 'title', v_title, 'body', v_data ->> 'body', 'outcome', nullif(v_data ->> 'outcome', ''), 'ownerId', v_owner, 'dueAt', case when pg_input_is_valid(coalesce(v_data ->> 'dueAt', ''), 'timestamptz') then (v_data ->> 'dueAt')::timestamptz end, 'doneAt', v_done, 'durationSeconds', case when pg_input_is_valid(coalesce(v_data ->> 'durationSeconds', ''), 'integer') then (v_data ->> 'durationSeconds')::integer end)), v_subjects) ->> 'id')::uuid;
  else
    perform "better_supabase"."update_activity"(v_id, jsonb_strip_nulls(jsonb_build_object('type', v_type, 'title', v_title, 'body', v_data ->> 'body', 'outcome', nullif(v_data ->> 'outcome', ''), 'ownerId', v_owner, 'dueAt', case when pg_input_is_valid(coalesce(v_data ->> 'dueAt', ''), 'timestamptz') then (v_data ->> 'dueAt')::timestamptz end, 'doneAt', v_done, 'durationSeconds', case when pg_input_is_valid(coalesce(v_data ->> 'durationSeconds', ''), 'integer') then (v_data ->> 'durationSeconds')::integer end)) || jsonb_build_object('doneAt', v_done, 'outcome', nullif(v_data ->> 'outcome', '')), v_subjects);
  end if;
  if (case when pg_input_is_valid(coalesce(v_data ->> 'createdAt', ''), 'timestamptz') then (v_data ->> 'createdAt')::timestamptz end) is not null then
    update "better_supabase"."activities" x set "created_at" = (v_data ->> 'createdAt')::timestamptz
    where x."id" = v_id and x."created_at" is distinct from (v_data ->> 'createdAt')::timestamptz;
  end if;
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select x."updated_at" from "better_supabase"."activities" x where x."id" = v_id), 'warnings', v_warnings);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.import_apply_batch (
  run    uuid,
  entity text,
  items  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_run_id uuid := import_apply_batch.run;
  v_entity text := import_apply_batch.entity;
  v_items jsonb := import_apply_batch.items;
  v_run "better_supabase"."import_runs";
  v_item jsonb;
  v_call jsonb;
  v_key text;
  v_scope text;
  v_data jsonb;
  v_hash text;
  v_source_at timestamptz;
  v_diff jsonb := '[]'::jsonb;
  v_rec "better_supabase"."import_records";
  v_other text;
  v_found boolean;
  v_done boolean;
  v_subject_id text;
  v_subject_type text;
  v_current timestamptz;
  v_owned text;
  v_natural text;
  v_ref_map jsonb := '{}'::jsonb;
  v_resolved jsonb := '{}'::jsonb;
  v_out jsonb;
  v_subjects jsonb;
  v_subject jsonb;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_unchanged integer := 0;
  v_conflicted integer := 0;
  v_conflict_keys jsonb := '[]'::jsonb;
  v_errors jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_issue text;
  v_message text;
  v_hint text;
  v_known jsonb;
  v_seen text[] := '{}';
  v_slot text;
  v_pending jsonb[] := '{}';
  v_calls jsonb[] := '{}';
  v_pending_keys text[] := '{}';
  v_raw jsonb;
  v_results jsonb[];
  v_p jsonb;
  v_i integer;
begin
  select * into v_run from "better_supabase"."import_runs" r where r."id" = v_run_id;
  if v_entity <> all (array['organization_profile', 'attachment', 'data_lifecycle_row', 'field_value', 'supplier_item', 'product_identifier', 'discount_group', 'discount_rule', 'party_discount_group', 'product', 'product_category', 'stock_count', 'stock_allocation', 'stock_serial', 'order', 'pipeline', 'pipeline_stage', 'payment_term', 'document_delivery_preference', 'party', 'party_contact', 'contact_method', 'party_location', 'party_bank_account', 'activity', 'deal', 'quote', 'invoice', 'credit_note', 'open_item', 'invoice_allocation', 'meter_reading', 'due_check', 'asset', 'asset_identifier', 'accounting_account', 'accounting_journal', 'accounting_entry', 'accounting_opening_balance', 'tax_code', 'tax_rate', 'document_template', 'document_text_block', 'customer', 'customer_row', 'customer_note']::text[]) then
    raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
  end if;
  if jsonb_typeof(v_items) <> 'array' then
    raise exception 'items must be an array of { key, scope, data, refs }' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  v_ref_map := coalesce((
    select jsonb_object_agg(hit.field || chr(31) || hit.scope || chr(31) || hit.key, hit.subject)
    from (
      select distinct on (wanted.field, wanted.scope, wanted.key)
        wanted.field, wanted.scope, wanted.key, found."subject_id" as subject
      from (
        select distinct ref.field, ref.entity, coalesce(item.value ->> 'scope', '') as scope, item.value -> 'refs' ->> ref.field as key
        from jsonb_array_elements(v_items) item(value)
        cross join (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier'), ('customer', 'customer', 'customer_note')) as ref(field, entity, target)
        where ref.target = v_entity
      ) wanted
      join "better_supabase"."import_records" found
        on found."tenant_id" = v_run."tenant_id"
        and found."source" = v_run."source"
        and found."entity" = wanted.entity
        and found."external_key" = wanted.key
        and found."role" = 'primary'
        and (found."scope" = wanted.scope or found."scope" in (
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = wanted.scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? wanted.entity)
        ))
      where wanted.key is not null
      order by wanted.field, wanted.scope, wanted.key, (found."scope" = wanted.scope) desc
    ) hit
  ), '{}'::jsonb);
  v_known := coalesce((
    select jsonb_object_agg(k."scope" || chr(31) || k."external_key", to_jsonb(k))
    from "better_supabase"."import_records" k
    where k."tenant_id" = v_run."tenant_id" and k."source" = v_run."source"
      and k."entity" = v_entity and k."role" = 'primary'
      and (k."scope", k."external_key") in (
        select coalesce(e.value ->> 'scope', ''), e.value ->> 'key' from jsonb_array_elements(v_items) e
      )
  ), '{}'::jsonb);

  for v_item in
    select e.value from jsonb_array_elements(v_items) e
    order by e.value #>> '{data,orderBy}', e.value #>> '{data,readAt}', e.value ->> 'key'
  loop
    v_issue := null;
    v_key := v_item ->> 'key';
    v_scope := coalesce(v_item ->> 'scope', '');
    v_data := v_item -> 'data';

    if v_key is null or v_key = '' or jsonb_typeof(v_data) is distinct from 'object' then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', 'IMPORT_ITEM_INVALID', 'message', 'an item needs a key and a data object'));
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', 'IMPORT_ITEM_INVALID', 'an item needs a key and a data object');
      continue;
    end if;

    if v_scope || chr(31) || v_key = any (v_pending_keys) then
      if cardinality(v_pending) > 0 then
          begin
            case v_entity
          when 'product' then
            v_subject_type := 'product';
            v_raw := "better_supabase"."import_product_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_count' then
            v_subject_type := 'stock_count';
            v_raw := "better_supabase"."import_stock_count_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_allocation' then
            v_subject_type := 'stock_allocation';
            v_raw := "better_supabase"."import_stock_allocation_batch"(v_run_id, to_jsonb(v_calls));
        when 'party' then
            v_subject_type := 'party';
            v_raw := "better_supabase"."import_party_batch"(v_run_id, to_jsonb(v_calls));
        when 'customer' then
            v_subject_type := 'customer';
            v_raw := "public"."import_customer_batch"(v_run_id, to_jsonb(v_calls));
            else
              v_raw := null;
            end case;
            if jsonb_typeof(v_raw) is distinct from 'array' or jsonb_array_length(v_raw) <> cardinality(v_pending) then
              raise exception 'a batch target returns one result per item' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
            end if;
            v_results := array(select e.value from jsonb_array_elements(v_raw) e);
          exception when others then
            v_results := null;
          end;
          for v_i in 1 .. cardinality(v_pending) loop
            v_p := v_pending[v_i];
            v_key := v_p ->> 'key';
            v_scope := v_p ->> 'scope';
            v_hash := v_p ->> 'hash';
            v_found := (v_p ->> 'found')::boolean;
            v_subject_id := v_p ->> 'subjectId';
            begin
              if v_results is null then
                v_call := v_calls[v_i];
                case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      when 'customer' then
        v_subject_type := 'customer';
        v_out := "public"."import_customer"(v_run_id, v_call, v_subject_id);
      when 'customer_row' then
        v_subject_type := 'customer';
        v_out := "public"."import_customer"(v_run_id, v_call, v_subject_id);
      when 'customer_note' then
        v_subject_type := 'note';
        v_out := "public"."import_customer_note"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;
              else
                v_out := v_results[v_i];
                if jsonb_typeof(v_out) = 'object' and v_out ? 'error' then
                  raise exception '%', coalesce(v_out -> 'error' ->> 'message', 'the import target refused the item')
                    using hint = coalesce(v_out -> 'error' ->> 'code', 'IMPORT_ITEM_INVALID');
                end if;
              end if;
              v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  
            exception when others then
              get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
              v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            end;
          end loop;
          v_pending := '{}';
          v_calls := '{}';
          v_pending_keys := '{}';
        end if;
    end if;

    begin
      v_done := false;
      v_slot := v_scope || chr(31) || v_key;
      if v_slot = any (v_seen) then
        select * into v_rec from "better_supabase"."import_records" x
        where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_scope
          and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary';
        v_found := found;
      elsif v_known ? v_slot then
        v_rec := jsonb_populate_record(null::"better_supabase"."import_records", v_known -> v_slot);
        v_found := true;
      else
        v_rec := null;
        v_found := false;
      end if;
      v_seen := v_seen || v_slot;
      v_source_at := nullif(v_item ->> 'sourceUpdatedAt', '')::timestamptz;
      if v_found and v_source_at is not null and v_rec."source_updated_at" is not null and v_source_at <= v_rec."source_updated_at" then
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        v_hash := case when jsonb_typeof(v_item -> 'hash') = 'string' and length(v_item ->> 'hash') between 1 and 256 then v_item ->> 'hash' else encode(extensions.digest(v_data::text, 'sha256'), 'hex') end;
      end if;

      if v_done then
        null;
      elsif not v_found then
        v_natural := null;
        case v_entity
        when 'pipeline' then
          v_natural := "better_supabase"."pipeline_id"(v_run."tenant_id", v_item);
        when 'party_bank_account' then
          v_natural := "better_supabase"."party_bank_account_id"(v_run."tenant_id", v_item);
          else null;
        end case;
        if v_natural is not null then
          v_found := true;
          v_rec."subject_id" := v_natural;
          v_rec."content_hash" := '';
        end if;
      end if;

      if v_done then
        null;
      elsif not v_found then
        -- A cloned administration reuses the subjects of the scope it aliases
        -- when the content is equal there.
        for v_other in
          select a."of" from jsonb_to_recordset(v_run."scope_aliases") as a(scope text, "of" text, entities jsonb)
          where a.scope = v_scope
            and (a.entities is null or jsonb_typeof(a.entities) <> 'array' or jsonb_array_length(a.entities) = 0 or a.entities ? v_entity)
        loop
          if exists (
            select 1 from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key and x."role" = 'primary' and x."content_hash" = v_hash
          ) then
            insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at")
            select x."tenant_id", x."source", v_scope, x."entity", x."external_key", x."role", x."subject_type", x."subject_id", x."content_hash", v_run_id, v_run_id, x."subject_imported_updated_at"
            from "better_supabase"."import_records" x
            where x."tenant_id" = v_run."tenant_id" and x."source" = v_run."source" and x."scope" = v_other
              and x."entity" = v_entity and x."external_key" = v_key
            on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do nothing;
            v_unchanged := v_unchanged + 1;
            v_done := true;
            exit;
          end if;
        end loop;
      elsif v_rec."content_hash" = v_hash then
        update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
        where x."tenant_id" = v_rec."tenant_id" and x."source" = v_rec."source" and x."scope" = v_rec."scope"
          and x."entity" = v_rec."entity" and x."external_key" = v_rec."external_key"
          and (x."last_run_id" is distinct from v_run_id or x."went_missing_at" is not null);
        v_unchanged := v_unchanged + 1;
        v_done := true;
      else
        -- A row a user changed after the last import stays as it is.
        v_current := null;
        v_owned := null;
        case v_entity
        when 'organization_profile' then
          v_current := "better_supabase"."organization_profile_updated_at"(v_rec."subject_id");
        when 'supplier_item' then
          v_current := "better_supabase"."supplier_item_updated_at"(v_rec."subject_id");
        when 'product_identifier' then
          v_current := "better_supabase"."product_identifier_updated_at"(v_rec."subject_id");
        when 'discount_group' then
          v_current := "better_supabase"."discount_group_updated_at"(v_rec."subject_id");
        when 'discount_rule' then
          v_current := "better_supabase"."discount_rule_updated_at"(v_rec."subject_id");
        when 'product' then
          v_current := "better_supabase"."product_updated_at"(v_rec."subject_id");
        when 'product_category' then
          v_current := "better_supabase"."product_category_updated_at"(v_rec."subject_id");
        when 'stock_count' then
          v_current := "better_supabase"."stock_count_updated_at"(v_rec."subject_id");
        when 'stock_allocation' then
          v_current := "better_supabase"."stock_allocation_updated_at"(v_rec."subject_id");
        when 'stock_serial' then
          v_current := "better_supabase"."stock_serial_updated_at"(v_rec."subject_id");
        when 'order' then
          v_current := "better_supabase"."order_updated_at"(v_rec."subject_id");
        when 'pipeline' then
          v_current := "better_supabase"."pipeline_updated_at"(v_rec."subject_id");
        when 'pipeline_stage' then
          v_current := "better_supabase"."pipeline_stage_updated_at"(v_rec."subject_id");
        when 'payment_term' then
          v_current := "better_supabase"."payment_term_updated_at"(v_rec."subject_id");
        when 'document_delivery_preference' then
          v_current := "better_supabase"."document_delivery_preference_updated_at"(v_rec."subject_id");
        when 'party' then
          v_current := "better_supabase"."party_updated_at"(v_rec."subject_id");
        when 'party_contact' then
          v_current := "better_supabase"."party_contact_updated_at"(v_rec."subject_id");
        when 'contact_method' then
          v_current := "better_supabase"."contact_method_updated_at"(v_rec."subject_id");
        when 'party_location' then
          v_current := "better_supabase"."party_location_updated_at"(v_rec."subject_id");
        when 'party_bank_account' then
          v_current := "better_supabase"."party_bank_account_updated_at"(v_rec."subject_id");
        when 'activity' then
          v_current := "better_supabase"."activity_updated_at"(v_rec."subject_id");
        when 'deal' then
          v_current := "better_supabase"."deal_updated_at"(v_rec."subject_id");
        when 'quote' then
          v_current := "better_supabase"."quote_updated_at"(v_rec."subject_id");
        when 'invoice' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'credit_note' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'open_item' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'invoice_allocation' then
          v_current := "better_supabase"."invoice_updated_at"(v_rec."subject_id");
        when 'due_check' then
          v_current := "better_supabase"."due_check_updated_at"(v_rec."subject_id");
        when 'asset' then
          v_current := "better_supabase"."asset_updated_at"(v_rec."subject_id");
        when 'asset_identifier' then
          v_current := "better_supabase"."asset_identifier_updated_at"(v_rec."subject_id");
        when 'tax_code' then
          v_current := "better_supabase"."tax_code_updated_at"(v_rec."subject_id");
        when 'document_template' then
          v_current := "better_supabase"."document_template_updated_at"(v_rec."subject_id");
        when 'document_text_block' then
          v_current := "better_supabase"."document_text_block_updated_at"(v_rec."subject_id");
        when 'customer' then
          v_current := "public"."import_customer_updated_at"(v_rec."subject_id");
        when 'customer_row' then
          v_current := "public"."import_customer_updated_at"(v_rec."subject_id");
          else null;
        end case;
        null;
        if v_owned is not null and v_rec."owned_hash" is not null and v_owned is distinct from v_rec."owned_hash" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        elsif v_owned is not null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "subject_imported_updated_at" = v_current, "owned_hash" = v_owned
          where x."id" = v_rec."id";
        elsif v_owned is null and v_current is not null and v_rec."subject_imported_updated_at" is not null and v_current > v_rec."subject_imported_updated_at" then
          update "better_supabase"."import_records" x set "last_run_id" = v_run_id, "went_missing_at" = null
          where x."id" = v_rec."id";
          v_conflicted := v_conflicted + 1;
          v_issue := 'conflict';
          v_done := true;
        end if;
      end if;

      if v_issue = 'conflict' then
        if jsonb_array_length(v_conflict_keys) < 100 then
          v_conflict_keys := v_conflict_keys || to_jsonb(v_key);
        end if;
        perform "better_supabase"."import_note_issue"(v_run_id, v_entity, v_key, 'conflict', 'IMPORT_CONFLICT', 'the subject changed after the last import');
      else
        perform "better_supabase"."import_clear_issues"(v_run_id, v_entity, v_key);
      end if;

      if not v_done and v_run."dry_run" and jsonb_typeof(v_item -> 'previous') = 'object' and jsonb_array_length(v_diff) < 20 then
        v_diff := v_diff || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'fields', (
          select coalesce(jsonb_agg(jsonb_build_object('field', k, 'old', v_item -> 'previous' -> k, 'new', v_data -> k)), '[]'::jsonb)
          from jsonb_object_keys(v_data) k where (v_data -> k) is distinct from (v_item -> 'previous' -> k))));
      end if;
      if not v_done then
        v_subject_id := case when v_found then v_rec."subject_id" else null end;
        v_call := v_item || jsonb_build_object('tenant', v_run."tenant_id", 'scope', v_scope);
        v_resolved := coalesce((
    select jsonb_object_agg(ref.field, v_ref_map ->> (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field)))
    from (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier'), ('customer', 'customer', 'customer_note')) as ref(field, entity, target)
    where ref.target = v_entity
      and v_item -> 'refs' ->> ref.field is not null
      and v_ref_map ? (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field))
  ), '{}'::jsonb);
  v_warnings := v_warnings || coalesce((
    select jsonb_agg(jsonb_build_object(
      'entity', v_entity,
      'key', v_item -> 'refs' ->> ref.field,
      'code', 'IMPORT_REF_MISSING',
      'message', 'missing ref ' || ref.field
    ))
    from (values ('supplier', 'supplier', 'supplier_item'), ('customer', 'customer', 'supplier_item'), ('tax', 'tax_code', 'product'), ('product', 'product', 'product_category'), ('category', 'category', 'product_category'), ('pipeline', 'pipeline', 'pipeline_stage'), ('billTo', 'party', 'party'), ('company', 'party', 'party_contact'), ('person', 'party', 'party_contact'), ('party', 'party', 'contact_method'), ('party', 'party', 'party_location'), ('party', 'party', 'party_bank_account'), ('deal', 'deal', 'activity'), ('person', 'party', 'activity'), ('company', 'party', 'activity'), ('company', 'party', 'deal'), ('person', 'party', 'deal'), ('pipeline', 'pipeline', 'deal'), ('stage', 'pipeline_stage', 'deal'), ('asset', 'asset', 'due_check'), ('asset', 'asset', 'asset_identifier'), ('customer', 'customer', 'customer_note')) as ref(field, entity, target)
    where ref.target = v_entity
      and v_item -> 'refs' ->> ref.field is not null
      and not (v_ref_map ? (ref.field || chr(31) || v_scope || chr(31) || (v_item -> 'refs' ->> ref.field)))
  ), '[]'::jsonb);
  v_call := v_call || jsonb_build_object('resolved', v_resolved);
        if v_entity = any (array['product', 'stock_count', 'stock_allocation', 'party', 'customer']::text[]) then
            v_pending := v_pending || jsonb_build_object('subjectId', v_subject_id, 'found', v_found, 'key', v_key, 'scope', v_scope, 'hash', v_hash);
            v_calls := v_calls || (v_call || jsonb_build_object('subjectId', v_subject_id));
            v_pending_keys := v_pending_keys || (v_scope || chr(31) || v_key);
          else
            case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      when 'customer' then
        v_subject_type := 'customer';
        v_out := "public"."import_customer"(v_run_id, v_call, v_subject_id);
      when 'customer_row' then
        v_subject_type := 'customer';
        v_out := "public"."import_customer"(v_run_id, v_call, v_subject_id);
      when 'customer_note' then
        v_subject_type := 'note';
        v_out := "public"."import_customer_note"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;

            v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  
          end if;
      end if;
    exception when others then
      get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
      v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
      perform "better_supabase"."import_note_issue"(v_run_id, v_entity, coalesce(v_key, ''), 'error', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), v_message);
    end;
  end loop;

  if cardinality(v_pending) > 0 then
          begin
            case v_entity
          when 'product' then
            v_subject_type := 'product';
            v_raw := "better_supabase"."import_product_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_count' then
            v_subject_type := 'stock_count';
            v_raw := "better_supabase"."import_stock_count_batch"(v_run_id, to_jsonb(v_calls));
        when 'stock_allocation' then
            v_subject_type := 'stock_allocation';
            v_raw := "better_supabase"."import_stock_allocation_batch"(v_run_id, to_jsonb(v_calls));
        when 'party' then
            v_subject_type := 'party';
            v_raw := "better_supabase"."import_party_batch"(v_run_id, to_jsonb(v_calls));
        when 'customer' then
            v_subject_type := 'customer';
            v_raw := "public"."import_customer_batch"(v_run_id, to_jsonb(v_calls));
            else
              v_raw := null;
            end case;
            if jsonb_typeof(v_raw) is distinct from 'array' or jsonb_array_length(v_raw) <> cardinality(v_pending) then
              raise exception 'a batch target returns one result per item' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
            end if;
            v_results := array(select e.value from jsonb_array_elements(v_raw) e);
          exception when others then
            v_results := null;
          end;
          for v_i in 1 .. cardinality(v_pending) loop
            v_p := v_pending[v_i];
            v_key := v_p ->> 'key';
            v_scope := v_p ->> 'scope';
            v_hash := v_p ->> 'hash';
            v_found := (v_p ->> 'found')::boolean;
            v_subject_id := v_p ->> 'subjectId';
            begin
              if v_results is null then
                v_call := v_calls[v_i];
                case v_entity
      when 'organization_profile' then
        v_subject_type := 'organization_profile';
        v_out := "better_supabase"."import_organization_profile"(v_run_id, v_call, v_subject_id);
      when 'attachment' then
        v_subject_type := 'attachment';
        v_out := "better_supabase"."import_attachment"(v_run_id, v_call, v_subject_id);
      when 'data_lifecycle_row' then
        v_subject_type := 'data_lifecycle_row';
        v_out := "better_supabase"."restore_data_row"(v_run_id, v_call, v_subject_id);
      when 'field_value' then
        v_subject_type := 'field_value';
        v_out := "better_supabase"."import_field_value"(v_run_id, v_call, v_subject_id);
      when 'supplier_item' then
        v_subject_type := 'supplier_item';
        v_out := "better_supabase"."import_supplier_item"(v_run_id, v_call, v_subject_id);
      when 'product_identifier' then
        v_subject_type := 'product_identifier';
        v_out := "better_supabase"."import_product_identifier"(v_run_id, v_call, v_subject_id);
      when 'discount_group' then
        v_subject_type := 'discount_group';
        v_out := "better_supabase"."import_discount_group"(v_run_id, v_call, v_subject_id);
      when 'discount_rule' then
        v_subject_type := 'discount_rule';
        v_out := "better_supabase"."import_discount_rule"(v_run_id, v_call, v_subject_id);
      when 'party_discount_group' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party_discount_group"(v_run_id, v_call, v_subject_id);
      when 'product' then
        v_subject_type := 'product';
        v_out := "better_supabase"."import_product"(v_run_id, v_call, v_subject_id);
      when 'product_category' then
        v_subject_type := 'product_category';
        v_out := "better_supabase"."import_product_category"(v_run_id, v_call, v_subject_id);
      when 'stock_count' then
        v_subject_type := 'stock_count';
        v_out := "better_supabase"."import_stock_count"(v_run_id, v_call, v_subject_id);
      when 'stock_allocation' then
        v_subject_type := 'stock_allocation';
        v_out := "better_supabase"."import_stock_allocation"(v_run_id, v_call, v_subject_id);
      when 'stock_serial' then
        v_subject_type := 'stock_serial';
        v_out := "better_supabase"."import_stock_serial"(v_run_id, v_call, v_subject_id);
      when 'order' then
        v_subject_type := 'order';
        v_out := "better_supabase"."import_order"(v_run_id, v_call, v_subject_id);
      when 'pipeline' then
        v_subject_type := 'pipeline';
        v_out := "better_supabase"."import_pipeline"(v_run_id, v_call, v_subject_id);
      when 'pipeline_stage' then
        v_subject_type := 'pipeline_stage';
        v_out := "better_supabase"."import_pipeline_stage"(v_run_id, v_call, v_subject_id);
      when 'payment_term' then
        v_subject_type := 'payment_term';
        v_out := "better_supabase"."import_payment_term"(v_run_id, v_call, v_subject_id);
      when 'document_delivery_preference' then
        v_subject_type := 'document_delivery_preference';
        v_out := "better_supabase"."import_document_delivery_preference"(v_run_id, v_call, v_subject_id);
      when 'party' then
        v_subject_type := 'party';
        v_out := "better_supabase"."import_party"(v_run_id, v_call, v_subject_id);
      when 'party_contact' then
        v_subject_type := 'party_contact';
        v_out := "better_supabase"."import_party_contact"(v_run_id, v_call, v_subject_id);
      when 'contact_method' then
        v_subject_type := 'contact_method';
        v_out := "better_supabase"."import_contact_method"(v_run_id, v_call, v_subject_id);
      when 'party_location' then
        v_subject_type := 'party_location';
        v_out := "better_supabase"."import_party_location"(v_run_id, v_call, v_subject_id);
      when 'party_bank_account' then
        v_subject_type := 'party_bank_account';
        v_out := "better_supabase"."import_party_bank_account"(v_run_id, v_call, v_subject_id);
      when 'activity' then
        v_subject_type := 'activity';
        v_out := "better_supabase"."import_activity"(v_run_id, v_call, v_subject_id);
      when 'deal' then
        v_subject_type := 'deal';
        v_out := "better_supabase"."import_deal"(v_run_id, v_call, v_subject_id);
      when 'quote' then
        v_subject_type := 'quote';
        v_out := "better_supabase"."import_quote"(v_run_id, v_call, v_subject_id);
      when 'invoice' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_invoice"(v_run_id, v_call, v_subject_id);
      when 'credit_note' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_credit_note"(v_run_id, v_call, v_subject_id);
      when 'open_item' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_open_item"(v_run_id, v_call, v_subject_id);
      when 'invoice_allocation' then
        v_subject_type := 'invoice';
        v_out := "better_supabase"."import_allocation"(v_run_id, v_call, v_subject_id);
      when 'meter_reading' then
        v_subject_type := 'meter_reading';
        v_out := "better_supabase"."import_meter_reading"(v_run_id, v_call, v_subject_id);
      when 'due_check' then
        v_subject_type := 'due_check';
        v_out := "better_supabase"."import_due_check"(v_run_id, v_call, v_subject_id);
      when 'asset' then
        v_subject_type := 'asset';
        v_out := "better_supabase"."import_asset"(v_run_id, v_call, v_subject_id);
      when 'asset_identifier' then
        v_subject_type := 'asset_identifier';
        v_out := "better_supabase"."import_asset_identifier"(v_run_id, v_call, v_subject_id);
      when 'accounting_account' then
        v_subject_type := 'accounting_account';
        v_out := "better_supabase"."import_accounting_account"(v_run_id, v_call, v_subject_id);
      when 'accounting_journal' then
        v_subject_type := 'accounting_journal';
        v_out := "better_supabase"."import_accounting_journal"(v_run_id, v_call, v_subject_id);
      when 'accounting_entry' then
        v_subject_type := 'accounting_entry';
        v_out := "better_supabase"."import_accounting_entry"(v_run_id, v_call, v_subject_id);
      when 'accounting_opening_balance' then
        v_subject_type := 'accounting_opening_balance';
        v_out := "better_supabase"."import_accounting_opening_balance"(v_run_id, v_call, v_subject_id);
      when 'tax_code' then
        v_subject_type := 'tax_code';
        v_out := "better_supabase"."import_tax_code"(v_run_id, v_call, v_subject_id);
      when 'tax_rate' then
        v_subject_type := 'tax_rate';
        v_out := "better_supabase"."import_tax_rate"(v_run_id, v_call, v_subject_id);
      when 'document_template' then
        v_subject_type := 'document_template';
        v_out := "better_supabase"."import_document_template"(v_run_id, v_call, v_subject_id);
      when 'document_text_block' then
        v_subject_type := 'document_text_block';
        v_out := "better_supabase"."import_document_text_block"(v_run_id, v_call, v_subject_id);
      when 'customer' then
        v_subject_type := 'customer';
        v_out := "public"."import_customer"(v_run_id, v_call, v_subject_id);
      when 'customer_row' then
        v_subject_type := 'customer';
        v_out := "public"."import_customer"(v_run_id, v_call, v_subject_id);
      when 'customer_note' then
        v_subject_type := 'note';
        v_out := "public"."import_customer_note"(v_run_id, v_call, v_subject_id);
      else
        raise exception 'no import target for this entity' using errcode = '22023', hint = 'IMPORT_TARGET_UNKNOWN';
    end case;
              else
                v_out := v_results[v_i];
                if jsonb_typeof(v_out) = 'object' and v_out ? 'error' then
                  raise exception '%', coalesce(v_out -> 'error' ->> 'message', 'the import target refused the item')
                    using hint = coalesce(v_out -> 'error' ->> 'code', 'IMPORT_ITEM_INVALID');
                end if;
              end if;
              v_subjects := case jsonb_typeof(v_out) when 'array' then v_out else jsonb_build_array(v_out) end;
  if not exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and nullif(s.value ->> 'subjectId', '') is not null
  ) then
    raise exception 'the import target returned no primary subject' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;

  -- set_fixed_number(..., 'next_free') replaced a taken number.
  if nullif(current_setting('better_supabase.number_reassigned', true), '') is not null then
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_NUMBER_REASSIGNED', 'message', 'number ' || current_setting('better_supabase.number_reassigned', true) || ' was taken; the next free number was assigned', 'entity', v_entity, 'key', v_key));
    perform set_config('better_supabase.number_reassigned', '', true);
  end if;

  for v_subject in select s.value from jsonb_array_elements(v_subjects) s loop
    if jsonb_typeof(v_subject -> 'warnings') = 'array' then
      v_warnings := v_warnings || (select coalesce(jsonb_agg(w.value || jsonb_build_object('entity', v_entity, 'key', v_key)), '[]'::jsonb) from jsonb_array_elements(v_subject -> 'warnings') w);
    end if;
    insert into "better_supabase"."import_records" ("tenant_id", "source", "scope", "entity", "external_key", "role", "subject_type", "subject_id", "content_hash", "first_run_id", "last_run_id", "subject_imported_updated_at", "source_updated_at", "went_missing_at")
    values (
      v_run."tenant_id", v_run."source", v_scope, v_entity, v_key,
      coalesce(v_subject ->> 'role', 'primary'),
      coalesce(v_subject ->> 'subjectType', v_subject_type),
      v_subject ->> 'subjectId',
      v_hash, v_run_id, v_run_id,
      coalesce((v_subject ->> 'updatedAt')::timestamptz, now()),
      v_source_at,
      null
    )
    on conflict ("tenant_id", "source", "scope", "entity", "external_key", "role") do update set
      "subject_type" = excluded."subject_type",
      "subject_id" = excluded."subject_id",
      "content_hash" = excluded."content_hash",
      "last_run_id" = excluded."last_run_id",
      "subject_imported_updated_at" = excluded."subject_imported_updated_at",
      "source_updated_at" = coalesce(excluded."source_updated_at", "better_supabase"."import_records"."source_updated_at"),
      "went_missing_at" = null;
  end loop;

  -- A target that left its subject as it is (a posted entry, say) answers
  -- unchanged: true; the record still takes the new hash and run.
  if exists (
    select 1 from jsonb_array_elements(v_subjects) s
    where coalesce(s.value ->> 'role', 'primary') = 'primary' and s.value ->> 'unchanged' = 'true'
  ) then
    v_unchanged := v_unchanged + 1;
  elsif v_found then
    v_updated := v_updated + 1;
  else
    v_inserted := v_inserted + 1;
  end if;
  
            exception when others then
              get stacked diagnostics v_message = message_text, v_hint = pg_exception_hint;
              v_errors := v_errors || jsonb_build_array(jsonb_build_object('entity', v_entity, 'key', v_key, 'code', coalesce(nullif(v_hint, ''), 'IMPORT_ITEM_INVALID'), 'message', v_message));
            end;
          end loop;
          v_pending := '{}';
          v_calls := '{}';
          v_pending_keys := '{}';
        end if;

  perform "better_supabase"."import_note_warnings"(v_run_id, v_entity, v_warnings);

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'unchanged', v_unchanged, 'conflicted', v_conflicted, 'errors', v_errors) || case when jsonb_array_length(v_conflict_keys) > 0 then jsonb_build_object('conflictKeys', v_conflict_keys) else '{}'::jsonb end || case when jsonb_array_length(v_diff) > 0 then jsonb_build_object('diff', v_diff) else '{}'::jsonb end || case when jsonb_array_length(v_warnings) > 0 then jsonb_build_object('warnings', v_warnings) else '{}'::jsonb end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.import_deal (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid := (import_deal.item ->> 'tenant')::uuid;
  v_data jsonb := import_deal.item -> 'data';
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_outcome text := coalesce(lower(nullif(btrim(v_data ->> 'status'), '')), 'open');
  v_pipeline uuid := case when pg_input_is_valid(coalesce(coalesce(import_deal.item -> 'resolved' ->> 'pipeline', v_data ->> 'pipelineId'), ''), 'uuid') then (coalesce(import_deal.item -> 'resolved' ->> 'pipeline', v_data ->> 'pipelineId'))::uuid end;
  v_stage uuid := case when pg_input_is_valid(coalesce(coalesce(import_deal.item -> 'resolved' ->> 'stage', v_data ->> 'stageId'), ''), 'uuid') then (coalesce(import_deal.item -> 'resolved' ->> 'stage', v_data ->> 'stageId'))::uuid end;
  v_company text := nullif(coalesce(import_deal.item -> 'resolved' ->> 'company', v_data ->> 'companyId'), '');
  v_person text := nullif(coalesce(import_deal.item -> 'resolved' ->> 'person', v_data ->> 'personId'), '');
  v_owner uuid;
  v_owner_given boolean := nullif(v_data ->> 'ownerId', '') is not null or nullif(v_data ->> 'ownerEmail', '') is not null;
  v_close date := coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'closeOn', ''), 'date') then (v_data ->> 'closeOn')::date end, case when pg_input_is_valid(coalesce(v_data ->> 'closedAt', ''), 'timestamptz') then (v_data ->> 'closedAt')::timestamptz end::date);
  v_warnings jsonb := '[]'::jsonb;
  v_id uuid;
  v_current text;
  v_closing uuid;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_name is null then
    raise exception 'a deal needs a name' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_outcome not in ('open', 'won', 'lost') then
    raise exception 'a deal''s status is open, won or lost' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_close is null then
    v_close := current_date;
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_CLOSE_DATE_DEFAULT', 'message', 'the deal has no close date; it closes today'));
  end if;
  if v_stage is not null then
    select y."pipeline_id" into v_pipeline from "better_supabase"."pipeline_stages" y
    where y."id" = v_stage and y."tenant_id" = v_tenant and (v_pipeline is null or y."pipeline_id" = v_pipeline);
    if v_pipeline is null then
      raise exception 'the stage isn''t a stage of the deal''s pipeline in this organization' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
  elsif v_pipeline is not null and not exists (select 1 from "better_supabase"."pipelines" y where y."id" = v_pipeline and y."tenant_id" = v_tenant) then
    raise exception 'the pipeline isn''t one of this organization' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_company is not null and not (case 'company'
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_company)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_company)::uuid and s."id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_company)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_company)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_company)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_company)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"('company', v_company, 'read')) then
    raise exception 'the company isn''t one of this organization' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_person is not null and not (case 'person'
      when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."messages")."tenant_id"))
      when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."conversations")."tenant_id"))
      when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."channels")."tenant_id"))
      when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."companies")."tenant_id"))
      when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."people")."tenant_id"))
      when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."deals")."tenant_id"))
      when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."courses")."tenant_id"))
      when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."posts")."tenant_id"))
      when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."activities")."tenant_id"))
      when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."quotes")."tenant_id"))
      when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_items")."tenant_id"))
      when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_projects")."tenant_id"))
      when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."employees")."tenant_id"))
      when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."ledger_accounts")."tenant_id"))
      when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."invoices")."tenant_id"))
      when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."products")."tenant_id"))
      when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."product_variants")."tenant_id"))
      when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rfqs")."tenant_id"))
      when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tills")."tenant_id"))
      when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."orders")."tenant_id"))
      when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."calendar_events")."tenant_id"))
      when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bookings")."tenant_id"))
      when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."assets")."tenant_id"))
      when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."asset_locations")."tenant_id"))
      when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."leases")."tenant_id"))
      when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."rentals")."tenant_id"))
      when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."financing_agreements")."tenant_id"))
      when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."subscriptions")."tenant_id"))
      when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."value_wallets")."tenant_id"))
      when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_reports")."tenant_id"))
      when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."expense_lines")."tenant_id"))
      when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."donation_funds")."tenant_id"))
      when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."warranty_claims")."tenant_id"))
      when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_orders")."tenant_id"))
      when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."shipments")."tenant_id"))
      when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."contracts")."tenant_id"))
      when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."controls")."tenant_id"))
      when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."compliance_policies")."tenant_id"))
      when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."qualification_types")."tenant_id"))
      when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."risks")."tenant_id"))
      when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."cases")."tenant_id"))
      when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspections")."tenant_id"))
      when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_programs")."tenant_id"))
      when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."inspection_findings")."tenant_id"))
      when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."forms")."tenant_id"))
      when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meetings")."tenant_id"))
      when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."meeting_decisions")."tenant_id"))
      when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."maintenance_plans")."tenant_id"))
      when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."dam_usage_rights")."tenant_id"))
      when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."lims_samples")."tenant_id"))
      when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."tax_codes")."tenant_id"))
      when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."production_orders")."tenant_id"))
      when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."work_centers")."tenant_id"))
      when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."bank_accounts")."tenant_id"))
      when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."care_plans")."tenant_id"))
      when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."incidents")."tenant_id"))
      when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisories")."tenant_id"))
      when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."advisory_products")."tenant_id"))
      when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."vulnerabilities")."tenant_id"))
      when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."content_entries")."tenant_id"))
      when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."documents")."tenant_id"))
      when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_person)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."customers")."organization_id"))
      when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."drive_nodes")."tenant_id"))
      when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_person)::uuid and s."id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."organizations")."id"))
      when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_person)::uuid and s."tenant_id" = better_supabase.try_column_type(v_tenant::text, (null::"better_supabase"."applications")."tenant_id"))
      when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_person)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."change_requests")."organization_id"))
      when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_person)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."projects")."organization_id"))
      when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_person)::uuid and s."organization_id" = better_supabase.try_column_type(v_tenant::text, (null::"public"."tasks")."organization_id"))
      else false
    end and "better_supabase"."can_subject"('person', v_person, 'read')) then
    raise exception 'the person isn''t one of this organization' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if nullif(v_data ->> 'ownerId', '') is not null or nullif(v_data ->> 'ownerEmail', '') is not null then
    v_owner := case when pg_input_is_valid(coalesce(v_data ->> 'ownerId', ''), 'uuid') then (v_data ->> 'ownerId')::uuid end;
    if v_owner is null then
      select u.id into v_owner from auth.users u where lower(u.email) = lower(btrim(v_data ->> 'ownerEmail')) limit 1;
    end if;
    if v_owner is null or not exists (select 1 from "public"."memberships" om where om."organization_id" = v_tenant and om."user_id" = v_owner) then
      v_owner := null;
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_OWNER_UNKNOWN', 'message', 'the owner is not a member of this organization'));
    end if;
  end if;
  if import_deal.subject_id is not null then
    select x."id" into v_id from "better_supabase"."deals" x
    where x."id" = better_supabase.try_column_type(import_deal.subject_id, (null::"better_supabase"."deals")."id") and x."tenant_id" = v_tenant;
  end if;
  if v_id is null then
    v_id := ("better_supabase"."create_deal"(v_tenant, jsonb_strip_nulls(jsonb_build_object('name', v_name, 'closeOn', v_close, 'amount', case when pg_input_is_valid(coalesce(v_data ->> 'amount', ''), 'bigint') then (v_data ->> 'amount')::bigint end, 'currency', upper(nullif(btrim(v_data ->> 'currency'), '')), 'company', case when v_company is not null then jsonb_build_object('type', 'company', 'id', v_company) end, 'ownerId', v_owner, 'pipelineId', v_pipeline, 'stageId', v_stage, 'probability', case when pg_input_is_valid(coalesce(v_data ->> 'probability', ''), 'smallint') then (v_data ->> 'probability')::smallint end, 'valuePeriod', nullif(btrim(v_data ->> 'valuePeriod'), ''), 'source', nullif(btrim(v_data ->> 'source'), ''), 'nextStep', nullif(btrim(v_data ->> 'nextStep'), ''), 'note', nullif(btrim(v_data ->> 'note'), ''))), case when v_person is not null then jsonb_build_array(jsonb_build_object('type', 'person', 'id', v_person, 'primary', true)) end) ->> 'id')::uuid;
  else
    update "better_supabase"."deals" x set
      "name" = v_name,
      "expected_close_on" = v_close,
      "amount" = coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'amount', ''), 'bigint') then (v_data ->> 'amount')::bigint end, x."amount"),
      "currency" = coalesce(upper(nullif(btrim(v_data ->> 'currency'), '')), x."currency"),
      "company_type" = case when v_company is null then null else 'company' end,
      "company_id" = v_company,
      "owner_id" = case when v_owner_given then v_owner else x."owner_id" end,
      "probability" = case when pg_input_is_valid(coalesce(v_data ->> 'probability', ''), 'smallint') then (v_data ->> 'probability')::smallint end,
      "note" = nullif(btrim(v_data ->> 'note'), ''),
      "source" = nullif(btrim(v_data ->> 'source'), ''),
      "next_step" = nullif(btrim(v_data ->> 'nextStep'), '')
    where x."id" = v_id;
    if v_outcome = 'open' and v_stage is not null then
      update "better_supabase"."deals" x set "pipeline_id" = v_pipeline, "stage_id" = v_stage
      where x."id" = v_id and x."stage_id" is distinct from v_stage;
    end if;
    if v_person is not null then
      perform "better_supabase"."set_deal_contacts"(v_id, case when v_person is not null then jsonb_build_array(jsonb_build_object('type', 'person', 'id', v_person, 'primary', true)) end);
    end if;
    perform "better_supabase".emit_event('deal.updated', jsonb_build_object('organizationId', v_tenant, 'dealId', v_id, 'subjectType', 'deal', 'subjectId', v_id::text, 'name', v_name, 'fields', jsonb_build_array('name', 'closeOn', 'amount', 'currency', 'company', 'owner', 'probability', 'note', 'stage')), 'deals/' || v_id::text, (v_tenant::text)::text, null, 'better-supabase/deals');
  end if;
  select x."outcome"::text, x."pipeline_id" into v_current, v_pipeline from "better_supabase"."deals" x where x."id" = v_id;
  if v_outcome <> 'open' and v_current is distinct from v_outcome then
    select y."id" into v_closing from "better_supabase"."pipeline_stages" y
    where y."pipeline_id" = v_pipeline and y."archived_at" is null
      and y."outcome" = case v_outcome when 'won' then 'success' else 'failure' end
    order by y."rank" collate "C" limit 1;
    if v_closing is null then
      perform "better_supabase"."upsert_pipeline_stage"(v_pipeline, null, v_outcome, initcap(v_outcome), v_outcome,
        case v_outcome when 'won' then 100 else 0 end, null, null, null, null);
      select y."id" into v_closing from "better_supabase"."pipeline_stages" y where y."pipeline_id" = v_pipeline and y."key" = v_outcome;
      v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_STAGE_ADDED', 'message', 'the pipeline had no ' || v_outcome || ' stage; the import added one'));
    end if;
    update "better_supabase"."deals" x set "stage_id" = v_closing,
      "lost_reason" = case when v_outcome = 'lost' then nullif(btrim(v_data ->> 'lostReason'), '') end
    where x."id" = v_id;
  elsif v_outcome = 'open' and v_current is distinct from 'open' then
    update "better_supabase"."deals" x set "stage_id" = coalesce(v_stage, (
      select y."id" from "better_supabase"."pipeline_stages" y
      where y."pipeline_id" = v_pipeline and y."archived_at" is null and y."outcome" = 'open'
      order by y."rank" collate "C" limit 1))
    where x."id" = v_id;
  end if;
  update "better_supabase"."deals" x set
    "opened_on" = coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'openedOn', ''), 'timestamptz') then (v_data ->> 'openedOn')::timestamptz end::date, x."opened_on"),
    "closed_at" = case when x."outcome" <> 'open' then coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'closedAt', ''), 'timestamptz') then (v_data ->> 'closedAt')::timestamptz end, x."closed_at") end
  where x."id" = v_id
    and (x."opened_on" is distinct from coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'openedOn', ''), 'timestamptz') then (v_data ->> 'openedOn')::timestamptz end::date, x."opened_on")
      or (x."outcome" <> 'open' and x."closed_at" is distinct from coalesce(case when pg_input_is_valid(coalesce(v_data ->> 'closedAt', ''), 'timestamptz') then (v_data ->> 'closedAt')::timestamptz end, x."closed_at")));
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select x."updated_at" from "better_supabase"."deals" x where x."id" = v_id), 'warnings', v_warnings);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.import_entities()
  RETURNS text[]
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select array['organization_profile', 'attachment', 'data_lifecycle_row', 'field_value', 'supplier_item', 'product_identifier', 'discount_group', 'discount_rule', 'party_discount_group', 'product', 'product_category', 'stock_count', 'stock_allocation', 'stock_serial', 'order', 'pipeline', 'pipeline_stage', 'payment_term', 'document_delivery_preference', 'party', 'party_contact', 'contact_method', 'party_location', 'party_bank_account', 'activity', 'deal', 'quote', 'invoice', 'credit_note', 'open_item', 'invoice_allocation', 'meter_reading', 'due_check', 'asset', 'asset_identifier', 'accounting_account', 'accounting_journal', 'accounting_entry', 'accounting_opening_balance', 'tax_code', 'tax_rate', 'document_template', 'document_text_block', 'customer', 'customer_row', 'customer_note']::text[] $function$;

CREATE OR REPLACE FUNCTION better_supabase.import_pipeline (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid := (import_pipeline.item ->> 'tenant')::uuid;
  v_data jsonb := import_pipeline.item -> 'data';
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_type text := coalesce(nullif(v_data ->> 'subjectType', ''), 'deal');
  v_scope text := nullif(v_data ->> 'scopeId', '');
  v_key text := nullif(btrim(v_data ->> 'key'), '');
  v_id uuid;
  v_archived timestamptz;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_name is null then
    raise exception 'a pipeline needs a name' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_type is null then
    raise exception 'a pipeline needs a subjectType' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if import_pipeline.subject_id is not null then
    select x."id", x."archived_at", coalesce(v_key, x."key") into v_id, v_archived, v_key
    from "better_supabase"."pipelines" x
    where x."id" = better_supabase.try_column_type(import_pipeline.subject_id, (null::"better_supabase"."pipelines")."id")
      and x."tenant_id" = v_tenant;
  end if;
  if v_key is null then
    v_key := left(case when btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') ~ '^[a-z]' then btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') else 'p_' || btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') end, 56);
    if exists (
      select 1 from "better_supabase"."pipelines" x
      where x."tenant_id" = v_tenant and x."subject_type" = v_type
        and (x."scope_id" = v_scope or (x."scope_id" is null and v_scope is null))
        and x."key" = v_key and x."id" is distinct from v_id
    ) then
      v_key := v_key || '_' || left(md5(coalesce(import_pipeline.item ->> 'key', '')), 6);
    end if;
  end if;
  if v_archived is not null and not coalesce((v_data ->> 'archived')::boolean, false) then
    perform "better_supabase"."restore_pipeline"(v_id);
  end if;
  perform "better_supabase"."upsert_pipeline"(v_tenant, v_id, v_type, v_key, v_name, v_scope, (v_data ->> 'isDefault')::boolean);
  select x."id" into v_id from "better_supabase"."pipelines" x
  where x."tenant_id" = v_tenant and x."subject_type" = v_type
    and (x."scope_id" = v_scope or (x."scope_id" is null and v_scope is null)) and x."key" = v_key;
  if coalesce((v_data ->> 'archived')::boolean, false) then
    perform "better_supabase"."archive_pipeline"(v_id);
  end if;
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select x."updated_at" from "better_supabase"."pipelines" x where x."id" = v_id));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.import_pipeline_stage (
  run        uuid,
  item       jsonb,
  subject_id text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid := (import_pipeline_stage.item ->> 'tenant')::uuid;
  v_data jsonb := import_pipeline_stage.item -> 'data';
  v_pipeline uuid := nullif(coalesce(import_pipeline_stage.item -> 'resolved' ->> 'pipeline', v_data ->> 'pipelineId'), '')::uuid;
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_key text := nullif(btrim(v_data ->> 'key'), '');
  v_type text;
  v_category text;
  v_id uuid;
  v_archived timestamptz;
  v_new uuid;
  v_outcome text;
  v_closed uuid;
  v_last text;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_name is null or v_pipeline is null then
    raise exception 'a pipeline stage needs a name and a pipeline' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  select x."subject_type" into v_type from "better_supabase"."pipelines" x
  where x."id" = v_pipeline and x."tenant_id" = v_tenant;
  if v_type is null then
    raise exception 'the pipeline isn''t one of this organization' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  v_category := coalesce(nullif(v_data ->> 'category', ''), case v_type when 'deal' then 'open' when 'work_item' then 'triage' when 'maintenance_request' then 'triage' when 'application' then 'active' when 'case' then 'open' else null end);
  if import_pipeline_stage.subject_id is not null then
    select x."id", x."archived_at", coalesce(v_key, x."key") into v_id, v_archived, v_key
    from "better_supabase"."pipeline_stages" x
    where x."id" = better_supabase.try_column_type(import_pipeline_stage.subject_id, (null::"better_supabase"."pipeline_stages")."id")
      and x."tenant_id" = v_tenant and x."pipeline_id" = v_pipeline;
  end if;
  if v_key is null then
    v_key := left(case when btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') ~ '^[a-z]' then btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') else 's_' || btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') end, 56);
    if exists (
      select 1 from "better_supabase"."pipeline_stages" x
      where x."pipeline_id" = v_pipeline and x."key" = v_key and x."id" is distinct from v_id
    ) then
      v_key := v_key || '_' || left(md5(coalesce(import_pipeline_stage.item ->> 'key', '')), 6);
    end if;
  end if;
  if v_archived is not null and not coalesce((v_data ->> 'archived')::boolean, false) then
    perform "better_supabase"."restore_pipeline_stage"(v_id);
  end if;
  perform "better_supabase"."upsert_pipeline_stage"(v_pipeline, v_id, v_key, v_name, v_category,
    nullif(v_data ->> 'probability', '')::integer, nullif(v_data ->> 'rottingAfterDays', '')::integer,
    nullif(v_data ->> 'wipLimit', '')::integer, nullif(v_data ->> 'color', ''), nullif(v_data ->> 'icon', ''));
  select x."id", x."outcome"::text into v_new, v_outcome from "better_supabase"."pipeline_stages" x
  where x."pipeline_id" = v_pipeline and x."key" = v_key;
  if v_id is null and v_outcome = 'open' then
    -- A stage the import adds lands after every other stage, so the won and
    -- lost stages move behind it again.
    for v_closed in
      select x."id" from "better_supabase"."pipeline_stages" x
      where x."pipeline_id" = v_pipeline and x."outcome" <> 'open'
        and x."rank" collate "C" < (select y."rank" from "better_supabase"."pipeline_stages" y where y."id" = v_new) collate "C"
      order by x."rank" collate "C", x."id"
    loop
      select max(x."rank" collate "C") into v_last from "better_supabase"."pipeline_stages" x where x."pipeline_id" = v_pipeline;
      update "better_supabase"."pipeline_stages" x set "rank" = case
    when v_last is null then 'V'
    when length(substring(v_last from '^z*')) = length(v_last) then v_last || 'V'
    else left(v_last, length(substring(v_last from '^z*'))) || substr('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', (strpos('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz', substr(v_last, length(substring(v_last from '^z*')) + 1, 1)) - 1 + 62) / 2 + 1, 1)
  end where x."id" = v_closed;
    end loop;
  end if;
  v_id := v_new;
  if coalesce((v_data ->> 'archived')::boolean, false) then
    perform "better_supabase"."archive_pipeline_stage"(v_id, null);
  end if;
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select x."updated_at" from "better_supabase"."pipeline_stages" x where x."id" = v_id));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.launch_campaign (
  campaign        uuid,
  at              timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  confirmed_count integer                  DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
  v_when timestamptz;
  v_count integer;
  v_reachable integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."campaigns" x where x."id" = launch_campaign.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to launch a campaign' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can launch' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  if v_row."segment_id" is null then
    raise exception 'A campaign needs a segment before it launches' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  if launch_campaign.confirmed_count is not null and launch_campaign.confirmed_count < 0 then
    raise exception 'confirmed_count must be zero or more' using errcode = '22023', hint = 'CAMPAIGN_INVALID';
  end if;
  perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  if v_type is null then
    raise exception 'The campaign''s segment no longer exists' using errcode = '22023', hint = 'CAMPAIGN_AUDIENCE_MISSING';
  end if;
  with a as materialized (
    select * from "better_supabase"."campaign_audience"(v_row."id")
  ), added as (
    insert into "better_supabase"."campaign_recipients" ("campaign_id", "tenant_id", "subject_type", "subject_id", "address", "variables", "status", "reason")
    select v_row."id", v_row."tenant_id", v_type, a.subject_id, a.address, a.variables,
      case when a.reason = 'no_address' then 'skipped' else 'queued' end,
      case when a.reason = 'no_address' then 'no_address' end
    from a
    on conflict do nothing
    returning 1
  )
  select count(*) filter (where a.reason is null) into v_reachable from a;
  if launch_campaign.confirmed_count is not null and v_reachable > launch_campaign.confirmed_count then
    raise exception 'The audience has % recipients now, more than the % you confirmed; preview it again', v_reachable, launch_campaign.confirmed_count using errcode = 'PT409', hint = 'CAMPAIGN_AUDIENCE_CHANGED';
  end if;
  select count(*) into v_count from "better_supabase"."campaign_recipients" y
  where y."campaign_id" = v_row."id" and y."status" = 'queued';
  v_when := coalesce(launch_campaign.at, v_row."scheduled_at", now());
  update "better_supabase"."campaigns" x set
    "status" = case when v_when > now() then 'scheduled' else 'sending' end,
    "subject_type" = v_type, "scheduled_at" = v_when, "launched_at" = now(),
    "recipient_count" = v_count, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('campaign.launched', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type"), 'campaigns/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/campaigns');
  perform better_supabase.audit_event(
    event_type => 'campaign.launched',
    category => 'data',
    target_type => 'campaign',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type")
  );
  perform "better_supabase"."campaign_settle"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'channel', v_row."channel", 'status', v_row."status", 'segmentId', v_row."segment_id", 'subjectType', v_row."subject_type", 'subjectLine', v_row."subject_line", 'bodyText', v_row."body_text", 'bodyHtml', v_row."body_html", 'templateId', v_row."template_id", 'consentPurpose', v_row."consent_purpose", 'throttlePerMinute', v_row."throttle_per_minute", 'scheduledAt', v_row."scheduled_at", 'launchedAt', v_row."launched_at", 'completedAt', v_row."completed_at", 'recipientCount', v_row."recipient_count", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_credit_allowances (
  tenant uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at") order by x."tenant_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_credit_grants (
  tenant         uuid,
  include_closed boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "better_supabase"."credit_grants" x
    where x."tenant_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_credit_rates()
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "better_supabase"."credit_rates" x
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_credit_transactions (
  tenant   uuid,
  max_rows integer                  DEFAULT 50,
  before   timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."credit_transactions" y
      where y."tenant_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_form_submissions (
  form_id          uuid,
  status           text                     DEFAULT NULL::text,
  page_size        integer                  DEFAULT 50,
  before           timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  include_archived boolean                  DEFAULT false,
  before_id        uuid                     DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_tenant uuid;
  v_all boolean;
  v_rows jsonb;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."forms" x where x."id" = list_form_submissions.form_id;
  if not found then
    raise exception 'form not found' using errcode = 'P0002', hint = 'FORM_NOT_FOUND';
  end if;
  v_all := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'forms.review'), false);
  select coalesce(jsonb_agg(jsonb_build_object('id', r."id", 'organizationId', r."tenant_id", 'formId', r."form_id", 'versionId', r."version_id", 'subjectType', r."subject_type", 'subjectId', r."subject_id", 'respondentId', r."respondent_id", 'answers', r."answers", 'status', r."status", 'source', r."source", 'reviewedBy', r."reviewed_by", 'reviewedAt', r."reviewed_at", 'archivedAt', r."archived_at", 'createdAt', r."created_at", 'submittedAt', r."submitted_at", 'updatedAt', r."updated_at", 'score', r."score", 'maxScore', r."max_score", 'passed', r."passed", 'attribution', r."attribution") order by r."created_at" desc, r."id" desc), '[]'::jsonb) into v_rows
  from (
    select * from "better_supabase"."form_submissions" x
    where x."form_id" = list_form_submissions.form_id
      and (v_all or x."respondent_id" = auth.uid())
      and (list_form_submissions.status is null or x."status"::text = list_form_submissions.status)
      and (list_form_submissions.before is null or (x."created_at", x."id") < (list_form_submissions.before, coalesce(list_form_submissions.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
      and (coalesce(list_form_submissions.include_archived, false) or x."archived_at" is null)
    order by x."created_at" desc, x."id" desc
    limit least(greatest(coalesce(list_form_submissions.page_size, 50), 1), 200)
  ) r;
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_rental_lines (
  rental_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_rental_periods (
  rental_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."tenant_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_rental_rates (
  tenant           uuid,
  asset_id         uuid    DEFAULT NULL::uuid,
  include_inactive boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."tenant_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "better_supabase"."rental_rates" x
    where x."tenant_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_rentals (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 1000);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.metric_status (
  p_metric text,
  p_tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  case p_metric
    when 'customers' then
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', p_tenant, 'metrics.read'), false)) then
        raise exception 'you cannot read this metric in this organization' using errcode = '42501', hint = 'METRIC_FORBIDDEN';
      end if;
      select min(s.at) into v_row
        from (select t."organization_id" as tenant, t."created_at" as at, jsonb_build_object('status', t."status") as dims, 1::numeric as value, 1::bigint as count
        from "public"."customers" t
        where t."archived_at" is null) s
        where s.tenant = p_tenant;
      v_point := null;
      v_newest := null;
      return jsonb_build_object(
        'metric', 'customers',
        'rolledUp', false,
        'oldestRow', v_row,
        'oldestPoint', v_point,
        'newestPoint', v_newest,
        'pending', false
      );
    else
      raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end case;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.metrics_backfill (
  p_metric     text                     DEFAULT NULL::text,
  p_tenant     uuid                     DEFAULT NULL::uuid,
  p_before     timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_max_chunks integer                  DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array['customers']::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.metrics_rollup (
  p_metric text                     DEFAULT NULL::text,
  p_since  timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  p_until  timestamp with time zone DEFAULT NULL::timestamp WITH time zone
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array['customers']::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "better_supabase"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.metrics_rollup_range (
  p_metric text,
  p_since  timestamp with time zone,
  p_until  timestamp with time zone,
  p_tenant uuid                     DEFAULT NULL::uuid
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.operation_permission (
  op text
)
  RETURNS text
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select case op
    when 'access-requests.create' then 'access_requests.create'
    when 'access-requests.emergency' then 'access_requests.emergency'
    when 'access-requests.manage' then 'access_requests.manage'
    when 'access-requests.read' then 'access_requests.read'
    when 'access-requests.review' then 'access_requests.review'
    when 'accounting.close' then 'accounting.close'
    when 'accounting.consolidate' then 'accounting.consolidate'
    when 'accounting.manage' then 'accounting.manage'
    when 'accounting.post' then 'accounting.post'
    when 'accounting.read' then 'accounting.read'
    when 'accounting.write' then 'accounting.write'
    when 'acknowledgements.acknowledge' then 'acknowledgements.acknowledge'
    when 'acknowledgements.manage' then 'acknowledgements.manage'
    when 'acknowledgements.read' then 'acknowledgements.read'
    when 'activities.manage' then 'activities.manage'
    when 'activities.read' then 'activities.read'
    when 'activities.readRestricted' then 'activities.read_restricted'
    when 'activities.write' then 'activities.write'
    when 'advisories.publish' then 'advisories.publish'
    when 'advisories.read' then 'advisories.read'
    when 'advisories.write' then 'advisories.write'
    when 'agent-checkout.manage' then 'agent_checkout.manage'
    when 'agent-checkout.read' then 'agent_checkout.read'
    when 'agent-checkout.write' then 'agent_checkout.write'
    when 'agents.create' then 'agents.write'
    when 'agents.moderate' then 'agents.moderate'
    when 'agents.publish' then 'agents.publish'
    when 'agents.read' then 'agents.read'
    when 'ai-chat.create' then 'ai_chat.create'
    when 'ai-chat.manage' then 'ai_chat.manage'
    when 'ai-chat.moderate' then 'ai_chat.moderate'
    when 'ai-chat.read' then 'ai_chat.read'
    when 'ai-chat.share' then 'ai_chat.share'
    when 'ai-files.manage' then 'ai_files.manage'
    when 'ai-files.upload' then 'ai_files.upload'
    when 'ai-keys.manage' then 'ai_keys.manage'
    when 'ai-keys.use' then 'ai_keys.use'
    when 'ai-schedules.create' then 'ai_schedules.write'
    when 'ai-schedules.manage' then 'ai_schedules.manage'
    when 'announcements.manage' then 'announcements.manage'
    when 'api-keys.manage' then 'api_keys.manage'
    when 'api-keys.own' then 'api_keys.own'
    when 'appraisals.manage' then 'appraisals.manage'
    when 'appraisals.read' then 'appraisals.read'
    when 'appraisals.review' then 'appraisals.review'
    when 'approvals.manage' then 'approvals.manage'
    when 'approvals.read' then 'approvals.read'
    when 'approvals.request' then 'approvals.request'
    when 'assets.assign' then 'assets.assign'
    when 'assets.manage' then 'assets.manage'
    when 'assets.read' then 'assets.read'
    when 'assignment.assign' then 'assignment.assign'
    when 'assignment.manage' then 'assignment.manage'
    when 'assignment.read' then 'assignment.read'
    when 'attachments.manage' then 'attachments.manage'
    when 'attachments.read' then 'attachments.read'
    when 'attachments.upload' then 'attachments.upload'
    when 'attendance.manage' then 'attendance.manage'
    when 'attendance.read' then 'attendance.read'
    when 'attendance.record' then 'attendance.record'
    when 'audit.read' then 'audit.read'
    when 'audit.readAll' then 'audit.read'
    when 'audit.revert' then 'audit.revert'
    when 'automations.manage' then 'automations.manage'
    when 'automations.publish' then 'automations.publish'
    when 'automations.read' then 'automations.read'
    when 'automations.write' then 'automations.write'
    when 'banking.import' then 'banking.import'
    when 'banking.manage' then 'banking.manage'
    when 'banking.read' then 'banking.read'
    when 'banking.reconcile' then 'banking.reconcile'
    when 'billable-time.approve' then 'billable_time.approve'
    when 'billable-time.invoice' then 'billable_time.invoice'
    when 'billable-time.manage' then 'billable_time.manage'
    when 'billable-time.read' then 'billable_time.read'
    when 'billing.acceptContract' then 'billing.contracts.accept'
    when 'billing.commissionStatus' then 'billing.commission.status'
    when 'billing.manage' then 'billing.manage'
    when 'billing.offerContract' then 'billing.contracts.offer'
    when 'billing.read' then 'billing.read'
    when 'billing.readAll' then 'billing.read'
    when 'bookings.create' then 'bookings.create'
    when 'bookings.manage' then 'bookings.manage'
    when 'bookings.read' then 'bookings.read'
    when 'bulk-actions.run' then 'bulk_actions.run'
    when 'calendar.manage' then 'calendar.manage'
    when 'calendar.read' then 'calendar.read'
    when 'calendar.write' then 'calendar.write'
    when 'campaigns.manage' then 'campaigns.manage'
    when 'campaigns.read' then 'campaigns.read'
    when 'campaigns.send' then 'campaigns.send'
    when 'campaigns.write' then 'campaigns.write'
    when 'care-plans.evaluate' then 'care_plans.evaluate'
    when 'care-plans.manage' then 'care_plans.manage'
    when 'care-plans.publish' then 'care_plans.publish'
    when 'care-plans.read' then 'care_plans.read'
    when 'care-plans.write' then 'care_plans.write'
    when 'cases.close' then 'cases.close'
    when 'cases.create' then 'cases.create'
    when 'cases.manage' then 'cases.manage'
    when 'cases.read' then 'cases.read'
    when 'cases.write' then 'cases.write'
    when 'catalog.manage' then 'catalog.manage'
    when 'catalog.read' then 'catalog.read'
    when 'channels.create' then 'channels.create'
    when 'channels.manage' then 'channels.manage'
    when 'channels.read' then 'messages.read'
    when 'clinical-decision-support.manage' then 'clinical_decision_support.manage'
    when 'clinical-decision-support.read' then 'clinical_decision_support.read'
    when 'clinical-decision-support.write' then 'clinical_decision_support.write'
    when 'collections.read' then 'collections.read'
    when 'collections.share' then 'collections.share'
    when 'collections.write' then 'collections.write'
    when 'comments.create' then 'messages.send'
    when 'comments.moderate' then 'messages.moderate'
    when 'comments.read' then 'messages.read'
    when 'commissions.manage' then 'commissions.manage'
    when 'commissions.read' then 'commissions.read'
    when 'commissions.write' then 'commissions.write'
    when 'compliance.collect' then 'compliance.collect'
    when 'compliance.manage' then 'compliance.manage'
    when 'compliance.read' then 'compliance.read'
    when 'connections.manage' then 'connections.manage'
    when 'connections.read' then 'connections.read'
    when 'connectors.manage' then 'connectors.manage'
    when 'connectors.read' then 'connectors.read'
    when 'connectors.use' then 'connectors.use'
    when 'consents.manage' then 'consents.manage'
    when 'consents.read' then 'consents.read'
    when 'consents.record' then 'consents.record'
    when 'contacts.approveSupplier' then 'contacts.approve_supplier'
    when 'contacts.manage' then 'contacts.manage'
    when 'contacts.read' then 'contacts.read'
    when 'contacts.write' then 'contacts.write'
    when 'content.publish' then 'content.publish'
    when 'content.read' then 'content.read'
    when 'content.write' then 'content.write'
    when 'contracts.manage' then 'contracts.manage'
    when 'contracts.override' then 'contracts.override'
    when 'contracts.read' then 'contracts.read'
    when 'contracts.revise' then 'contracts.revise'
    when 'contracts.write' then 'contracts.write'
    when 'courses.enroll' then 'courses.enroll'
    when 'courses.manage' then 'courses.manage'
    when 'courses.read' then 'courses.read'
    when 'credits.grant' then 'credits.grant'
    when 'credits.manage' then 'credits.manage'
    when 'credits.read' then 'credits.read'
    when 'custom-fields.manage' then 'custom_fields.manage'
    when 'custom-fields.read' then 'custom_fields.read'
    when 'custom-fields.sensitive' then 'custom_fields.read_sensitive'
    when 'dam.read' then 'dam.read'
    when 'dam.write' then 'dam.write'
    when 'data-lifecycle.cancelDelete' then 'organization.delete'
    when 'data-lifecycle.delete' then 'organization.delete'
    when 'data-lifecycle.export' then 'data_lifecycle.export'
    when 'deadlines.manage' then 'deadlines.manage'
    when 'deadlines.read' then 'deadlines.read'
    when 'deadlines.write' then 'deadlines.write'
    when 'deals.manage' then 'deals.manage'
    when 'deals.read' then 'deals.read'
    when 'deals.write' then 'deals.write'
    when 'dispatch.manage' then 'dispatch.manage'
    when 'dispatch.read' then 'dispatch.read'
    when 'dispatch.work' then 'dispatch.work'
    when 'document-lifecycle.amend' then 'document_lifecycle.amend'
    when 'document-lifecycle.cancel' then 'document_lifecycle.cancel'
    when 'document-lifecycle.read' then 'document_lifecycle.read'
    when 'document-lifecycle.submit' then 'document_lifecycle.submit'
    when 'document-links.close' then 'document_links.close'
    when 'document-links.link' then 'document_links.link'
    when 'document-links.read' then 'document_links.read'
    when 'document-templates.manage' then 'document_templates.manage'
    when 'document-templates.read' then 'document_templates.read'
    when 'documents.manage' then 'documents.manage'
    when 'documents.read' then 'documents.read'
    when 'documents.suggest' then 'documents.suggest'
    when 'documents.write' then 'documents.write'
    when 'domains.manage' then 'domains.manage'
    when 'domains.read' then 'domains.read'
    when 'donations.manage' then 'donations.manage'
    when 'donations.read' then 'donations.read'
    when 'drive.create' then 'drive.create'
    when 'drive.manage' then 'drive.manage'
    when 'drive.read' then 'drive.read'
    when 'duplicates.manage' then 'duplicates.manage'
    when 'duplicates.merge' then 'duplicates.merge'
    when 'duplicates.read' then 'duplicates.read'
    when 'e-prescribing.manage' then 'e_prescribing.manage'
    when 'e-prescribing.read' then 'e_prescribing.read'
    when 'e-prescribing.sign' then 'e_prescribing.sign'
    when 'e-prescribing.write' then 'e_prescribing.write'
    when 'employees.read' then 'employees.read'
    when 'employees.readSensitive' then 'employees.read_sensitive'
    when 'employees.write' then 'employees.write'
    when 'enrichment.read' then 'enrichment.read'
    when 'enrichment.run' then 'enrichment.run'
    when 'enrollments.enroll' then 'enrollments.enroll'
    when 'enrollments.manage' then 'enrollments.manage'
    when 'enrollments.read' then 'enrollments.read'
    when 'expenses.approve' then 'expenses.approve'
    when 'expenses.manage' then 'expenses.manage'
    when 'expenses.read' then 'expenses.read'
    when 'expenses.submit' then 'expenses.submit'
    when 'field-encryption.manage' then 'field_encryption.manage'
    when 'field-history.read' then 'field_history.read'
    when 'financing.manage' then 'financing.manage'
    when 'financing.read' then 'financing.read'
    when 'flags.manage' then 'flags.manage'
    when 'forecasts.read' then 'forecasts.read'
    when 'forecasts.snapshot' then 'forecasts.snapshot'
    when 'forms.manage' then 'forms.manage'
    when 'forms.read' then 'forms.read'
    when 'forms.review' then 'forms.review'
    when 'forms.submit' then 'forms.submit'
    when 'funding.approve' then 'funding.approve'
    when 'funding.claim' then 'funding.claim'
    when 'funding.manage' then 'funding.manage'
    when 'funding.read' then 'funding.read'
    when 'funding.register' then 'funding.register'
    when 'funding.write' then 'funding.write'
    when 'goals.manage' then 'goals.manage'
    when 'goals.read' then 'goals.read'
    when 'guests.manage' then 'guests.manage'
    when 'guests.read' then 'guests.read'
    when 'hiring.manage' then 'hiring.manage'
    when 'hiring.read' then 'hiring.read'
    when 'hiring.write' then 'hiring.write'
    when 'impersonation.read' then 'impersonation.read'
    when 'impersonation.revoke' then 'impersonation.revoke'
    when 'impersonation.start' then 'impersonation.start'
    when 'imports.manage' then 'imports.manage'
    when 'inbox.assign' then 'inbox.assign'
    when 'inbox.manage' then 'inbox.manage'
    when 'inbox.read' then 'inbox.read'
    when 'inbox.reply' then 'inbox.reply'
    when 'incidents.manage' then 'incidents.manage'
    when 'incidents.read' then 'incidents.read'
    when 'incidents.write' then 'incidents.write'
    when 'incoming-webhooks.create' then 'webhooks.manage'
    when 'incoming-webhooks.delete' then 'webhooks.manage'
    when 'incoming-webhooks.read' then 'webhooks.read'
    when 'incoming-webhooks.update' then 'webhooks.manage'
    when 'inspections.manage' then 'inspections.manage'
    when 'inspections.read' then 'inspections.read'
    when 'inspections.write' then 'inspections.write'
    when 'inventory.manage' then 'inventory.manage'
    when 'inventory.purchase' then 'inventory.purchase'
    when 'inventory.read' then 'inventory.read'
    when 'inventory.reserve' then 'inventory.reserve'
    when 'invitations.invite' then 'members.invite'
    when 'invitations.invitePlatform' then 'platform.invite'
    when 'invitations.read' then 'members.invite'
    when 'invitations.revoke' then 'members.invite'
    when 'invoices.approve' then 'invoices.approve'
    when 'invoices.collect' then 'invoices.collect'
    when 'invoices.manage' then 'invoices.manage'
    when 'invoices.overrideMatch' then 'invoices.override_match'
    when 'invoices.purchase' then 'invoices.purchase'
    when 'invoices.read' then 'invoices.read'
    when 'invoices.send' then 'invoices.send'
    when 'invoices.write' then 'invoices.write'
    when 'knowledge.manage' then 'knowledge.manage'
    when 'knowledge.read' then 'knowledge.read'
    when 'knowledge.write' then 'knowledge.write'
    when 'leases.maintain' then 'leases.maintain'
    when 'leases.manage' then 'leases.manage'
    when 'leases.read' then 'leases.read'
    when 'leave.approve' then 'leave.approve'
    when 'leave.manage' then 'leave.manage'
    when 'leave.read' then 'leave.read'
    when 'leave.request' then 'leave.request'
    when 'ledger.manage' then 'ledger.manage'
    when 'ledger.post' then 'ledger.post'
    when 'ledger.read' then 'ledger.read'
    when 'legal-entities.manage' then 'legal_entities.manage'
    when 'legal-entities.read' then 'legal_entities.read'
    when 'lims.manage' then 'lims.manage'
    when 'lims.read' then 'lims.read'
    when 'lims.write' then 'lims.write'
    when 'mail-sync.connect' then 'mail_sync.connect'
    when 'mail-sync.manage' then 'mail_sync.manage'
    when 'mail-sync.read' then 'mail_sync.read'
    when 'mail-sync.send' then 'mail_sync.send'
    when 'maintenance.manage' then 'maintenance.manage'
    when 'maintenance.read' then 'maintenance.read'
    when 'maintenance.record' then 'maintenance.record'
    when 'manufacturing.manage' then 'manufacturing.manage'
    when 'manufacturing.produce' then 'manufacturing.produce'
    when 'manufacturing.read' then 'manufacturing.read'
    when 'manufacturing.write' then 'manufacturing.write'
    when 'medications.administer' then 'medications.administer'
    when 'medications.manage' then 'medications.manage'
    when 'medications.prescribe' then 'medications.prescribe'
    when 'medications.read' then 'medications.read'
    when 'meetings.manage' then 'meetings.manage'
    when 'meetings.read' then 'meetings.read'
    when 'meetings.write' then 'meetings.write'
    when 'memory.manage' then 'memory.manage'
    when 'memory.read' then 'memory.read'
    when 'messaging.moderate' then 'messages.moderate'
    when 'messaging.read' then 'messages.read'
    when 'messaging.send' then 'messages.send'
    when 'metrics.manage' then 'metrics.manage'
    when 'metrics.read' then 'metrics.read'
    when 'moderation.ban' then 'moderation.ban'
    when 'moderation.manage' then 'moderation.manage'
    when 'moderation.read' then 'moderation.read'
    when 'moderation.report' then 'moderation.report'
    when 'notifications.read' then 'notifications.read'
    when 'notifications.send' then 'notifications.send'
    when 'numbering.assign' then 'numbering.assign'
    when 'numbering.read' then 'numbering.read'
    when 'observations.manage' then 'observations.manage'
    when 'observations.read' then 'observations.read'
    when 'observations.record' then 'observations.record'
    when 'onboarding.complete' then 'onboarding.complete'
    when 'onboarding.read' then 'onboarding.read'
    when 'option-sets.manage' then 'option_sets.manage'
    when 'option-sets.read' then 'option_sets.read'
    when 'orders.manage' then 'orders.manage'
    when 'orders.overrideCredit' then 'orders.override_credit'
    when 'orders.prepare' then 'orders.prepare'
    when 'orders.read' then 'orders.read'
    when 'organizations.delete' then 'organization.delete'
    when 'organizations.listMembers' then 'members.read'
    when 'organizations.removeMember' then 'members.remove'
    when 'organizations.suspendMember' then 'members.remove'
    when 'organizations.transferOwnership' then 'organization.transfer_ownership'
    when 'organizations.update' then 'organization.update'
    when 'organizations.updateRole' then 'members.update_role'
    when 'passes.checkIn' then 'passes.check_in'
    when 'passes.manage' then 'passes.manage'
    when 'passes.read' then 'passes.read'
    when 'payments.manage' then 'payments.manage'
    when 'payments.read' then 'payments.read'
    when 'payments.write' then 'payments.write'
    when 'payroll-export.export' then 'payroll_export.export'
    when 'payroll-export.read' then 'payroll_export.read'
    when 'periods.manage' then 'periods.manage'
    when 'periods.postClosing' then 'periods.post_closing'
    when 'periods.read' then 'periods.read'
    when 'periods.write' then 'periods.write'
    when 'permissions.explain' then 'members.read'
    when 'permissions.listRoles' then 'members.read'
    when 'permissions.setOverride' then 'roles.manage'
    when 'pipelines.manage' then 'pipelines.manage'
    when 'pipelines.read' then 'pipelines.read'
    when 'posts.manage' then 'posts.manage'
    when 'posts.moderate' then 'posts.moderate'
    when 'posts.read' then 'posts.read'
    when 'posts.write' then 'posts.write'
    when 'print-formats.manage' then 'print_formats.manage'
    when 'print-formats.print' then 'print_formats.print'
    when 'print-formats.read' then 'print_formats.read'
    when 'project-budgets.manage' then 'project_budgets.manage'
    when 'project-budgets.read' then 'project_budgets.read'
    when 'promotions.manage' then 'promotions.manage'
    when 'promotions.read' then 'promotions.read'
    when 'public-holidays.manage' then 'public_holidays.manage'
    when 'public-holidays.read' then 'public_holidays.read'
    when 'qualifications.grant' then 'qualifications.grant'
    when 'qualifications.manage' then 'qualifications.manage'
    when 'qualifications.read' then 'qualifications.read'
    when 'quotes.manage' then 'quotes.manage'
    when 'quotes.read' then 'quotes.read'
    when 'quotes.write' then 'quotes.write'
    when 'reactions.create' then 'reactions.create'
    when 'reactions.manage' then 'reactions.manage'
    when 'reactions.read' then 'reactions.read'
    when 'referrals.manage' then 'referrals.manage'
    when 'referrals.read' then 'referrals.read'
    when 'referrals.write' then 'referrals.write'
    when 'relations.manage' then 'relations.manage'
    when 'relations.read' then 'relations.read'
    when 'reminders.manage' then 'reminders.manage'
    when 'reminders.read' then 'reminders.read'
    when 'rentals.manage' then 'rentals.manage'
    when 'rentals.read' then 'rentals.read'
    when 'reports.export' then 'reports.export'
    when 'reports.manage' then 'reports.manage'
    when 'reports.read' then 'reports.read'
    when 'reports.write' then 'reports.write'
    when 'reviews.manage' then 'reviews.manage'
    when 'rfqs.manage' then 'rfqs.manage'
    when 'rfqs.read' then 'rfqs.read'
    when 'rfqs.write' then 'rfqs.write'
    when 'risks.assess' then 'risks.assess'
    when 'risks.manage' then 'risks.manage'
    when 'risks.read' then 'risks.read'
    when 'risks.write' then 'risks.write'
    when 'row-scopes.manage' then 'row_scopes.manage'
    when 'saved-views.publish' then 'saved_views.publish'
    when 'saved-views.read' then 'saved_views.read'
    when 'saved-views.share' then 'saved_views.share'
    when 'scores.compute' then 'scores.compute'
    when 'scores.manage' then 'scores.manage'
    when 'scores.read' then 'scores.read'
    when 'search.read' then 'search.read'
    when 'segments.read' then 'segments.read'
    when 'segments.write' then 'segments.write'
    when 'sequences.enroll' then 'sequences.enroll'
    when 'sequences.manage' then 'sequences.manage'
    when 'sequences.read' then 'sequences.read'
    when 'service-accounts.manage' then 'service_accounts.manage'
    when 'service-accounts.read' then 'service_accounts.read'
    when 'settings.platform' then 'settings.manage'
    when 'settings.read' then 'settings.read'
    when 'settings.update' then 'settings.update'
    when 'share-links.create' then 'share_links.create'
    when 'share-links.read' then 'share_links.read'
    when 'shifts.manage' then 'shifts.manage'
    when 'shifts.read' then 'shifts.read'
    when 'shifts.request' then 'shifts.request'
    when 'shifts.write' then 'shifts.write'
    when 'shipments.manage' then 'shipments.manage'
    when 'shipments.read' then 'shipments.read'
    when 'sick-leave.manage' then 'sick_leave.manage'
    when 'sick-leave.read' then 'sick_leave.read'
    when 'sick-leave.report' then 'sick_leave.report'
    when 'signatures.manage' then 'signatures.manage'
    when 'signatures.read' then 'signatures.read'
    when 'signatures.request' then 'signatures.request'
    when 'sla.manage' then 'sla.manage'
    when 'sla.read' then 'sla.read'
    when 'sso.manage' then 'sso.manage'
    when 'stored-value.manage' then 'stored_value.manage'
    when 'stored-value.read' then 'stored_value.read'
    when 'stored-value.redeem' then 'stored_value.redeem'
    when 'subjects.manage' then 'subjects.manage'
    when 'subscriptions.collect' then 'subscriptions.collect'
    when 'subscriptions.manage' then 'subscriptions.manage'
    when 'subscriptions.read' then 'subscriptions.read'
    when 'sync.manage' then 'sync.manage'
    when 'sync.read' then 'sync.read'
    when 'sync.request' then 'sync.request'
    when 'tags.apply' then 'tags.apply'
    when 'tags.manage' then 'tags.manage'
    when 'tags.read' then 'tags.read'
    when 'tasks.manage' then 'tasks.manage'
    when 'tasks.read' then 'tasks.read'
    when 'tasks.share' then 'tasks.share'
    when 'tasks.write' then 'tasks.write'
    when 'tax.manage' then 'tax.manage'
    when 'tax.read' then 'tax.read'
    when 'teams.manage' then 'teams.manage'
    when 'teams.read' then 'teams.read'
    when 'telephony.manage' then 'telephony.manage'
    when 'telephony.read' then 'telephony.read'
    when 'telephony.write' then 'telephony.write'
    when 'templates.apply' then 'templates.apply'
    when 'templates.manage' then 'templates.manage'
    when 'templates.read' then 'templates.read'
    when 'tills.manage' then 'tills.manage'
    when 'tills.read' then 'tills.read'
    when 'tills.write' then 'tills.write'
    when 'time-entries.approve' then 'time_entries.approve'
    when 'time-entries.manage' then 'time_entries.manage'
    when 'time-entries.read' then 'time_entries.read'
    when 'time-entries.track' then 'time_entries.track'
    when 'time-rules.manage' then 'time_rules.manage'
    when 'time-rules.read' then 'time_rules.read'
    when 'time-rules.run' then 'time_rules.run'
    when 'timeline.read' then 'timeline.read'
    when 'trash.create' then 'trash.create'
    when 'trash.manage' then 'trash.manage'
    when 'trash.read' then 'trash.read'
    when 'trash.restore' then 'trash.restore'
    when 'usage.read' then 'usage.read'
    when 'usage.record' then 'usage.record'
    when 'versions.create' then 'versions.create'
    when 'versions.manage' then 'versions.manage'
    when 'versions.read' then 'versions.read'
    when 'versions.restore' then 'versions.restore'
    when 'waitlist.invite' then 'waitlist.invite'
    when 'waitlist.manage' then 'waitlist.manage'
    when 'warehouse.manage' then 'warehouse.manage'
    when 'warehouse.pick' then 'warehouse.pick'
    when 'warehouse.read' then 'warehouse.read'
    when 'warranty.decide' then 'warranty.decide'
    when 'warranty.read' then 'warranty.read'
    when 'warranty.write' then 'warranty.write'
    when 'webhooks.manage' then 'webhooks.manage'
    when 'webhooks.read' then 'webhooks.read'
    when 'workflow-editor.manage' then 'workflow_editor.manage'
    when 'workflow-editor.publish' then 'workflow_editor.publish'
    when 'workflow-editor.read' then 'workflow_editor.read'
    when 'workflow-editor.run' then 'workflow_editor.run'
    when 'workflow-editor.write' then 'workflow_editor.write'
    when 'workflows.manage' then 'workflows.manage'
    when 'workflows.read' then 'workflows.read'
    when 'workflows.run' then 'workflows.run'
  end
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_form_submissions (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_form_submissions.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_all boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_form_submissions.tenant, 'forms.review'), false);
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'formId') then
      raise exception 'facet is one of status, formId' using errcode = '22023', hint = 'FORM_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'formId' then (x."form_id"::text)::text end) as v
      from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'submittedAt') then
    raise exception 'sort is one of createdAt, submittedAt' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'submittedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((coalesce(x."submitted_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (coalesce(x."submitted_at", timestamptz '-infinity') >= (v_after ->> 0)::timestamptz and ((coalesce(x."submitted_at", timestamptz '-infinity') > (v_after ->> 0)::timestamptz) or (coalesce(x."submitted_at", timestamptz '-infinity') = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by coalesce(x."submitted_at", timestamptz '-infinity') asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'submittedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'FORM_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'formId', x."form_id", 'versionId', x."version_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'respondentId', x."respondent_id", 'answers', x."answers", 'status', x."status", 'source', x."source", 'reviewedBy', x."reviewed_by", 'reviewedAt', x."reviewed_at", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'submittedAt', x."submitted_at", 'updatedAt', x."updated_at", 'score', x."score", 'maxScore', x."max_score", 'passed', x."passed", 'attribution', x."attribution") as j, jsonb_build_array((coalesce(x."submitted_at", timestamptz '-infinity'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
        and (v_after is null or (coalesce(x."submitted_at", timestamptz '-infinity'), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."submitted_at", timestamptz '-infinity') desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."form_submissions" x
      where x."tenant_id" = page_form_submissions.tenant
        and (not (v_filters -> 'formId' is not null and jsonb_typeof(v_filters -> 'formId') <> 'null' and not (jsonb_typeof(v_filters -> 'formId') = 'array' and jsonb_array_length(v_filters -> 'formId') = 0)) or x."form_id" = any((case when jsonb_typeof(v_filters -> 'formId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'formId')) else array[v_filters ->> 'formId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'respondentId' is not null and jsonb_typeof(v_filters -> 'respondentId') <> 'null' and not (jsonb_typeof(v_filters -> 'respondentId') = 'array' and jsonb_array_length(v_filters -> 'respondentId') = 0)) or x."respondent_id" = any((case when jsonb_typeof(v_filters -> 'respondentId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'respondentId')) else array[v_filters ->> 'respondentId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'includeArchived') = 'array' then v_filters #>> '{includeArchived,0}' else v_filters ->> 'includeArchived' end, '') = 'true', false) or x."archived_at" is null)
        and (v_search is null or x."answers"::text ilike v_search)
        and (v_all or x."respondent_id" = auth.uid())
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.pipeline_id (
  tenant uuid,
  item   jsonb
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_data jsonb := pipeline_id.item -> 'data';
  v_name text := nullif(btrim(v_data ->> 'name'), '');
  v_type text := coalesce(nullif(v_data ->> 'subjectType', ''), 'deal');
  v_key text := coalesce(nullif(btrim(v_data ->> 'key'), ''), left(case when btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') ~ '^[a-z]' then btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') else 'p_' || btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '_', 'g'), '_') end, 56));
begin
  return (
    select x."id"::text from "better_supabase"."pipelines" x
    where x."tenant_id" = pipeline_id.tenant and x."subject_type" = v_type
      and x."scope_id" is null and nullif(v_data ->> 'scopeId', '') is null
      and x."key" = v_key
    limit 1
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.pipeline_stage_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select x."updated_at" from "better_supabase"."pipeline_stages" x
  where x."id" = better_supabase.try_column_type(pipeline_stage_updated_at.subject_id, (null::"better_supabase"."pipeline_stages")."id")
$function$;

CREATE OR REPLACE FUNCTION better_supabase.pipeline_updated_at (
  subject_id text
)
  RETURNS timestamp WITH time zone
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select x."updated_at" from "better_supabase"."pipelines" x
  where x."id" = better_supabase.try_column_type(pipeline_updated_at.subject_id, (null::"better_supabase"."pipelines")."id")
$function$;

CREATE OR REPLACE FUNCTION better_supabase.preview_campaign_audience (
  campaign    uuid,
  sample_size integer DEFAULT 5,
  refresh     boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."campaigns";
  v_type text;
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = preview_campaign_audience.campaign;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if coalesce(preview_campaign_audience.refresh, false) and v_row."segment_id" is not null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
      raise exception 'You need campaigns.send to refresh a campaign''s audience' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
    end if;
    perform "better_supabase"."evaluate_segment"(v_row."segment_id");
  end if;
  select x."subject_type" into v_type from "better_supabase"."segments" x
  where x."id" = v_row."segment_id";
  return (
    with a as materialized (
      select * from "better_supabase"."campaign_audience"(v_row."id")
    )
    select jsonb_build_object(
      'campaignId', v_row."id",
      'segmentId', v_row."segment_id",
      'subjectType', v_type,
      'channel', v_row."channel",
      'total', (select count(*) from a),
      'reachable', (select count(*) from a where a.reason is null),
      'heldBack', coalesce((select jsonb_object_agg(z.reason, z.n) from (
        select a.reason, count(*) as n from a where a.reason is not null group by a.reason) z), '{}'::jsonb),
      'sample', coalesce((select jsonb_agg(jsonb_build_object('subjectType', v_type, 'subjectId', z.subject_id, 'address', z.address, 'reason', z.reason) order by z.reason nulls first, z.subject_id) from (
        select a.* from a order by a.reason nulls first, a.subject_id
        limit least(greatest(coalesce(preview_campaign_audience.sample_size, 5), 0), 20)) z), '[]'::jsonb)
    )
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.rebase_import_records (
  tenant   uuid,
  source   text,
  entities text[] DEFAULT NULL::text[],
  keys     text[] DEFAULT NULL::text[]
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role can rebase import records' using errcode = '42501', hint = 'IMPORT_FORBIDDEN';
  end if;
  update "better_supabase"."import_records" x
  set "subject_imported_updated_at" = coalesce((case x."entity" when 'organization_profile' then "better_supabase"."organization_profile_updated_at"(x."subject_id") when 'supplier_item' then "better_supabase"."supplier_item_updated_at"(x."subject_id") when 'product_identifier' then "better_supabase"."product_identifier_updated_at"(x."subject_id") when 'discount_group' then "better_supabase"."discount_group_updated_at"(x."subject_id") when 'discount_rule' then "better_supabase"."discount_rule_updated_at"(x."subject_id") when 'product' then "better_supabase"."product_updated_at"(x."subject_id") when 'product_category' then "better_supabase"."product_category_updated_at"(x."subject_id") when 'stock_count' then "better_supabase"."stock_count_updated_at"(x."subject_id") when 'stock_allocation' then "better_supabase"."stock_allocation_updated_at"(x."subject_id") when 'stock_serial' then "better_supabase"."stock_serial_updated_at"(x."subject_id") when 'order' then "better_supabase"."order_updated_at"(x."subject_id") when 'pipeline' then "better_supabase"."pipeline_updated_at"(x."subject_id") when 'pipeline_stage' then "better_supabase"."pipeline_stage_updated_at"(x."subject_id") when 'payment_term' then "better_supabase"."payment_term_updated_at"(x."subject_id") when 'document_delivery_preference' then "better_supabase"."document_delivery_preference_updated_at"(x."subject_id") when 'party' then "better_supabase"."party_updated_at"(x."subject_id") when 'party_contact' then "better_supabase"."party_contact_updated_at"(x."subject_id") when 'contact_method' then "better_supabase"."contact_method_updated_at"(x."subject_id") when 'party_location' then "better_supabase"."party_location_updated_at"(x."subject_id") when 'party_bank_account' then "better_supabase"."party_bank_account_updated_at"(x."subject_id") when 'activity' then "better_supabase"."activity_updated_at"(x."subject_id") when 'deal' then "better_supabase"."deal_updated_at"(x."subject_id") when 'quote' then "better_supabase"."quote_updated_at"(x."subject_id") when 'invoice' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'credit_note' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'open_item' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'invoice_allocation' then "better_supabase"."invoice_updated_at"(x."subject_id") when 'due_check' then "better_supabase"."due_check_updated_at"(x."subject_id") when 'asset' then "better_supabase"."asset_updated_at"(x."subject_id") when 'asset_identifier' then "better_supabase"."asset_identifier_updated_at"(x."subject_id") when 'tax_code' then "better_supabase"."tax_code_updated_at"(x."subject_id") when 'document_template' then "better_supabase"."document_template_updated_at"(x."subject_id") when 'document_text_block' then "better_supabase"."document_text_block_updated_at"(x."subject_id") when 'customer' then "public"."import_customer_updated_at"(x."subject_id") when 'customer_row' then "public"."import_customer_updated_at"(x."subject_id") else null end), x."subject_imported_updated_at"),
      "owned_hash" = coalesce((null), x."owned_hash")
  where x."tenant_id" = rebase_import_records.tenant
    and x."source" = rebase_import_records.source
    and (rebase_import_records.entities is null or x."entity" = any (rebase_import_records.entities))
    and (rebase_import_records.keys is null or x."external_key" = any (rebase_import_records.keys));
  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.rental_bill (
  rental_id uuid,
  a_until   timestamp with time zone,
  a_final   boolean
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_p record;
  v_base bigint;
  v_billed bigint;
  v_amount bigint;
  v_lines jsonb := '[]'::jsonb;
  v_extras jsonb;
  v_extra_ids uuid[];
  v_ids uuid[] := '{}'::uuid[];
  v_inserted uuid;
  v_first timestamptz;
  v_last timestamptz;
  v_invoice jsonb;
  v_invoice_id uuid;
  v_total bigint;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = rental_bill.rental_id for update;
  if not found or v_row."kind" <> 'rental' or v_row."billing_interval" = 'on_close' then
    return null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_bill"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  select coalesce(sum(y."amount"), 0) into v_base from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."kind" = 'base';
  select coalesce(sum(p."amount"), 0) into v_billed from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id";
  for v_p in
    select * from "better_supabase"."rental_billing_periods"(coalesce(v_row."billing_anchor", (v_row."starts_at" at time zone 'UTC')::date), v_row."billing_interval",
      coalesce(v_row."billed_until", v_row."starts_at"), v_row."ends_at", rental_bill.a_until)
  loop
    v_amount := greatest(0, case when v_p.period_end >= v_row."ends_at" then v_base - v_billed
      else least(round(case
      when v_row."unit" = v_row."billing_interval" then v_row."unit_price"::numeric * v_p.days / v_p.nominal_days
      when v_row."unit" in ('day', 'night') then v_row."unit_price"::numeric * v_p.days
      when v_row."unit" = 'hour' then v_row."unit_price"::numeric * v_p.days * 24
      when v_row."unit" = 'week' then v_row."unit_price"::numeric * v_p.days / 7
      else v_row."unit_price"::numeric * v_p.days * 12 / 365 end)::bigint, v_base - v_billed) end);
    insert into "better_supabase"."rental_periods" ("tenant_id", "rental_id", "starts_at", "ends_at", "days", "nominal_days", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", v_p.period_start, v_p.period_end, v_p.days, v_p.nominal_days, v_amount, v_row."currency", auth.uid())
    on conflict ("rental_id", "starts_at") do nothing
    returning "id" into v_inserted;
    continue when v_inserted is null;
    v_billed := v_billed + v_amount;
    v_ids := v_ids || v_inserted;
    v_first := coalesce(v_first, v_p.period_start);
    v_last := v_p.period_end;
    if v_amount > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'description', v_row."title" || ' ' || (v_p.period_start at time zone 'UTC')::date::text || ' to ' || ((v_p.period_end at time zone 'UTC') - interval '1 second')::date::text
          || case when v_p.days < v_p.nominal_days then ' (' || v_p.days || ' of ' || v_p.nominal_days || ' days)' else '' end,
        'quantity', '1', 'unitAmount', v_amount::text));
    end if;
  end loop;
  if v_last is not null or coalesce(rental_bill.a_final, false) then
    select jsonb_agg(jsonb_build_object('description', y."description", 'quantity', y."quantity"::text, 'unitAmount', y."unit_price"::text)
        order by y."created_at", y."id"),
      array_agg(y."id")
      into v_extras, v_extra_ids
      from "better_supabase"."rental_lines" y
      where y."rental_id" = v_row."id" and y."kind" <> 'base' and y."transaction_id" is null and y."invoice_id" is null;
    v_lines := v_lines || coalesce(v_extras, '[]'::jsonb);
  end if;
  if jsonb_array_length(v_lines) > 0 then
    v_invoice := "better_supabase"."create_invoice"(v_row."tenant_id",
      jsonb_build_object('title', left(v_row."title", 180) || ' ' || coalesce((v_first at time zone 'UTC')::date::text || ' to ' || ((v_last at time zone 'UTC') - interval '1 second')::date::text, 'charges'),
        'currency', v_row."currency",
        case when v_row."party_type" = 'person' then 'contact' else 'company' end,
        jsonb_build_object('type', v_row."party_type", 'id', v_row."party_id")),
      v_lines);
    v_invoice_id := (v_invoice ->> 'id')::uuid;
    update "better_supabase"."rental_periods" p set "invoice_id" = v_invoice_id where p."id" = any(v_ids) and p."amount" > 0;
    update "better_supabase"."rental_lines" y set "invoice_id" = v_invoice_id where y."id" = any(coalesce(v_extra_ids, '{}'::uuid[]));
  end if;
  if v_last is not null then
    update "better_supabase"."rentals" x set "billed_until" = v_last, "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  end if;
  if v_last is null and v_invoice_id is null then
    return null;
  end if;
  select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_total
    from jsonb_array_elements(v_lines) o;
  if v_invoice_id is not null then
    perform "better_supabase".emit_event('rental.invoiced', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'invoiceId', v_invoice_id, 'periodStart', v_first, 'periodEnd', v_last, 'billedThrough', v_row."billed_until", 'amount', v_total::text, 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.invoiced',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'invoiced a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'invoiceId', v_invoice_id, 'periodStart', v_first, 'periodEnd', v_last, 'billedThrough', v_row."billed_until", 'amount', v_total::text, 'currency', v_row."currency")
  );
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_bill"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_invoice_id;
    end if;
  end;
  return jsonb_build_object('rentalId', v_row."id", 'invoiceId', v_invoice_id, 'amount', v_total::text, 'currency', v_row."currency",
    'billedThrough', v_row."billed_until",
    'periods', (select coalesce(jsonb_agg(jsonb_build_object('periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days",
        'nominalDays', p."nominal_days", 'amount', p."amount"::text) order by p."starts_at"), '[]'::jsonb)
      from "better_supabase"."rental_periods" p where p."id" = any(v_ids)));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.rental_bill_due (
  tenant      uuid,
  as_of       date,
  only_rental uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_until timestamptz := (rental_bill_due.as_of::timestamp at time zone 'UTC');
  v_id uuid;
  v_bill jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  for v_id in
    select x."id" from "better_supabase"."rentals" x
    where (rental_bill_due.tenant is null or x."tenant_id" = rental_bill_due.tenant)
      and x."billing_interval" <> 'on_close' and x."status" in ('checked_out', 'returned')
      and coalesce(x."billed_until", x."starts_at") < least(x."ends_at", v_until)
      and (rental_bill_due.only_rental is null or x."id" = rental_bill_due.only_rental)
    order by x."tenant_id", x."id"
  loop
    v_bill := "better_supabase"."rental_bill"(v_id, v_until, false);
    if v_bill is not null then
      v_out := v_out || jsonb_build_array(v_bill);
    end if;
  end loop;
  return v_out;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.rental_billing_periods (
  a_anchor date,
  a_unit   text,
  a_from   timestamp with time zone,
  a_to     timestamp with time zone,
  a_until  timestamp with time zone
)
  RETURNS TABLE (
    period_start timestamp with time zone,
    period_end   timestamp with time zone,
    days         integer,
    nominal_days integer
  )
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_day date := (a_from at time zone 'UTC')::date;
  v_n integer;
  v_ns date;
  v_ne date;
  v_ps timestamptz;
  v_pe timestamptz;
  v_count integer := 0;
begin
  v_n := case a_unit
    when 'day' then v_day - a_anchor
    when 'week' then floor((v_day - a_anchor) / 7.0)::integer
    else (extract(year from age(v_day, a_anchor)) * 12 + extract(month from age(v_day, a_anchor)))::integer end;
  v_n := greatest(v_n, 0);
  loop
    v_ns := case a_unit when 'day' then a_anchor + v_n when 'week' then a_anchor + 7 * v_n
      else (a_anchor + make_interval(months => v_n))::date end;
    v_ne := case a_unit when 'day' then a_anchor + v_n + 1 when 'week' then a_anchor + 7 * (v_n + 1)
      else (a_anchor + make_interval(months => v_n + 1))::date end;
    v_ps := greatest((v_ns::timestamp at time zone 'UTC'), a_from);
    v_pe := least((v_ne::timestamp at time zone 'UTC'), a_to);
    exit when v_ps >= a_to or v_pe > a_until or v_count >= 1000;
    if v_pe > v_ps then
      period_start := v_ps;
      period_end := v_pe;
      days := ceil(extract(epoch from ((v_pe at time zone 'UTC') - (v_ps at time zone 'UTC'))) / 86400.0)::integer;
      nominal_days := v_ne - v_ns;
      v_count := v_count + 1;
      return next;
    end if;
    v_n := v_n + 1;
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.rental_price (
  tenant    uuid,
  asset_id  uuid,
  starts_at timestamp with time zone,
  ends_at   timestamp with time zone,
  rate_id   uuid                     DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_kind text;
  v_rate "better_supabase"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."tenant_id" = rental_price.tenant;
  select q.* into v_rate
  from "better_supabase"."rental_rates" q
  where q."tenant_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.request_campaign_launch_approval (
  campaign        uuid,
  confirmed_count integer DEFAULT NULL::integer,
  reason          text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."campaigns";
begin
  select * into v_row from "better_supabase"."campaigns" x where x."id" = request_campaign_launch_approval.campaign for update;
  if v_row."id" is null then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.read'), false)) then
    raise exception 'No campaign has this id' using errcode = 'P0002', hint = 'CAMPAIGN_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'campaigns.send'), false)) then
    raise exception 'You need campaigns.send to ask for a launch approval' using errcode = '42501', hint = 'CAMPAIGN_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'Only a draft campaign can ask for a launch approval' using errcode = '55000', hint = 'CAMPAIGN_STATE';
  end if;
  raise exception 'Launches need no approval: set blocks.campaigns.options.launchApproval and add the approvals block' using errcode = '22023', hint = 'CAMPAIGN_APPROVAL_NOT_REQUIRED';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.restore_form_submission (
  submission_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = restore_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to restore submissions' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
  end if;
  update "better_supabase"."form_submissions" x set
    "archived_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('form_submission.restored', jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id"), 'form-submissions/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/forms');
  perform better_supabase.audit_event(
    event_type => 'form_submission.restored',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.review_form_submission (
  submission_id uuid,
  status        text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."form_submissions"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."form_submissions" x where x."id" = review_form_submission.submission_id for update;
  if not found then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false) or coalesce(v_row."respondent_id" = auth.uid(), false))) then
    raise exception 'submission not found' using errcode = 'P0002', hint = 'FORM_SUBMISSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'forms.review'), false)) then
    raise exception 'not allowed to review submissions' using errcode = '42501', hint = 'FORM_FORBIDDEN';
  end if;
  if review_form_submission.status is null or review_form_submission.status not in ('submitted', 'accepted', 'rejected') then
    raise exception 'status is submitted, accepted or rejected' using errcode = '22023', hint = 'FORM_STATUS_INVALID';
  end if;
  if v_row."status" = 'draft' then
    raise exception 'a draft isn''t submitted yet' using errcode = '55000', hint = 'FORM_SUBMISSION_DRAFT';
  end if;
  update "better_supabase"."form_submissions" x set
    "status" = review_form_submission.status,
    "reviewed_by" = auth.uid(),
    "reviewed_at" = now(),
    "updated_at" = now()
  where x."id" = review_form_submission.submission_id
  returning * into v_row;
  perform "better_supabase".emit_event('form_submission.reviewed', jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id", 'status', v_row."status"), 'form-submissions/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/forms');
  perform better_supabase.audit_event(
    event_type => 'form_submission.reviewed',
    category => 'data',
    target_type => 'form_submission',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'subjectType', coalesce(v_row."subject_type", 'form'), 'subjectId', coalesce(v_row."subject_id", v_row."form_id"::text), 'id', v_row."id", 'formId', v_row."form_id", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'formId', v_row."form_id", 'versionId', v_row."version_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'respondentId', v_row."respondent_id", 'answers', v_row."answers", 'status', v_row."status", 'source', v_row."source", 'reviewedBy', v_row."reviewed_by", 'reviewedAt', v_row."reviewed_at", 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'submittedAt', v_row."submitted_at", 'updatedAt', v_row."updated_at", 'score', v_row."score", 'maxScore', v_row."max_score", 'passed', v_row."passed", 'attribution', v_row."attribution");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.revoke_credit_grant (
  grant_id uuid,
  reason   text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "better_supabase"."credit_lock"(v_grant."tenant_id");
  perform "better_supabase"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(v_grant."tenant_id")::text);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.run_rental_billing (
  tenant      uuid,
  as_of       date    DEFAULT NULL::date,
  pro_forma   boolean DEFAULT false,
  only_rental uuid    DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_as_of date := coalesce(run_rental_billing.as_of, current_date);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if coalesce(run_rental_billing.pro_forma, false) then
    begin
      v_result := "better_supabase"."rental_bill_due"(run_rental_billing.tenant, v_as_of, run_rental_billing.only_rental);
      raise exception 'pro forma' using errcode = 'BS204';
    exception
      when sqlstate 'BS204' then
        null;
    end;
    select coalesce(jsonb_agg(b.value || jsonb_build_object('invoiceId', null) order by b.ordinality), '[]'::jsonb) into v_result
      from jsonb_array_elements(v_result) with ordinality b;
  else
    -- An agent may preview a run, never bill it.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
    v_result := "better_supabase"."rental_bill_due"(run_rental_billing.tenant, v_as_of, run_rental_billing.only_rental);
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false), 'asOf', v_as_of, 'invoices', v_result);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.run_report (
  tenant       uuid,
  definition   jsonb,
  extra_filter jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_compiled jsonb;
  v_cells jsonb;
  v_totals jsonb;
  v_limit integer;
  v_count integer;
  v_matched boolean := true;
  v_any boolean := true;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, 'reports.read'), false)) then
    raise exception 'you cannot run reports in this organization' using errcode = '42501', hint = 'REPORT_FORBIDDEN';
  end if;
  v_compiled := "better_supabase"."compile_report"(run_report.definition, run_report.tenant::text, run_report.extra_filter);
  if v_compiled ->> 'permission' is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_report.tenant, v_compiled ->> 'permission'), false)) then
    raise exception 'you cannot report on this entity in this organization' using errcode = '42501', hint = 'REPORT_ENTITY_FORBIDDEN';
  end if;
  v_limit := (v_compiled ->> 'limit')::integer;
  execute v_compiled ->> 'cells' into v_cells;
  execute v_compiled ->> 'totals' into v_totals;
  v_count := jsonb_array_length(v_cells);
  -- An ungrouped run answers one cell even over no rows, so a run of at most
  -- one cell asks whether any row matched, and then whether the filters
  -- excluded them all.
  if v_count <= 1 then
    execute v_compiled ->> 'matched' into v_matched;
    if not v_matched then
      execute v_compiled ->> 'any' into v_any;
    end if;
  end if;
  if v_count > v_limit then
    select coalesce(jsonb_agg(e.value order by e.ordinality), '[]'::jsonb) into v_cells
      from jsonb_array_elements(v_cells) with ordinality e(value, ordinality) where e.ordinality <= v_limit;
  end if;
  return jsonb_build_object(
    'entity', v_compiled -> 'entity',
    'columns', v_compiled -> 'columns',
    'cells', v_cells,
    'totals', coalesce(v_totals, '{}'::jsonb),
    'rowCount', jsonb_array_length(v_cells),
    'truncated', v_count > v_limit,
    'empty', case when v_matched then null when v_any then 'filtered' else 'no_rows' end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.save_rental_rate (
  tenant uuid,
  item   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "better_supabase"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' not in ('on_close', 'day', 'week', 'month') then
    raise exception 'billingInterval is on_close, day, week or month' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."tenant_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "better_supabase"."rental_rates" ("tenant_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."rental_rates" x where x."id" = v_id and x."tenant_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    perform "better_supabase".emit_event('rental_rate.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active"), 'rental-rates/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental_rate.created',
    category => 'billing',
    target_type => 'rental_rate',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created a rental rate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active")
  );
  else
    perform "better_supabase".emit_event('rental_rate.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active"), 'rental-rates/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental_rate.updated',
    category => 'billing',
    target_type => 'rental_rate',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated a rental rate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.seed_tenant_defaults (
  p_tenant   uuid,
  p_variants jsonb DEFAULT '{}'::jsonb,
  p_locale   text  DEFAULT 'en'::text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  perform "better_supabase"."seed_attachments_defaults"(p_tenant, p_variants ->> 'attachments', p_locale);
  perform "better_supabase"."seed_inbox_defaults"(p_tenant, p_variants ->> 'inbox', p_locale);
  perform "better_supabase"."seed_calendar_defaults"(p_tenant, p_variants ->> 'calendar', p_locale);
  perform "better_supabase"."seed_cases_defaults"(p_tenant, p_variants ->> 'cases', p_locale);
  perform "better_supabase"."seed_pipelines_defaults"(p_tenant, p_variants ->> 'pipelines', p_locale);
  perform "better_supabase"."seed_leave_defaults"(p_tenant, p_variants ->> 'leave', p_locale);
  perform "better_supabase"."seed_risks_defaults"(p_tenant, p_variants ->> 'risks', p_locale);
  perform "better_supabase"."seed_tax_defaults"(p_tenant, p_variants ->> 'tax', p_locale);
  perform "better_supabase"."seed_accounting_defaults"(p_tenant, p_variants ->> 'accounting', p_locale);
  perform "better_supabase"."seed_document_templates_defaults"(p_tenant, p_variants ->> 'document-templates', p_locale);
  perform "better_supabase"."metrics_backfill"(null, p_tenant, now(), null);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_credit_allowance (
  tenant uuid,
  plan   text,
  amount numeric,
  period text    DEFAULT 'billing'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan;
  v_new := not found;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    perform "better_supabase".emit_event('credit_allowance.created', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.created',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'set a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing')
      where x."id" = v_row."id"
      returning * into v_row;
    perform "better_supabase".emit_event('credit_allowance.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.updated',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'changed a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_credit_rate (
  meter   text,
  credits numeric,
  per     numeric DEFAULT 1,
  unit    text    DEFAULT NULL::text,
  label   text    DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  v_new := not exists (select 1 from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter);
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    perform "better_supabase".emit_event('credit_rate.created', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.created',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'set a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  else
    perform "better_supabase".emit_event('credit_rate.updated', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.updated',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'changed a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_credit_threshold (
  tenant    uuid,
  threshold numeric
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  perform "better_supabase".emit_event('credit_account.updated', jsonb_build_object('organizationId', set_credit_threshold.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = set_credit_threshold.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text), 'credit-accounts/' || set_credit_threshold.tenant::text, (set_credit_threshold.tenant)::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_account.updated',
    category => 'configuration',
    target_type => 'credit_account',
    record_id => set_credit_threshold.tenant::text,
    summary => 'changed the low-balance threshold',
    tenant => (set_credit_threshold.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', set_credit_threshold.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = set_credit_threshold.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text)
  );
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.spend_credits (
  tenant          uuid,
  actions         jsonb,
  idempotency_key text  DEFAULT NULL::text,
  source          text  DEFAULT NULL::text,
  metadata        jsonb DEFAULT NULL::jsonb,
  actor           uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(spend_credits.tenant);
  perform "better_supabase"."credit_sync"(spend_credits.tenant);
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."tenant_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.submit_public_form (
  token         text,
  answers       jsonb,
  bot_token     text  DEFAULT NULL::text,
  submission_id uuid  DEFAULT NULL::uuid,
  attribution   jsonb DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_form_id uuid;
  v_headers jsonb;
  v_caller text;
  v_allowed boolean;
  v_retry integer;
  v_result jsonb;
begin
  select x."id" into v_form_id
  from "better_supabase"."share_links" k
  join "better_supabase"."forms" x on x."id" = better_supabase.try_column_type(k."subject_id", (null::"better_supabase"."forms")."id") and x."tenant_id" = k."tenant_id"
  where k."token_hash" = encode(extensions.digest(convert_to(submit_public_form.token, 'utf8'), 'sha256'), 'hex')
    and k."subject_type" = 'form'
    and k."revoked_at" is null
    and (k."expires_at" is null or k."expires_at" > now())
    and (k."max_uses" is null or k."use_count" < k."max_uses")
    and k."password_hash" is null
    and k."role" = 'respond';
  if v_form_id is null then
    raise exception 'this form link isn''t valid' using errcode = 'P0002', hint = 'FORM_LINK_INVALID';
  end if;
  v_headers := nullif(current_setting('request.headers', true), '')::jsonb;
  v_caller := coalesce(auth.uid()::text, 'ip:' || coalesce(nullif(trim(reverse(split_part(reverse(v_headers ->> 'x-forwarded-for'), ',', 1))), ''), 'unknown'));
  select h.allowed, h.retry_after into v_allowed, v_retry
    from "better_supabase"."hit_rate_limit"('forms:' || v_form_id::text, v_caller, 20, 'PT1H'::interval) h;
  if not v_allowed then
    raise sqlstate 'PGRST' using
      message = json_build_object(
        'code', 'BS429',
        'message', 'Rate limit for this form exceeded: 20 submissions per PT1H',
        'details', format('Retry after %s seconds.', v_retry),
        'hint', null
      )::text,
      detail = json_build_object(
        'status', 429,
        'status_text', 'Too Many Requests',
        'headers', json_build_object('Retry-After', v_retry::text)
      )::text;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_public_form_submission"(uuid, jsonb, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb, $3::text)', v_hook::oid::regproc)
        using v_form_id, submit_public_form.answers, submit_public_form.bot_token;
    end if;
  end;
  v_result := "better_supabase"."form_submission_save"(v_form_id, submit_public_form.answers, null, null, auth.uid(), 'public', false, submit_public_form.submission_id,
    (select jsonb_object_agg(a.key, left(a.value, 500))
     from jsonb_each_text(case when jsonb_typeof(submit_public_form.attribution) = 'object' then submit_public_form.attribution else '{}'::jsonb end) a
     where a.key in ('utmSource', 'utmMedium', 'utmCampaign', 'utmTerm', 'utmContent', 'gclid', 'fbclid', 'referrer', 'landingPage') and nullif(btrim(a.value), '') is not null));
  return jsonb_build_object('id', v_result -> 'id', 'status', v_result -> 'status', 'submittedAt', v_result -> 'submittedAt');
end;
$function$;

ALTER TABLE "better_supabase"."campaign_test_sends"
  ADD CONSTRAINT "campaign_test_sends_campaign_id_fkey" FOREIGN KEY (campaign_id) REFERENCES better_supabase.campaigns(id) ON DELETE CASCADE;

ALTER TABLE "better_supabase"."campaign_test_sends"
  ADD CONSTRAINT "campaign_test_sends_sent_by_fkey" FOREIGN KEY (sent_by) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE "better_supabase"."credit_transactions"
  ADD CONSTRAINT "credit_transactions_grant_id_fkey" FOREIGN KEY (grant_id) REFERENCES better_supabase.credit_grants(id) ON DELETE CASCADE;

ALTER TABLE "better_supabase"."form_submissions"
  ADD CONSTRAINT "bsb_form_submissions_attribution_check" CHECK (((jsonb_typeof(attribution) = 'object'::text) AND (octet_length((attribution)::text) <= 8192)));

ALTER TABLE "better_supabase"."rental_periods"
  ADD CONSTRAINT "rental_periods_rental_id_fkey" FOREIGN KEY (rental_id) REFERENCES better_supabase.rentals(id) ON DELETE CASCADE;

ALTER TABLE "better_supabase"."rental_rates"
  ADD CONSTRAINT "bsb_rental_rates_billing_interval_check" CHECK ((billing_interval = ANY (ARRAY['on_close'::text, 'day'::text, 'week'::text, 'month'::text])));

ALTER TABLE "better_supabase"."rentals"
  ADD CONSTRAINT "bsb_rentals_billing_interval_check" CHECK ((billing_interval = ANY (ARRAY['on_close'::text, 'day'::text, 'week'::text, 'month'::text])));

ALTER TABLE "better_supabase"."rentals"
  ADD CONSTRAINT "bsb_rentals_check1" CHECK (((kind = 'rental'::text) OR (billing_interval = 'on_close'::text)));

ALTER TABLE "better_supabase"."rentals"
  ADD CONSTRAINT "bsb_rentals_check2" CHECK ((blocked_until >= ends_at));

ALTER TABLE "better_supabase"."rentals"
  ADD CONSTRAINT "bsb_rentals_check3" CHECK (((kind = 'block'::text) OR ((party_type IS NOT NULL) AND (party_id IS NOT NULL) AND (unit IS NOT NULL) AND (units IS
    NOT NULL) AND (unit_price IS NOT NULL) AND (currency IS NOT NULL))));

CREATE VIEW "better_supabase"."maintenance_jobs" WITH (security_invoker=true) AS  SELECT j.job,
    j.fn AS function,
    j.every_interval AS every,
    s.last_run_at,
    s.last_status,
    s.last_error,
    COALESCE(s.runs, (0)::bigint) AS runs,
    ((s.last_run_at IS NULL) OR ((s.last_run_at + j.every_interval) <= now())) AS due
   FROM (( VALUES ('bill_due_rentals'::text,'"better_supabase"."bill_due_rentals"'::text,'01:00:00'::interval), ('digest_run'::text,'"better_supabase"."run_notification_digests"'::text,'01:00:00'::interval), ('expire_approvals'::text,'"better_supabase"."expire_approvals"'::text,'00:15:00'::interval), ('expire_support_sessions'::text,'"better_supabase"."expire_support_sessions"'::text,'00:05:00'::interval), ('expire_work_item_claims'::text,'"better_supabase"."expire_work_item_claims"'::text,'00:01:00'::interval), ('import_chunks'::text,'"better_supabase"."import_chunk_maintenance"'::text,'01:00:00'::interval), ('prune_auth_tables'::text,'better_supabase.prune_auth_tables'::text,'01:00:00'::interval), ('purge_chat_state'::text,'"better_supabase"."purge_chat_state"'::text,'00:15:00'::interval), ('purge_cron_run_details'::text,'better_supabase.purge_cron_run_details'::text,'01:00:00'::interval), ('purge_expired_trash'::text,'"better_supabase"."purge_expired_trash"'::text,'1 day'::interval), ('purge_idempotency_keys'::text,'better_supabase.purge_idempotency_keys'::text,'01:00:00'::interval), ('purge_rate_limits'::text,'better_supabase.purge_rate_limits'::text,'00:15:00'::interval), ('purge_usage_events'::text,'"better_supabase"."purge_usage_events"'::text,'1 day'::interval), ('purge_webhook_deliveries'::text,'"better_supabase"."purge_webhook_deliveries"'::text,'1 day'::interval), ('purge_webhooks'::text,'better_supabase.purge_webhooks'::text,'1 day'::interval), ('roll_iterations'::text,'"better_supabase"."roll_iterations"'::text,'1 day'::interval), ('send_approval_digest'::text,'"better_supabase"."send_approval_digest"'::text,'1 day'::interval)) j(job, fn, every_interval)
     LEFT JOIN better_supabase.maintenance_state s ON ((s.job = j.job)));

CREATE INDEX campaign_test_sends_campaign_idx ON better_supabase.campaign_test_sends USING btree (campaign_id, created_at);

CREATE INDEX campaign_test_sends_sent_by_idx ON better_supabase.campaign_test_sends USING btree (sent_by)
  WHERE (sent_by IS NOT NULL);

CREATE INDEX campaign_test_sends_tenant_idx ON better_supabase.campaign_test_sends USING btree (tenant_id, created_at);

CREATE INDEX credit_allowances_tenant_idx ON better_supabase.credit_allowances USING btree (tenant_id);

CREATE INDEX credit_grants_expiry_idx ON better_supabase.credit_grants USING btree (expires_at)
  WHERE ((status = 'active'::text) AND (expires_at IS NOT NULL));

CREATE UNIQUE INDEX credit_grants_period_key ON better_supabase.credit_grants USING btree (tenant_id, period_starts_at)
  WHERE (kind = 'allowance'::text);

CREATE UNIQUE INDEX credit_grants_request_key ON better_supabase.credit_grants USING btree (tenant_id, request_key)
  WHERE (request_key IS NOT NULL);

CREATE INDEX credit_grants_spend_idx ON better_supabase.credit_grants USING btree (tenant_id, expires_at)
  WHERE (status = 'active'::text);

CREATE INDEX credit_grants_tenant_idx ON better_supabase.credit_grants USING btree (tenant_id, created_at DESC);

CREATE INDEX credit_transactions_grant_idx ON better_supabase.credit_transactions USING btree (grant_id)
  WHERE (grant_id IS NOT NULL);

CREATE UNIQUE INDEX credit_transactions_request_key ON better_supabase.credit_transactions USING btree (tenant_id, request_key)
  WHERE (request_key IS NOT NULL);

CREATE INDEX credit_transactions_tenant_idx ON better_supabase.credit_transactions USING btree (tenant_id, created_at DESC);

CREATE INDEX rental_periods_invoice_idx ON better_supabase.rental_periods USING btree (invoice_id)
  WHERE (invoice_id IS NOT NULL);

CREATE INDEX rental_periods_tenant_idx ON better_supabase.rental_periods USING btree (tenant_id, starts_at DESC);

CREATE INDEX rentals_billing_idx ON better_supabase.rentals USING btree (tenant_id, billed_until)
  WHERE ((billing_interval <> 'on_close'::text) AND (status = ANY (ARRAY['checked_out'::text, 'returned'::text])));

CREATE CONSTRAINT TRIGGER bsb_audit
  AFTER INSERT OR DELETE OR UPDATE ON better_supabase.credit_accounts DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  WHEN (((better_supabase.import_run() IS NULL) OR (current_setting('better_supabase.import_audit'::text, true) IS DISTINCT FROM 'summary'::text)))
  EXECUTE FUNCTION better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_account","event_prefix":"credit_account"}');

CREATE TRIGGER bsb_updated_at
  BEFORE UPDATE ON better_supabase.credit_accounts
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.set_updated_at('updated_at');

CREATE CONSTRAINT TRIGGER bsb_audit
  AFTER INSERT OR DELETE OR UPDATE ON better_supabase.credit_allowances DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  WHEN (((better_supabase.import_run() IS NULL) OR (current_setting('better_supabase.import_audit'::text, true) IS DISTINCT FROM 'summary'::text)))
  EXECUTE FUNCTION better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_allowance","event_prefix":"credit_allowance"}');

CREATE CONSTRAINT TRIGGER bsb_audit
  AFTER INSERT OR DELETE OR UPDATE ON better_supabase.credit_grants DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  WHEN (((better_supabase.import_run() IS NULL) OR (current_setting('better_supabase.import_audit'::text, true) IS DISTINCT FROM 'summary'::text)))
  EXECUTE FUNCTION better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_grant","event_prefix":"credit_grant"}');

CREATE CONSTRAINT TRIGGER bsb_audit
  AFTER INSERT OR DELETE OR UPDATE ON better_supabase.credit_rates DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  WHEN (((better_supabase.import_run() IS NULL) OR (current_setting('better_supabase.import_audit'::text, true) IS DISTINCT FROM 'summary'::text)))
  EXECUTE FUNCTION better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_rate","event_prefix":"credit_rate"}');

CREATE TRIGGER bsb_updated_at
  BEFORE UPDATE ON better_supabase.credit_rates
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.set_updated_at('updated_at');

CREATE CONSTRAINT TRIGGER bsb_audit
  AFTER INSERT OR DELETE OR UPDATE ON better_supabase.credit_transactions DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW
  WHEN (((better_supabase.import_run() IS NULL) OR (current_setting('better_supabase.import_audit'::text, true) IS DISTINCT FROM 'summary'::text)))
  EXECUTE FUNCTION better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_transaction","event_prefix":"credit_transaction"}');

CREATE TRIGGER bsb_credit_usage_consume
  AFTER INSERT OR UPDATE ON better_supabase.usage_counters
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.credit_usage_consume();

CREATE POLICY "bsb_campaign_test_sends_read" ON "better_supabase"."campaign_test_sends"
  FOR SELECT
  TO "authenticated"
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('campaigns.read'::text) AS tenant_ids_with))));

CREATE POLICY "bsb_tenant_scope_delete" ON "better_supabase"."campaign_test_sends"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "better_supabase"."campaign_test_sends"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."campaign_test_sends"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('campaigns.read'::text) AS tenant_ids_with)))));

CREATE POLICY "bsb_tenant_scope_update" ON "better_supabase"."campaign_test_sends"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_credit_accounts_read" ON "better_supabase"."credit_accounts"
  FOR SELECT
  TO "authenticated"
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('credits.read'::text) AS tenant_ids_with))));

CREATE POLICY "bsb_tenant_scope_delete" ON "better_supabase"."credit_accounts"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "better_supabase"."credit_accounts"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."credit_accounts"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('credits.read'::text) AS tenant_ids_with)))));

CREATE POLICY "bsb_tenant_scope_update" ON "better_supabase"."credit_accounts"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_credit_grants_read" ON "better_supabase"."credit_grants"
  FOR SELECT
  TO "authenticated"
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('credits.read'::text) AS tenant_ids_with))));

CREATE POLICY "bsb_tenant_scope_delete" ON "better_supabase"."credit_grants"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "better_supabase"."credit_grants"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."credit_grants"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('credits.read'::text) AS tenant_ids_with)))));

CREATE POLICY "bsb_tenant_scope_update" ON "better_supabase"."credit_grants"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_credit_rates_read" ON "better_supabase"."credit_rates"
  FOR SELECT
  TO "authenticated"
  USING (true);

CREATE POLICY "bsb_credit_transactions_read" ON "better_supabase"."credit_transactions"
  FOR SELECT
  TO "authenticated"
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('credits.read'::text) AS tenant_ids_with))));

CREATE POLICY "bsb_tenant_scope_delete" ON "better_supabase"."credit_transactions"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "better_supabase"."credit_transactions"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."credit_transactions"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('credits.read'::text) AS tenant_ids_with)))));

CREATE POLICY "bsb_tenant_scope_update" ON "better_supabase"."credit_transactions"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_rental_periods_read" ON "better_supabase"."rental_periods"
  FOR SELECT
  TO "authenticated"
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('rentals.read'::text) AS tenant_ids_with))));

CREATE POLICY "bsb_tenant_scope_delete" ON "better_supabase"."rental_periods"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "better_supabase"."rental_periods"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."rental_periods"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR (tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('rentals.read'::text) AS tenant_ids_with)))));

CREATE POLICY "bsb_tenant_scope_update" ON "better_supabase"."rental_periods"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

REVOKE ALL ON FUNCTION "api"."activity_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."activity_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."adjust_credits"(uuid, numeric, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."adjust_credits"(uuid, numeric, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."bill_due_rentals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."bill_due_rentals"() TO "service_role";

REVOKE ALL ON FUNCTION "api"."claim_campaign_test_send"(uuid, text[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."claim_campaign_test_send"(uuid, text[]) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."credit_balance"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."credit_balance"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."deal_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."deal_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."delete_credit_allowance"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."delete_credit_allowance"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."delete_credit_rate"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."delete_credit_rate"(text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."estimate_credits"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."estimate_credits"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."expire_credits"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."expire_credits"(integer) TO "service_role";

REVOKE ALL ON FUNCTION "api"."grant_credits"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."grant_credits"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."import_activity"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."import_activity"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."import_deal"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."import_deal"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."import_pipeline"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."import_pipeline"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."import_pipeline_stage"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."import_pipeline_stage"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."launch_campaign"(uuid, timestamp WITH time zone, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."launch_campaign"(uuid, timestamp WITH time zone, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_credit_allowances"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_credit_allowances"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_credit_grants"(uuid, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_credit_grants"(uuid, boolean) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_credit_rates"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_credit_rates"() TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_credit_transactions"(uuid, integer, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_credit_transactions"(uuid, integer, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_rental_periods"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_rental_periods"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."metric_status"(text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."metric_status"(text, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."metrics_backfill"(text, uuid, timestamp WITH time zone, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."metrics_backfill"(text, uuid, timestamp WITH time zone, integer) TO "service_role";

REVOKE ALL ON FUNCTION "api"."metrics_rollup_range"(text, timestamp WITH time zone, timestamp WITH time zone, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."metrics_rollup_range"(text, timestamp WITH time zone, timestamp WITH time zone, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."pipeline_id"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."pipeline_id"(uuid, jsonb) TO "service_role";

REVOKE ALL ON FUNCTION "api"."pipeline_stage_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."pipeline_stage_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."pipeline_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."pipeline_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."preview_campaign_audience"(uuid, integer, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."preview_campaign_audience"(uuid, integer, boolean) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."request_campaign_launch_approval"(uuid, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."request_campaign_launch_approval"(uuid, integer, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."revoke_credit_grant"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."revoke_credit_grant"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."run_rental_billing"(uuid, date, boolean, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."run_rental_billing"(uuid, date, boolean, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_credit_allowance"(uuid, text, numeric, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_credit_allowance"(uuid, text, numeric, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_credit_rate"(text, numeric, numeric, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_credit_rate"(text, numeric, numeric, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."set_credit_threshold"(uuid, numeric) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."set_credit_threshold"(uuid, numeric) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."submit_public_form"(text, jsonb, text, uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."submit_public_form"(text, jsonb, text, uuid, jsonb) TO "anon", "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."activity_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."activity_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."adjust_credits"(uuid, numeric, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."adjust_credits"(uuid, numeric, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."bill_due_rentals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."bill_due_rentals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."campaign_audience"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."claim_campaign_test_send"(uuid, text[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."claim_campaign_test_send"(uuid, text[]) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."credit_allowance_for"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_available"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_balance"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."credit_balance"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_grant_add"(uuid, text, numeric, timestamp WITH time zone, timestamp WITH time zone, text, text, text, text, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_grant_close"(uuid, text, text) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_lock"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_low_check"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_pending_allowance"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_post"(uuid, uuid, numeric) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_price"(jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_sync"(uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."credit_usage_consume"() FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."deal_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."deal_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."delete_credit_allowance"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."delete_credit_allowance"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."delete_credit_rate"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."delete_credit_rate"(text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."estimate_credits"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."estimate_credits"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."expire_credits"(integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."expire_credits"(integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."form_submission_lead"(uuid, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."form_submission_save"(uuid, jsonb, text, text, uuid, text, boolean, uuid, jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."grant_credits"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."grant_credits"(uuid, jsonb) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."import_activity"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."import_activity"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."import_deal"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."import_deal"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."import_pipeline"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."import_pipeline"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."import_pipeline_stage"(uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."import_pipeline_stage"(uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."launch_campaign"(uuid, timestamp WITH time zone, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."launch_campaign"(uuid, timestamp WITH time zone, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_credit_allowances"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_credit_allowances"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_credit_grants"(uuid, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_credit_grants"(uuid, boolean) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_credit_rates"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_credit_rates"() TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_credit_transactions"(uuid, integer, timestamp WITH time zone) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_credit_transactions"(uuid, integer, timestamp WITH time zone) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_rental_periods"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_rental_periods"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."metric_status"(text, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."metric_status"(text, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."metrics_backfill"(text, uuid, timestamp WITH time zone, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."metrics_backfill"(text, uuid, timestamp WITH time zone, integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."metrics_rollup_range"(text, timestamp WITH time zone, timestamp WITH time zone, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."metrics_rollup_range"(text, timestamp WITH time zone, timestamp WITH time zone, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."pipeline_id"(uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."pipeline_id"(uuid, jsonb) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."pipeline_stage_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."pipeline_stage_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."pipeline_updated_at"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."pipeline_updated_at"(text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."preview_campaign_audience"(uuid, integer, boolean) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."rental_bill"(uuid, timestamp WITH time zone, boolean) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."rental_bill_due"(uuid, date, uuid) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."rental_billing_periods"(date, text, timestamp WITH time zone, timestamp WITH time zone, timestamp WITH time zone) FROM PUBLIC;

REVOKE ALL ON FUNCTION "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."request_campaign_launch_approval"(uuid, integer, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."revoke_credit_grant"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."revoke_credit_grant"(uuid, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_credit_allowance"(uuid, text, numeric, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_credit_allowance"(uuid, text, numeric, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."set_credit_threshold"(uuid, numeric) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."set_credit_threshold"(uuid, numeric) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."submit_public_form"(text, jsonb, text, uuid, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."submit_public_form"(text, jsonb, text, uuid, jsonb) TO "anon", "authenticated", "service_role";

GRANT SELECT ON TABLE "better_supabase"."campaign_test_sends" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."campaign_test_sends" TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."credit_accounts" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."credit_accounts" TO "service_role";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."credit_allowances" TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."credit_grants" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."credit_grants" TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."credit_rates" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."credit_rates" TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."credit_transactions" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."credit_transactions" TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."rental_periods" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."rental_periods" TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."maintenance_jobs" TO "service_role";
