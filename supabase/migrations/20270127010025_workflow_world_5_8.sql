ALTER TABLE "workflow"."workflow_events"
  ADD COLUMN "consumed_through" integer;

ALTER TABLE "workflow"."workflow_runs"
  ADD COLUMN "app_prefix" character varying;

CREATE TABLE "workflow"."workflow_lock_calls" (
  "run_id"         character varying NOT NULL,
  "correlation_id" character varying NOT NULL,
  "scope"          character varying NOT NULL,
  "key"            character varying NOT NULL,
  "concurrency"    bigint NOT NULL,
  "lease_ttl_ms"   bigint NOT NULL,
  "closed_reason"  character varying,
  "fencing_token"  bigint,
  "closed_at_ms"   bigint,
  CONSTRAINT "workflow_lock_calls_run_id_correlation_id_pk" PRIMARY KEY (run_id, correlation_id)
);

ALTER TABLE "workflow"."workflow_lock_calls"
  ENABLE ROW LEVEL SECURITY;

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "workflow"."workflow_lock_calls" TO "service_role";

CREATE TABLE "workflow"."workflow_lock_keys" (
  "scope" character varying NOT NULL,
  "key"   character varying NOT NULL,
  "state" jsonb NOT NULL,
  CONSTRAINT "workflow_lock_keys_scope_key_pk" PRIMARY KEY (scope, key)
);

ALTER TABLE "workflow"."workflow_lock_keys"
  ENABLE ROW LEVEL SECURITY;

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "workflow"."workflow_lock_keys" TO "service_role";

CREATE TABLE "workflow"."workflow_swept_runs" (
  "run_id"   character varying NOT NULL,
  "swept_at" timestamp WITH time zone NOT NULL DEFAULT now(),
  CONSTRAINT "workflow_swept_runs_pkey" PRIMARY KEY (run_id)
);

ALTER TABLE "workflow"."workflow_swept_runs"
  ENABLE ROW LEVEL SECURITY;

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "workflow"."workflow_swept_runs" TO "service_role";
