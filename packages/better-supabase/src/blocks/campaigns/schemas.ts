import type { EntitySchema } from "../entity-schema.ts";
import type { CampaignInput } from "./campaigns.ts";

import { entitySchema } from "../entity-schema.ts";

/**
 * What `upsert` takes. The SQL checks the channel, the subject line and the
 * segment.
 */
export const campaignInputSchema: EntitySchema<CampaignInput> =
  entitySchema<CampaignInput>({
    title: "CampaignInput",
    fields: {
      id: { kind: "uuid", optional: true },
      key: { kind: "string", minLength: 1, maxLength: 63, optional: true },
      name: { kind: "string", minLength: 1, maxLength: 200, optional: true },
      channel: {
        kind: "enum",
        values: ["email", "sms", "whatsapp"],
        optional: true,
      },
      segmentId: { kind: "uuid", optional: true, nullable: true },
      subjectLine: {
        kind: "string",
        maxLength: 998,
        optional: true,
        nullable: true,
      },
      bodyText: {
        kind: "string",
        minLength: 1,
        maxLength: 100_000,
        optional: true,
      },
      bodyHtml: {
        kind: "string",
        maxLength: 500_000,
        optional: true,
        nullable: true,
      },
      templateId: { kind: "uuid", optional: true, nullable: true },
      consentPurpose: {
        kind: "string",
        maxLength: 63,
        optional: true,
        nullable: true,
      },
      throttlePerMinute: {
        kind: "integer",
        minimum: 1,
        maximum: 10_000,
        optional: true,
      },
      scheduledAt: { kind: "instant", optional: true, nullable: true },
    },
  });
