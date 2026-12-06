/**
 * The oldest release `upgrade` upgrades from. Every module step and table move
 * that an earlier release needed is gone, so an install below this release
 * upgrades with that release's CLI first.
 */
export const UPGRADE_FLOOR_RELEASE = "0.95.0";

/** `UPGRADE_FLOOR_RELEASE` as `major.minor`, for messages and `npx`. */
const FLOOR = UPGRADE_FLOOR_RELEASE.split(".").slice(0, 2).join(".");

/**
 * Each SQL module's version in `UPGRADE_FLOOR_RELEASE`, for modules above
 * version 1. A module that is not listed was at version 1 or did not exist yet,
 * so every installed version reaches its floor.
 */
export const UPGRADE_FLOOR_VERSIONS: Readonly<Record<string, number>> = {
  activities: 4,
  agents: 2,
  "ai-chat": 6,
  "ai-files": 3,
  "ai-keys": 2,
  "ai-schedules": 3,
  "api-keys": 4,
  approvals: 8,
  attachments: 10,
  audit: 16,
  automations: 2,
  billing: 6,
  catalog: 6,
  "chat-sdk-state": 2,
  collections: 3,
  comments: 10,
  compliance: 4,
  consents: 3,
  contacts: 3,
  "custom-fields": 4,
  "data-lifecycle": 9,
  deadlines: 2,
  domains: 2,
  donations: 2,
  drive: 2,
  "drive-files": 2,
  employees: 2,
  expenses: 2,
  "field-encryption": 2,
  flags: 4,
  forms: 2,
  goals: 2,
  hiring: 2,
  idempotency: 2,
  impersonation: 3,
  imports: 4,
  inbox: 11,
  incidents: 4,
  "incoming-webhooks": 5,
  inventory: 6,
  invitations: 2,
  invoices: 4,
  knowledge: 7,
  leases: 3,
  leave: 3,
  ledger: 3,
  "mail-sync": 2,
  memberships: 3,
  memory: 5,
  messaging: 2,
  moderation: 2,
  notifications: 12,
  onboarding: 2,
  orders: 5,
  outbox: 7,
  passes: 2,
  profiles: 3,
  push: 3,
  queue: 16,
  quotes: 3,
  "rate-limit": 2,
  reactions: 2,
  reviews: 2,
  "saved-views": 2,
  search: 6,
  sequences: 2,
  shipments: 4,
  sso: 2,
  "state-machine": 3,
  streams: 3,
  subjects: 2,
  tags: 2,
  tasks: 10,
  tax: 2,
  teams: 3,
  "time-entries": 4,
  timeline: 2,
  trash: 3,
  usage: 9,
  "vercel-marketplace": 3,
  versions: 2,
  "webhook-inbox": 11,
  webhooks: 8,
  "workflow-editor": 4,
  "workflow-sdk": 10,
  workflows: 4,
};

/** The lowest installed version of `block` that `upgrade` upgrades from. */
export function upgradeFloor(block: string): number {
  return UPGRADE_FLOOR_VERSIONS[block] ?? 1;
}

/** An installed module instance below its floor. */
export interface BelowUpgradeFloor {
  /** The instance. */
  readonly module: string;
  readonly version: number;
  /** The module's version in `UPGRADE_FLOOR_RELEASE`. */
  readonly floor: number;
}

/**
 * Installed modules older than `UPGRADE_FLOOR_RELEASE`, which this release has
 * no upgrade steps for. `code` is stable, so a caller can branch on it instead
 * of the message.
 */
export class UpgradeFloorError extends TypeError {
  readonly code: "below_upgrade_floor";
  readonly modules: readonly BelowUpgradeFloor[];

  constructor(modules: readonly BelowUpgradeFloor[]) {
    super(upgradeFloorMessage(modules));
    this.name = "UpgradeFloorError";
    this.code = "below_upgrade_floor";
    this.modules = modules;
  }
}

/** The error text for modules below their floor. */
function upgradeFloorMessage(modules: readonly BelowUpgradeFloor[]): string {
  const listed = modules
    .map(
      (entry) =>
        `${entry.module} is at version ${String(entry.version)}, below version ${String(entry.floor)} of better-supabase ${FLOOR}`,
    )
    .join("\n");

  return `${listed}\nUpgrades start at better-supabase ${FLOOR}. Upgrade to ${FLOOR} first with that release's CLI (\`npx better-supabase@${FLOOR} upgrade\`) and apply its migrations, then run \`better-supabase upgrade\` with this release.`;
}
