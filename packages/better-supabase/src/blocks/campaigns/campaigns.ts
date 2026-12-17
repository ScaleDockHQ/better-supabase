import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { SuppressInput } from "../notifications/api-types.ts";
import type { UnsubscribeScope } from "../notifications/unsubscribe.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type { CampaignChannel, CampaignStatus } from "./events.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { mailHeaders } from "../notifications/delivery.ts";
import { unsubscribeTarget } from "../notifications/unsubscribe.ts";
import {
  applyTemporal,
  blockCall,
  instantArg,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { renderMergeFields } from "../templates/merge-fields.ts";
import { campaignListSurface } from "./lists.ts";

export type { CampaignChannel, CampaignStatus } from "./events.ts";

/** A message to a segment of records on one channel. */
export interface Campaign {
  readonly id: string;
  readonly organizationId: string;
  /** Unique per organization, such as `spring-sale`. */
  readonly key: string;
  readonly name: string;
  readonly channel: CampaignChannel;
  readonly status: CampaignStatus;
  readonly segmentId: string | undefined;
  /** The audience's subject type, set from the segment when it launches. */
  readonly subjectType: string | undefined;
  readonly subjectLine: string | undefined;
  /** `{{name}}` merge fields; an email also gets `{{unsubscribeUrl}}`. */
  readonly bodyText: string;
  readonly bodyHtml: string | undefined;
  readonly templateId: string | undefined;
  /** The consent purpose a record needs in force, or undefined for none. */
  readonly consentPurpose: string | undefined;
  readonly throttlePerMinute: number;
  readonly scheduledAt: Temporal.Instant | undefined;
  readonly launchedAt: Temporal.Instant | undefined;
  readonly completedAt: Temporal.Instant | undefined;
  readonly recipientCount: number;
  readonly createdBy: string | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** What `upsert` takes. Leave `id` out to create a draft. */
export interface CampaignInput {
  readonly id?: string;
  readonly key?: string;
  readonly name?: string;
  readonly channel?: CampaignChannel;
  readonly segmentId?: string | null;
  readonly subjectLine?: string | null;
  readonly bodyText?: string;
  readonly bodyHtml?: string | null;
  readonly templateId?: string | null;
  readonly consentPurpose?: string | null;
  /** 1 to 10000. Default 60. */
  readonly throttlePerMinute?: number;
  readonly scheduledAt?: Temporal.Instant | null;
}

export type CampaignRecipientStatus =
  | "queued"
  | "sending"
  | "sent"
  | "failed"
  | "skipped"
  | "bounced"
  | "complained"
  | "unsubscribed";

/** One record a campaign goes to. */
export interface CampaignRecipient {
  readonly id: string;
  readonly campaignId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  readonly address: string | undefined;
  readonly status: CampaignRecipientStatus;
  /**
   * Why it was skipped, bounced or complained: `no_address`, `suppressed`,
   * `no_consent`, `cancelled`.
   */
  readonly reason: string | undefined;
  readonly provider: string | undefined;
  readonly providerMessageId: string | undefined;
  readonly error: string | undefined;
  readonly sentAt: Temporal.Instant | undefined;
  readonly openedAt: Temporal.Instant | undefined;
  readonly clickedAt: Temporal.Instant | undefined;
  readonly repliedAt: Temporal.Instant | undefined;
}

export type CampaignSuppressionReason =
  | "unsubscribed"
  | "bounce"
  | "complaint"
  | "manual";

/** An address held back from campaigns on a channel, or on every channel. */
export interface CampaignSuppression {
  readonly id: string;
  readonly organizationId: string;
  /** `*` holds the address back on every channel. */
  readonly channel: CampaignChannel | "*";
  readonly address: string;
  readonly reason: CampaignSuppressionReason;
  readonly source: string | undefined;
  readonly campaignId: string | undefined;
  readonly createdAt: Temporal.Instant;
}

export interface CampaignStats {
  readonly campaignId: string;
  readonly status: CampaignStatus;
  readonly recipients: number;
  readonly byStatus: Readonly<Partial<Record<CampaignRecipientStatus, number>>>;
  readonly opened: number;
  readonly clicked: number;
  readonly replied: number;
  readonly conversions: number;
  /** The attributed value per currency, in minor units. */
  readonly conversionValue: Readonly<Record<string, number>>;
}

/** A conversion credited to a campaign. */
export interface CampaignConversion {
  readonly id: string;
  readonly campaignId: string;
  readonly recipientId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  readonly reference: string | undefined;
  readonly value: number | undefined;
  readonly currency: string | undefined;
  readonly occurredAt: Temporal.Instant;
}

export type CampaignFeedbackKind =
  | "bounce"
  | "complaint"
  | "unsubscribe"
  | "open"
  | "click"
  | "reply";

/** One message a sender delivers. */
export interface CampaignMessage {
  /** The recipient's id; empty for a test message. */
  readonly recipientId: string;
  readonly campaignId: string;
  readonly campaignKey: string;
  readonly organizationId: string;
  readonly channel: CampaignChannel;
  /** The email address or phone number. */
  readonly to: string;
  /** The rendered subject, for email. */
  readonly subject: string | undefined;
  readonly text: string;
  readonly html: string | undefined;
  /**
   * `List-Unsubscribe` and `List-Unsubscribe-Post`, for email. A test message
   * has none.
   */
  readonly headers: Readonly<Record<string, string>>;
  /**
   * A test from `testSend`: its subject starts with `[Test]`, it has no
   * recipient and no unsubscribe token, and feedback on it changes nothing.
   */
  readonly test?: boolean;
}

/** What a sender reports for a delivered message. */
export interface CampaignDelivery {
  /** The provider's name, such as `resend` or `twilio`. */
  readonly provider: string;
  /** The provider's id for the message, which its webhooks refer to. */
  readonly messageId: string;
}

/**
 * Delivers campaign messages: your email service, SMS gateway or WhatsApp
 * provider. A throw marks the recipient failed.
 */
export interface CampaignSender {
  send(message: CampaignMessage): Promise<CampaignDelivery>;
}

/** What `dispatch` did. */
export interface CampaignDispatchReport {
  readonly claimed: number;
  readonly sent: number;
  readonly failed: number;
}

/** Why a record of the audience would be held back. */
export type CampaignHeldBackReason = "no_address" | "suppressed" | "no_consent";

/** One record of a previewed audience. */
export interface CampaignAudienceMember {
  readonly subjectType: string;
  readonly subjectId: string;
  readonly address: string | undefined;
  /** Why it would be held back; undefined when it would be sent. */
  readonly reason: CampaignHeldBackReason | undefined;
}

/** The audience a launch would build now, as `previewAudience` returns it. */
export interface CampaignAudiencePreview {
  readonly campaignId: string;
  readonly segmentId: string | undefined;
  readonly subjectType: string | undefined;
  readonly channel: CampaignChannel;
  /** The records the segment holds. */
  readonly total: number;
  /**
   * The records that would be sent: an address, not suppressed, consent in
   * force. Pass it to `launch` as `confirmedCount`.
   */
  readonly reachable: number;
  /** The records that would be held back, by reason. */
  readonly heldBack: Readonly<Partial<Record<CampaignHeldBackReason, number>>>;
  /** A few records, the reachable ones first. */
  readonly sample: readonly CampaignAudienceMember[];
}

/** What `testSend` did, one result per address. */
export interface CampaignTestReport {
  readonly sent: number;
  readonly failed: number;
  readonly results: readonly {
    readonly to: string;
    /** The sender's report when it went out. */
    readonly delivery?: CampaignDelivery;
    /** Why it did not. */
    readonly error?: string;
  }[];
}

/** A launch approval request, as `requestLaunchApproval` files it. */
export interface CampaignLaunchApproval {
  /** The approvals block's request id. */
  readonly id: string;
  readonly status: string;
}

export interface CampaignUnsubscribeOptions {
  /** The public `https:` route that runs `createUnsubscribeHandler`. */
  readonly url: string;
  /** The secret that route opens the tokens with. */
  readonly secret: string;
  /** A `mailto:` address next to the one-click URL. */
  readonly mailto?: string;
}

export interface Campaigns {
  /** Creates or changes a draft campaign. Needs `campaigns.write`. */
  upsert(input: {
    organizationId: string;
    campaign: CampaignInput;
    /** Makes a retry return the first result (`idempotency` option). */
    idempotencyKey?: string | undefined;
  }): AsyncResult<Campaign>;
  /** One campaign by id, or a `not_found` error. */
  get(campaignId: string): AsyncResult<Campaign>;
  /** One keyset page of the organization's campaigns, newest first. */
  page(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<Campaign>>;
  /**
   * The values of each facet (`status`, `channel`) and how many campaigns hold
   * each.
   */
  facets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many campaigns match the page's filters. */
  count(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
  /**
   * The audience a launch would build now, without writing anything: the
   * records of the segment, how many would be sent and why the others would be
   * held back, and a sample. `refresh` re-evaluates the segment first, as a
   * launch does, and needs `campaigns.send`. Needs `campaigns.read`.
   */
  previewAudience(input: {
    readonly campaignId: string;
    /** How many records the sample holds, 0 to 20. Default 5. */
    readonly sample?: number;
    readonly refresh?: boolean;
  }): AsyncResult<CampaignAudiencePreview>;
  /**
   * Sends the campaign's message to a few addresses, or to the caller's own
   * address on the channel, marked as a test. It writes no recipient, so stats,
   * feedback and suppressions never see it. A campaign takes 20 test messages
   * an hour and an organization 100 (`rate_limited`). Needs `campaigns.write`
   * and the `sender` option.
   */
  testSend(input: {
    readonly campaignId: string;
    /** At most 5 addresses; default the caller's email address or phone. */
    readonly to?: readonly string[];
    /** The merge values to render the message with. */
    readonly variables?: Readonly<Record<string, unknown>>;
  }): AsyncResult<CampaignTestReport>;
  /**
   * Refreshes the segment, turns its records into recipients and starts the
   * send now, or at `at`. With `confirmedCount` (the preview's `reachable` the
   * sender confirmed), a launch that would send to more records fails with a
   * `conflict` (`CAMPAIGN_AUDIENCE_CHANGED`) and writes nothing. With the
   * `launchApproval` option, it needs an approved request
   * (`CAMPAIGN_APPROVAL_REQUIRED` or `CAMPAIGN_APPROVAL_PENDING` otherwise).
   * Needs `campaigns.send`.
   */
  launch(input: {
    readonly campaignId: string;
    readonly at?: Temporal.Instant;
    readonly confirmedCount?: number;
  }): AsyncResult<Campaign>;
  /**
   * Files a request with the approvals block to launch a draft, when the
   * `launchApproval` option is on. The request carries the reachable audience,
   * `confirmedCount` and a hash of the message, so an approval no longer counts
   * once the campaign changes. Needs `campaigns.send`.
   */
  requestLaunchApproval(input: {
    readonly campaignId: string;
    readonly confirmedCount?: number;
    readonly reason?: string;
  }): AsyncResult<CampaignLaunchApproval>;
  /**
   * Stops a campaign; its queued recipients are skipped. Needs
   * `campaigns.send`.
   */
  cancel(campaignId: string): AsyncResult<Campaign>;
  /** Counts by status, opens, clicks, replies and attributed conversions. */
  stats(campaignId: string): AsyncResult<CampaignStats>;
  /** A page of recipients by id; `after` is the last page's last id. */
  recipients(input: {
    readonly campaignId: string;
    readonly status?: CampaignRecipientStatus;
    readonly after?: string;
    readonly limit?: number;
  }): AsyncResult<CampaignRecipient[]>;
  /** Holds an address back. Needs `campaigns.manage`. */
  addSuppression(input: {
    readonly organizationId: string;
    readonly address: string;
    readonly channel?: CampaignChannel | "*";
    readonly reason?: CampaignSuppressionReason;
    readonly source?: string;
  }): AsyncResult<CampaignSuppression>;
  /** Lifts a suppression. False when there was none. Needs `campaigns.manage`. */
  removeSuppression(suppressionId: string): AsyncResult<boolean>;
  /** A page of suppressions, newest first; `after` is the last page's last id. */
  suppressions(input: {
    readonly organizationId: string;
    readonly channel?: CampaignChannel | "*";
    readonly address?: string;
    readonly after?: string;
    readonly limit?: number;
  }): AsyncResult<CampaignSuppression[]>;
  /**
   * Credits a conversion to the last campaign that reached the record within
   * `windowDays` (default 30). `reference` makes a retry a no-op. Undefined
   * when no campaign reached the record.
   */
  recordConversion(input: {
    readonly organizationId: string;
    readonly subject: { readonly type: string; readonly id: string };
    readonly reference?: string;
    /** In minor units, with `currency`. */
    readonly value?: number;
    readonly currency?: string;
    readonly campaignKey?: string;
    readonly windowDays?: number;
    readonly detail?: Readonly<Record<string, unknown>>;
  }): AsyncResult<CampaignConversion | undefined>;
  /**
   * Applies a provider's feedback on a message it delivered. A bounce or an
   * unsubscribe suppresses the address on the campaign's channel and a
   * complaint on every channel. Service role. Undefined when no recipient has
   * the message.
   */
  recordFeedback(input: {
    readonly provider: string;
    readonly messageId: string;
    readonly kind: CampaignFeedbackKind;
    readonly detail?: Readonly<Record<string, unknown>>;
  }): AsyncResult<CampaignRecipient | undefined>;
  /**
   * The `SuppressionWriter` `resendWebhook` writes through: a Resend bounce or
   * complaint is applied to the campaign recipient whose message id is
   * `detail.emailId`. False when there is none.
   */
  suppress(input: SuppressInput): AsyncResult<boolean>;
  /**
   * The `apply` of `createUnsubscribeHandler`: suppresses the scope's address
   * on its channel for the scope's organization. Service role.
   */
  unsubscribe(scope: UnsubscribeScope): AsyncResult<boolean>;
  /**
   * Claims the next recipients within each campaign's throttle, skipping the
   * suppressed and the ones without consent, and hands them to `sender`. Run it
   * every minute; the manifest declares the schedule. Service role.
   */
  dispatch(options?: {
    readonly campaignId?: string;
    /** At most this many recipients per campaign per run. Default 50. */
    readonly limit?: number;
  }): AsyncResult<CampaignDispatchReport>;
}

export interface CampaignsOptions extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /** Delivers messages for `dispatch`. */
  readonly sender?: CampaignSender;
  /**
   * Every email carries `List-Unsubscribe` and `List-Unsubscribe-Post` and a
   * `{{unsubscribeUrl}}` merge field. Without it an email recipient fails with
   * `CAMPAIGN_NO_UNSUBSCRIBE` instead of going out.
   */
  readonly unsubscribe?: CampaignUnsubscribeOptions;
  /** Claims `upsert({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
  readonly hooks?: NoInfer<BlockHooks<Campaigns>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

const CHANNELS: ReadonlySet<string> = new Set(["email", "sms", "whatsapp"]);

function channelOf(value: unknown): CampaignChannel {
  const text = textOf(value);

  if (!CHANNELS.has(text)) {
    throw new TypeError(`unknown campaign channel "${text}"`);
  }

  // SAFETY: checked against CHANNELS above.
  return text as CampaignChannel;
}

function campaignOf(value: unknown): Campaign {
  const row = recordOf(value, "campaign");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    key: textOf(row["key"]),
    name: textOf(row["name"]),
    channel: channelOf(row["channel"]),
    // SAFETY: the SQL check constraint keeps status to CampaignStatus.
    status: textOf(row["status"]) as CampaignStatus,
    segmentId: optionalText(row["segmentId"]),
    subjectType: optionalText(row["subjectType"]),
    subjectLine: optionalText(row["subjectLine"]),
    bodyText: textOf(row["bodyText"]),
    bodyHtml: optionalText(row["bodyHtml"]),
    templateId: optionalText(row["templateId"]),
    consentPurpose: optionalText(row["consentPurpose"]),
    throttlePerMinute: Number(row["throttlePerMinute"]),
    scheduledAt: optionalInstant(row["scheduledAt"]),
    launchedAt: optionalInstant(row["launchedAt"]),
    completedAt: optionalInstant(row["completedAt"]),
    recipientCount: Number(row["recipientCount"]),
    createdBy: optionalText(row["createdBy"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

function recipientOf(value: unknown): CampaignRecipient {
  const row = recordOf(value, "campaign recipient");

  return {
    id: textOf(row["id"]),
    campaignId: textOf(row["campaignId"]),
    subjectType: textOf(row["subjectType"]),
    subjectId: textOf(row["subjectId"]),
    address: optionalText(row["address"]),
    // SAFETY: the SQL check constraint keeps status to CampaignRecipientStatus.
    status: textOf(row["status"]) as CampaignRecipientStatus,
    reason: optionalText(row["reason"]),
    provider: optionalText(row["provider"]),
    providerMessageId: optionalText(row["providerMessageId"]),
    error: optionalText(row["error"]),
    sentAt: optionalInstant(row["sentAt"]),
    openedAt: optionalInstant(row["openedAt"]),
    clickedAt: optionalInstant(row["clickedAt"]),
    repliedAt: optionalInstant(row["repliedAt"]),
  };
}

function suppressionOf(value: unknown): CampaignSuppression {
  const row = recordOf(value, "campaign suppression");
  const channel = textOf(row["channel"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    channel: channel === "*" ? "*" : channelOf(channel),
    address: textOf(row["address"]),
    // SAFETY: the SQL check constraint keeps reason to CampaignSuppressionReason.
    reason: textOf(row["reason"]) as CampaignSuppressionReason,
    source: optionalText(row["source"]),
    campaignId: optionalText(row["campaignId"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
  };
}

function statsOf(value: unknown): CampaignStats {
  const row = recordOf(value, "campaign stats");

  const counts = (key: string): Record<string, number> =>
    Object.fromEntries(
      Object.entries(recordOf(row[key], key)).map(([name, count]) => [
        name,
        Number(count),
      ]),
    );

  return {
    campaignId: textOf(row["campaignId"]),
    // SAFETY: the SQL check constraint keeps status to CampaignStatus.
    status: textOf(row["status"]) as CampaignStatus,
    recipients: Number(row["recipients"]),
    byStatus: counts("byStatus"),
    opened: Number(row["opened"]),
    clicked: Number(row["clicked"]),
    replied: Number(row["replied"]),
    conversions: Number(row["conversions"]),
    conversionValue: counts("conversionValue"),
  };
}

const HELD_BACK: ReadonlySet<string> = new Set([
  "no_address",
  "suppressed",
  "no_consent",
]);

function heldBackOf(value: unknown): CampaignHeldBackReason | undefined {
  const text = optionalText(value);

  if (text === undefined) {
    return undefined;
  }

  if (!HELD_BACK.has(text)) {
    throw new TypeError(`unknown held-back reason "${text}"`);
  }

  // SAFETY: checked against HELD_BACK above.
  return text as CampaignHeldBackReason;
}

function previewOf(value: unknown): CampaignAudiencePreview {
  const row = recordOf(value, "campaign audience preview");

  return {
    campaignId: textOf(row["campaignId"]),
    segmentId: optionalText(row["segmentId"]),
    subjectType: optionalText(row["subjectType"]),
    channel: channelOf(row["channel"]),
    total: Number(row["total"]),
    reachable: Number(row["reachable"]),
    heldBack: Object.fromEntries(
      Object.entries(recordOf(row["heldBack"], "heldBack")).map(
        ([reason, count]) => [reason, Number(count)],
      ),
    ),
    sample: recordsOf(row["sample"], "sample").map((member) => ({
      subjectType: textOf(member["subjectType"]),
      subjectId: textOf(member["subjectId"]),
      address: optionalText(member["address"]),
      reason: heldBackOf(member["reason"]),
    })),
  };
}

function conversionOf(value: unknown): CampaignConversion | undefined {
  if (value === null || value === undefined) {
    return undefined;
  }

  const row = recordOf(value, "campaign conversion");

  return {
    id: textOf(row["id"]),
    campaignId: textOf(row["campaignId"]),
    recipientId: textOf(row["recipientId"]),
    subjectType: textOf(row["subjectType"]),
    subjectId: textOf(row["subjectId"]),
    reference: optionalText(row["reference"]),
    value: row["value"] === null ? undefined : Number(row["value"]),
    currency: optionalText(row["currency"]),
    occurredAt: requiredInstant(row["occurredAt"], "occurredAt"),
  };
}

/**
 * The claimed recipient with its campaign's message, as `claim_campaign_batch`
 * returns it.
 */
interface Claim {
  readonly recipient: CampaignRecipient;
  readonly organizationId: string;
  readonly campaignKey: string;
  readonly channel: CampaignChannel;
  readonly subjectLine: string | undefined;
  readonly bodyText: string;
  readonly bodyHtml: string | undefined;
  readonly variables: Readonly<Record<string, unknown>>;
  /** A test send's message, from `claim_campaign_test_send`. */
  readonly test?: boolean;
}

/** The subject prefix of a test message. */
const TEST_PREFIX = "[Test] ";

/** The claims of a test send, one per address. */
function testClaimsOf(
  value: unknown,
  variables: Readonly<Record<string, unknown>>,
): Claim[] {
  const row = recordOf(value, "campaign test send");
  const campaignId = textOf(row["campaignId"]);
  const addresses = Array.isArray(row["addresses"]) ? row["addresses"] : [];

  return addresses.map((address) => ({
    recipient: {
      id: "",
      campaignId,
      subjectType: "",
      subjectId: "",
      address: textOf(address),
      status: "sending",
      reason: undefined,
      provider: undefined,
      providerMessageId: undefined,
      error: undefined,
      sentAt: undefined,
      openedAt: undefined,
      clickedAt: undefined,
      repliedAt: undefined,
    },
    organizationId: textOf(row["organizationId"]),
    campaignKey: textOf(row["campaignKey"]),
    channel: channelOf(row["channel"]),
    subjectLine: optionalText(row["subjectLine"]),
    bodyText: textOf(row["bodyText"]),
    bodyHtml: optionalText(row["bodyHtml"]),
    variables,
    test: true,
  }));
}

function claimOf(value: unknown): Claim {
  const row = recordOf(value, "campaign claim");

  return {
    recipient: recipientOf(row),
    organizationId: textOf(row["organizationId"]),
    campaignKey: textOf(row["campaignKey"]),
    channel: channelOf(row["channel"]),
    subjectLine: optionalText(row["subjectLine"]),
    bodyText: textOf(row["bodyText"]),
    bodyHtml: optionalText(row["bodyHtml"]),
    variables: recordOf(row["variables"], "variables"),
  };
}

const errorText = (error: unknown): string =>
  error instanceof Error ? error.message : String(error);

/** The text of a feedback kind a Resend `SuppressInput` reason maps to. */
const FEEDBACK_OF_REASON: Readonly<
  Record<string, CampaignFeedbackKind | undefined>
> = { bounce: "bounce", complaint: "complaint", unsubscribed: "unsubscribe" };

const CAMPAIGN_LIST = "campaign:";

export function createCampaigns(options: CampaignsOptions): Campaigns {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const campaigns = entityList<Campaign, RequiredTenantOption>({
    entity: "campaign",
    surface: campaignListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_campaigns",
    rowOf: (row) => campaignOf(row),
  });

  /**
   * Renders one claimed recipient into a message, or says why it can't go out.
   * A test has no unsubscribe token: its link is the bare unsubscribe URL.
   */
  const messageOf = async (claim: Claim): Promise<Result<CampaignMessage>> => {
    const { recipient } = claim;
    const to = recipient.address ?? "";
    let headers: Record<string, string> = {};
    let unsubscribeUrl = claim.test ? (options.unsubscribe?.url ?? "") : "";

    if (claim.channel === "email" && !claim.test) {
      if (options.unsubscribe === undefined) {
        return err(
          dbError(
            "unsupported",
            "email campaigns need createCampaigns({ unsubscribe }) for their unsubscribe headers",
            { hint: "CAMPAIGN_NO_UNSUBSCRIBE" },
          ),
        );
      }

      const target = await unsubscribeTarget({
        url: options.unsubscribe.url,
        secret: options.unsubscribe.secret,
        ...(options.unsubscribe.mailto === undefined
          ? {}
          : { mailto: options.unsubscribe.mailto }),
        scope: {
          address: to,
          channel: "email",
          tenant: claim.organizationId,
          list: `${CAMPAIGN_LIST}${recipient.campaignId}`,
        },
      });

      headers = mailHeaders("notification", target);
      unsubscribeUrl = target.url ?? "";
    }

    const values = { ...claim.variables, unsubscribeUrl };

    const subject =
      claim.subjectLine === undefined
        ? undefined
        : renderMergeFields(claim.subjectLine, values, { escape: "text" });

    return ok({
      recipientId: recipient.id,
      campaignId: recipient.campaignId,
      campaignKey: claim.campaignKey,
      organizationId: claim.organizationId,
      channel: claim.channel,
      to,
      subject:
        claim.test && subject !== undefined
          ? `${TEST_PREFIX}${subject}`
          : subject,
      text: renderMergeFields(claim.bodyText, values, { escape: "text" }),
      html:
        claim.bodyHtml === undefined
          ? undefined
          : renderMergeFields(claim.bodyHtml, values),
      headers,
      ...(claim.test ? { test: true } : {}),
    });
  };

  const client: Campaigns = {
    upsert: ({ organizationId, campaign, idempotencyKey }) => {
      const sent = {
        tenant: organizationId,
        campaign: {
          ...campaign,
          ...(campaign.scheduledAt === undefined
            ? {}
            : { scheduledAt: instantArg(campaign.scheduledAt) ?? null }),
        },
      };

      return idempotentCall({
        claims: options.idempotency,
        key: idempotencyKey,
        scope: organizationId,
        name: "upsert_campaign",
        args: sent,
        run: () => call("upsert_campaign", sent, (value) => value),
        decode: campaignOf,
      });
    },
    get: (campaignId) =>
      call("get_campaign", { campaign: campaignId }, (value) =>
        value === null || value === undefined ? undefined : campaignOf(value),
      ).andThen((row) => foundOrNotFound("campaign", row, campaignId)),
    page: campaigns.page,
    facets: campaigns.facets,
    count: campaigns.count,
    previewAudience: (input) =>
      call(
        "preview_campaign_audience",
        {
          campaign: input.campaignId,
          sample_size: input.sample ?? null,
          refresh: input.refresh ?? false,
        },
        previewOf,
      ),
    testSend: (input) =>
      AsyncResult.from(async () => {
        const { sender } = options;

        if (sender === undefined) {
          return err(
            dbError(
              "unsupported",
              "testSend needs createCampaigns({ sender })",
              { hint: "CAMPAIGN_NO_SENDER" },
            ),
          );
        }

        const claimed = await call(
          "claim_campaign_test_send",
          {
            campaign: input.campaignId,
            addresses: input.to === undefined ? null : [...input.to],
          },
          (value) => testClaimsOf(value, input.variables ?? {}),
        );

        if (!claimed.ok) {
          return claimed;
        }

        const results: CampaignTestReport["results"][number][] = [];

        for (const claim of claimed.data) {
          const to = claim.recipient.address ?? "";

          try {
            const message = await messageOf(claim);

            if (message.ok) {
              results.push({ to, delivery: await sender.send(message.data) });
            } else {
              results.push({
                to,
                error: message.error.hint ?? message.error.message,
              });
            }
          } catch (error) {
            results.push({ to, error: errorText(error) });
          }
        }

        const sent = results.filter((result) => result.delivery).length;

        return ok({ sent, failed: results.length - sent, results });
      }),
    launch: ({ campaignId, at, confirmedCount }) =>
      call(
        "launch_campaign",
        {
          campaign: campaignId,
          at: instantArg(at) ?? null,
          confirmed_count: confirmedCount ?? null,
        },
        campaignOf,
      ),
    requestLaunchApproval: (input) =>
      call(
        "request_campaign_launch_approval",
        {
          campaign: input.campaignId,
          confirmed_count: input.confirmedCount ?? null,
          reason: input.reason ?? null,
        },
        (value) => {
          const row = recordOf(value, "campaign launch approval");

          return { id: textOf(row["id"]), status: textOf(row["status"]) };
        },
      ),
    cancel: (campaignId) =>
      call("cancel_campaign", { campaign: campaignId }, campaignOf),
    stats: (campaignId) =>
      call("campaign_stats", { campaign: campaignId }, statsOf),
    recipients: (input) =>
      call(
        "list_campaign_recipients",
        {
          campaign: input.campaignId,
          status: input.status ?? null,
          max_count: input.limit ?? null,
          after: input.after ?? null,
        },
        (value) =>
          recordsOf(value, "list_campaign_recipients").map(recipientOf),
      ),
    addSuppression: (input) =>
      call(
        "add_campaign_suppression",
        {
          tenant: input.organizationId,
          address: input.address,
          channel: input.channel ?? "*",
          reason: input.reason ?? "manual",
          source: input.source ?? null,
        },
        suppressionOf,
      ),
    removeSuppression: (suppressionId) =>
      call(
        "remove_campaign_suppression",
        { suppression: suppressionId },
        (value) => value === true,
      ),
    suppressions: (input) =>
      call(
        "list_campaign_suppressions",
        {
          tenant: input.organizationId,
          channel: input.channel ?? null,
          address: input.address ?? null,
          max_count: input.limit ?? null,
          after: input.after ?? null,
        },
        (value) =>
          recordsOf(value, "list_campaign_suppressions").map(suppressionOf),
      ),
    recordConversion: (input) =>
      call(
        "record_campaign_conversion",
        {
          tenant: input.organizationId,
          subject_type: input.subject.type,
          subject_id: input.subject.id,
          reference: input.reference ?? null,
          value: input.value ?? null,
          currency: input.currency ?? null,
          campaign_key: input.campaignKey ?? null,
          window_days: input.windowDays ?? null,
          detail: input.detail ?? {},
        },
        conversionOf,
      ),
    recordFeedback: (input) =>
      call(
        "record_campaign_feedback",
        {
          provider: input.provider,
          message_id: input.messageId,
          kind: input.kind,
          detail: input.detail ?? {},
        },
        (value) =>
          value === null || value === undefined
            ? undefined
            : recipientOf(value),
      ),
    suppress: (input) => {
      const emailId = input.detail?.["emailId"];
      const kind = FEEDBACK_OF_REASON[input.reason];

      if (typeof emailId !== "string" || kind === undefined) {
        return AsyncResult.ok(false);
      }

      return client
        .recordFeedback({
          provider: input.provider ?? "resend",
          messageId: emailId,
          kind,
          ...(input.detail === undefined ? {} : { detail: input.detail }),
        })
        .map((recipient) => recipient !== undefined);
    },
    unsubscribe: (scope) => {
      if (scope.tenant === undefined) {
        return AsyncResult.err(
          dbError(
            "invalid_request",
            "a campaign unsubscribe needs the organization in its scope",
            { hint: "CAMPAIGN_UNSUBSCRIBE_INVALID" },
          ),
        );
      }

      const list = scope.list ?? "";

      return call(
        "unsubscribe_campaign_address",
        {
          tenant: scope.tenant,
          address: scope.address,
          channel: scope.channel ?? "email",
          campaign: list.startsWith(CAMPAIGN_LIST)
            ? list.slice(CAMPAIGN_LIST.length)
            : null,
          source: "unsubscribe",
        },
        () => true,
      );
    },
    dispatch: (run = {}) =>
      AsyncResult.from(async () => {
        const { sender } = options;

        if (sender === undefined) {
          return err(
            dbError(
              "unsupported",
              "dispatch needs createCampaigns({ sender })",
              { hint: "CAMPAIGN_NO_SENDER" },
            ),
          );
        }

        const claimed = await call(
          "claim_campaign_batch",
          { campaign: run.campaignId ?? null, max_count: run.limit ?? null },
          (value) => recordsOf(value, "claim_campaign_batch").map(claimOf),
        );

        if (!claimed.ok) {
          return claimed;
        }

        let sent = 0;
        let failed = 0;

        for (const claim of claimed.data) {
          let delivery: CampaignDelivery | undefined;
          let failure: string | undefined;

          try {
            const message = await messageOf(claim);

            if (message.ok) {
              delivery = await sender.send(message.data);
            } else {
              failure = message.error.hint ?? message.error.message;
            }
          } catch (error) {
            failure = errorText(error);
          }

          const recorded = await call(
            "record_campaign_delivery",
            {
              recipient: claim.recipient.id,
              status: delivery === undefined ? "failed" : "sent",
              provider_message_id: delivery?.messageId ?? null,
              provider: delivery?.provider ?? null,
              error: failure ?? null,
            },
            () => true,
          );

          if (!recorded.ok) {
            return recorded;
          }

          if (delivery === undefined) {
            failed += 1;
          } else {
            sent += 1;
          }
        }

        return ok({ claimed: claimed.data.length, sent, failed });
      }),
  };

  return withBlockHooks(client, options.hooks, {
    block: "campaigns",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
