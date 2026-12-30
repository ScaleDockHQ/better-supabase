import type { BlockSqlTableLifecycle } from "../context.ts";

/** The columns an export leaves out: `omit` and the credential refs. */
export function exportOmits(
  lifecycle: BlockSqlTableLifecycle | undefined,
): readonly string[] {
  return [
    ...new Set([...(lifecycle?.omit ?? []), ...(lifecycle?.credentials ?? [])]),
  ];
}

/**
 * Modules whose tables decide access, billing, usage, keys or platform state. A
 * restore runs as the service role for a tenant, so it never writes them: an
 * edited export could otherwise make its importer an owner or lift a quota.
 */
export const CONTROL_MODULES: readonly string[] = [
  "memberships",
  "invitations",
  "permissions",
  "impersonation",
  "sessions",
  "api-keys",
  "service-accounts",
  "usage",
  "billing",
  "entitlements",
  "flags",
  "audit",
  "outbox",
  "sso",
  "domains",
  "imports",
  "signing-keys",
  "security-events",
  "rate-limit",
  "ai-keys",
  "credentials",
  "teams",
  "guests",
  "record-shares",
  "approvals",
  "access-requests",
  "agents",
  "share-links",
  "oauth-server",
  "mfa",
  "identities",
  "organizations",
  "connectors",
  "agent-checkout",
];

/**
 * Tables of other blocks that grant access or hold a secret: `module.table`.
 * `tests/sql/modules/data-lifecycle-restore.test.ts` fails when a block adds a
 * tenant table whose name says it decides access and neither list has it.
 */
export const CONTROL_TABLES: readonly string[] = [
  // A tool approval lets an agent's tool call run; a restore must not revive one.
  "ai-chat.approvals",
  "drive.grants",
  "drive.driveGrants",
  "inspections.members",
  "knowledge.collectionGrants",
  "messaging.members",
  "deals.members",
  "subjects.members",
  "webhooks.secrets",
  "workflow-editor.credentials",
];

/** Whether a restore never writes this table of a block. */
export const isControlTable = (module: string, logical: string): boolean =>
  CONTROL_MODULES.includes(module) ||
  CONTROL_TABLES.includes(`${module}.${logical}`);
