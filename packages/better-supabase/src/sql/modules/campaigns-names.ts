import type { CampaignAddressColumns } from "../../blocks/campaigns/options.ts";
import type { BlockSqlContext } from "../context.ts";
import type { RegisteredSubject } from "../subject-registry.ts";

import { sqlIdent } from "../../core/template.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { moduleOperations } from "./permissions-model.ts";

const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;
const VARIABLE = /^[A-Za-z][A-Za-z0-9_]{0,62}$/;
const CHANNELS = ["email", "sms", "whatsapp"] as const;

/** The columns of one audience subject type, checked and quoted. */
export interface CampaignAudience {
  readonly subject: RegisteredSubject;
  /** The address column per channel, quoted. */
  readonly channels: Readonly<Record<string, string>>;
  /** Merge field name to its quoted column. */
  readonly variables: Readonly<Record<string, string>>;
}

export interface CampaignNames {
  readonly fn: (name: string) => string;
  readonly t: (table: string) => string;
  readonly c: (column: string) => string;
  readonly r: (column: string) => string;
  readonly s: (column: string) => string;
  readonly v: (column: string) => string;
  /** A column of the test sends table. */
  readonly x: (column: string) => string;
  readonly read: string;
  readonly write: string;
  readonly send: string;
  readonly manage: string;
  readonly audiences: readonly CampaignAudience[];
  readonly segments: BlockSqlContext;
  /**
   * The approvals module when `options.launchApproval` is on and approvals is
   * installed with its tables; launches then wait for an approved request.
   */
  readonly approvals: BlockSqlContext | undefined;
}

function column(where: string, value: unknown): string {
  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return sqlIdent(value);
}

function audienceOf(
  type: string,
  value: unknown,
  subjects: readonly RegisteredSubject[],
): CampaignAudience {
  const where = `blocks.campaigns.options.addresses.${type}`;
  const subject = subjects.find((candidate) => candidate.type === type);

  if (subject?.tenant === undefined) {
    throw new TypeError(
      `${where}: the subject type must be in config.recordTypes with a tenant column`,
    );
  }

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${where} must be an object`);
  }

  // SAFETY: an object checked above; each field is checked as it is read.
  const columns = value as CampaignAddressColumns;
  const channels: Record<string, string> = {};

  for (const channel of CHANNELS) {
    const name = columns[channel];

    if (name !== undefined) {
      channels[channel] = column(`${where}.${channel}`, name);
    }
  }

  if (Object.keys(channels).length === 0) {
    throw new TypeError(`${where} needs at least one of email, sms, whatsapp`);
  }

  const variables: Record<string, string> = {};

  for (const [name, name_] of Object.entries(columns.variables ?? {})) {
    if (!VARIABLE.test(name)) {
      throw new TypeError(`${where}.variables: "${name}" is not a field name`);
    }

    variables[name] = column(`${where}.variables.${name}`, name_);
  }

  return { subject, channels, variables };
}

/** The action of a campaign's launch approval request. */
export const CAMPAIGN_LAUNCH_ACTION = "launch";

/**
 * The approvals module a launch waits on: only with `options.launchApproval`
 * and the approvals block installed with its own tables. Without either a
 * launch needs no approval.
 */
export function launchApprovals(
  ctx: BlockSqlContext,
): BlockSqlContext | undefined {
  if (!ctx.flag("launchApproval", false) || !ctx.installed("approvals")) {
    return undefined;
  }

  const approvals = ctx.of("approvals");

  return approvals.mode === "custom" ? undefined : approvals;
}

/** The names, permissions and audiences campaign SQL is built from. */
export function campaignNames(ctx: BlockSqlContext): CampaignNames {
  const keys = moduleOperations("campaigns");
  const option = ctx.option("addresses");

  if (
    option !== undefined &&
    (typeof option !== "object" || option === null || Array.isArray(option))
  ) {
    throw new TypeError("blocks.campaigns.options.addresses must be an object");
  }

  const subjects = registeredSubjects(ctx.subjects, ctx.naming);

  return {
    fn: (name) => ctx.fn(name),
    t: (table) => ctx.table(table),
    c: (name) => ctx.col("campaigns", name),
    r: (name) => ctx.col("recipients", name),
    s: (name) => ctx.col("suppressions", name),
    v: (name) => ctx.col("conversions", name),
    x: (name) => ctx.col("testSends", name),
    read: ctx.permission("read", keys.read),
    write: ctx.permission("write", keys.write),
    send: ctx.permission("send", keys.send),
    manage: ctx.permission("manage", keys.manage),
    audiences: Object.entries(option ?? {}).map(([type, value]) =>
      audienceOf(type, value, subjects),
    ),
    segments: ctx.of("segments"),
    approvals: launchApprovals(ctx),
  };
}
