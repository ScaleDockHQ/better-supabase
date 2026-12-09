import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// PGlite has no Vault, so this holds what the block reads and writes there.
const PRELUDE = `create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), secret text, name text, description text);
create view vault.decrypted_secrets as select id, secret as decrypted_secret from vault.secrets;
create function vault.create_secret(secret text, name text default null, description text default null)
returns uuid language sql as $$
  insert into vault.secrets (secret, name, description) values (secret, name, description) returning id
$$;`;

describe(
  "webhook endpoints and deliveries of another organization",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["permissions", "webhooks"],
      prelude: PRELUDE,
      setup: [
        seed(
          "endpoint",
          `insert into ${T}.webhook_endpoints (tenant_id, name, url) values ('${OTHER}', 'Hook', 'https://example.com/hook')`,
        ),
        seed(
          "delivery",
          `insert into ${T}.webhook_deliveries (endpoint_id, event_type, payload) values ($endpoint, 'ping', '{}'::jsonb)`,
        ),
      ].join("\n"),
      read: "webhooks.read",
      calls: {
        endpoint: [
          "dispatch_webhook($id, 'ping', '{}'::jsonb)",
          "rotate_webhook_secret($id)",
          `update_webhook_endpoint($id, '{"name":"Renamed"}'::jsonb)`,
          "delete_webhook_endpoint($id)",
        ],
        delivery: ["redeliver_webhook($id)", "get_webhook_delivery($id)"],
      },
      returns: new Set(["get_webhook_delivery"]),
      reads: new Set(["get_webhook_delivery"]),
      forbidden: "42501 WEBHOOK_FORBIDDEN %",
      holder: true,
    });
  },
);
