import type { AiKeysEvents } from "../../blocks/ai-keys/events.ts";
import type { BlockSqlEvents, BlockSqlNames } from "../context.ts";

export const KEYS = {
  id: "id",
  tenant: "tenant_id",
  provider: "provider",
  name: "name",
  credentialRef: "credential_ref",
  settings: "settings",
  enabled: "enabled",
  createdBy: "created_by",
  lastUsedAt: "last_used_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

export const BATCHES = {
  id: "id",
  tenant: "tenant_id",
  user: "user_id",
  provider: "provider",
  reference: "reference",
  status: "status",
  rawStatus: "raw_status",
  itemCount: "item_count",
  counts: "counts",
  error: "error",
  metadata: "metadata",
  resultsSaved: "results_saved",
  polls: "polls",
  nextPollAt: "next_poll_at",
  expiresAt: "expires_at",
  completedAt: "completed_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

export const ITEMS = {
  batch: "batch_id",
  request: "request_id",
  tenant: "tenant_id",
  status: "status",
  output: "output",
  usage: "usage",
  error: "error",
  createdAt: "created_at",
} as const;

const EVENTS: BlockSqlEvents<AiKeysEvents> = {
  "ai_provider_key.created": {
    subject: "organizations",
    payload: ["organizationId", "keyId", "provider", "name"],
  },
  "ai_provider_key.updated": {
    subject: "organizations",
    payload: ["organizationId", "keyId", "provider", "name"],
  },
  "ai_provider_key.deleted": {
    subject: "organizations",
    payload: ["organizationId", "keyId", "provider", "name"],
  },
};

export const AI_KEYS_NAMES: BlockSqlNames = {
  events: EVENTS,
  options: ["pollEvery"],
  tables: {
    keys: {
      name: "ai_provider_keys",
      columns: KEYS,
      lifecycle: { tenant: "tenant", credentials: ["credentialRef"] },
      app: {},
      optional: [
        "settings",
        "enabled",
        "createdBy",
        "lastUsedAt",
        "createdAt",
        "updatedAt",
      ],
    },
    batches: {
      name: "ai_batches",
      columns: BATCHES,
      lifecycle: { user: "user", tenant: "tenant" },
      app: {},
      optional: [
        "rawStatus",
        "itemCount",
        "counts",
        "error",
        "metadata",
        "polls",
        "expiresAt",
        "completedAt",
        "updatedAt",
      ],
      typed: ["status"],
    },
    items: {
      name: "ai_batch_items",
      columns: ITEMS,
      lifecycle: { tenant: "tenant" },
      app: {},
      optional: ["usage", "error", "createdAt"],
      typed: ["status"],
    },
  },
};
