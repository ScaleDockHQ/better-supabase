import type { EntitySchema } from "../entity-schema.ts";
import type { CallInput, PhoneNumberInput } from "./telephony.ts";

import { entitySchema } from "../entity-schema.ts";

/** What `logCall` takes. The SQL checks the numbers and the status. */
export const callInputSchema: EntitySchema<CallInput> = entitySchema<CallInput>(
  {
    title: "CallInput",
    fields: {
      provider: {
        kind: "string",
        minLength: 1,
        maxLength: 100,
        optional: true,
      },
      providerCallId: {
        kind: "string",
        minLength: 1,
        maxLength: 200,
        optional: true,
      },
      direction: { kind: "enum", values: ["in", "out"] },
      status: {
        kind: "enum",
        values: [
          "ringing",
          "in_progress",
          "completed",
          "missed",
          "busy",
          "failed",
          "voicemail",
          "cancelled",
        ],
        optional: true,
      },
      from: { kind: "string", minLength: 1, maxLength: 40 },
      to: { kind: "string", minLength: 1, maxLength: 40 },
      startedAt: { kind: "instant", optional: true },
      answeredAt: { kind: "instant", optional: true },
      endedAt: { kind: "instant", optional: true },
      durationSeconds: { kind: "integer", minimum: 0, optional: true },
      recordingPath: { kind: "string", maxLength: 1000, optional: true },
      recordingConsent: { kind: "boolean", optional: true },
      transcript: { kind: "string", maxLength: 200_000, optional: true },
      summary: { kind: "string", maxLength: 10_000, optional: true },
      subjectType: { kind: "string", maxLength: 63, optional: true },
      subjectId: { kind: "string", maxLength: 200, optional: true },
    },
  },
);

/** What `upsertNumber` takes. */
export const phoneNumberInputSchema: EntitySchema<PhoneNumberInput> =
  entitySchema<PhoneNumberInput>({
    title: "PhoneNumberInput",
    fields: {
      id: { kind: "uuid", optional: true },
      e164: {
        kind: "string",
        minLength: 8,
        maxLength: 16,
        optional: true,
        description: "The number in E.164 form, such as +14155550100.",
      },
      label: { kind: "string", maxLength: 200, optional: true, nullable: true },
      provider: {
        kind: "string",
        minLength: 1,
        maxLength: 100,
        optional: true,
      },
      providerRef: {
        kind: "string",
        maxLength: 200,
        optional: true,
        nullable: true,
      },
      forwardTo: {
        kind: "string",
        minLength: 8,
        maxLength: 16,
        optional: true,
        nullable: true,
      },
      recordingMode: {
        kind: "enum",
        values: ["off", "consent", "always"],
        optional: true,
      },
      status: { kind: "enum", values: ["active", "disabled"], optional: true },
      expectedVersion: {
        kind: "instant",
        optional: true,
        description:
          "The number's `updatedAt` as you read it, with `id`; a newer number is a `STALE_WRITE` conflict.",
      },
    },
  });
