import type { BlockSqlNames } from "../context.ts";

/** The tables, columns and options of the chat-sdk-state module. */
export const CHAT_SDK_STATE_NAMES: BlockSqlNames = {
  options: ["storage"],
  tables: {
    subscriptions: {
      name: "chat_state_subscriptions",
      app: { writes: false },
      optional: ["createdAt"],
      columns: {
        prefix: "key_prefix",
        thread: "thread_id",
        createdAt: "created_at",
      },
    },
    locks: {
      name: "chat_state_locks",
      app: { writes: false },
      optional: ["updatedAt"],
      columns: {
        prefix: "key_prefix",
        thread: "thread_id",
        token: "token",
        expiresAt: "expires_at",
        updatedAt: "updated_at",
      },
    },
    cache: {
      name: "chat_state_cache",
      app: { writes: false },
      optional: ["updatedAt"],
      columns: {
        prefix: "key_prefix",
        key: "cache_key",
        value: "value",
        expiresAt: "expires_at",
        updatedAt: "updated_at",
      },
    },
    lists: {
      name: "chat_state_lists",
      app: { writes: false },
      columns: {
        id: "id",
        prefix: "key_prefix",
        key: "list_key",
        value: "value",
        expiresAt: "expires_at",
      },
    },
    queues: {
      name: "chat_state_queues",
      app: { writes: false },
      columns: {
        id: "id",
        prefix: "key_prefix",
        thread: "thread_id",
        value: "value",
        expiresAt: "expires_at",
      },
    },
    installations: {
      name: "chat_installations",
      app: { writes: false },
      // An app that runs one bot per deployment needs no install registry.
      optionalTable: true,
      optional: ["metadata", "installedBy"],
      // The row outlives a tenant purge until the app revokes its credential
      // (installations.uninstallTenant in better-supabase/chat-sdk), so the
      // purger doesn't revoke it.
      lifecycle: {
        tenant: "tenant",
        purge: false,
        credentials: ["credentialRef"],
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        adapter: "adapter",
        externalId: "external_id",
        credentialRef: "credential_ref",
        metadata: "metadata",
        installedBy: "installed_by",
        installedAt: "installed_at",
        uninstalledAt: "uninstalled_at",
      },
    },
  },
};
