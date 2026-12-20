import type { EntitySchema } from "../entity-schema.ts";
import type { RecordRef } from "../shared.ts";
import type {
  Contract,
  ContractChanges,
  ContractInput,
  ObligationInput,
} from "./contracts.ts";

import { entitySchema, moneyField } from "../entity-schema.ts";

const CONTRACT_STATUSES = [
  "draft",
  "in_review",
  "out_for_signature",
  "active",
  "expired",
  "terminated",
] as const;

const recordRefSchema: EntitySchema<RecordRef> = entitySchema<RecordRef>({
  title: "RecordRef",
  fields: {
    type: { kind: "string", minLength: 1 },
    id: { kind: "string", minLength: 1 },
  },
});

const subject = {
  kind: "json",
  optional: true,
  description: "The counterparty, a registered subject: `{ type, id }`.",
} as const;

const fields = {
  kind: "json",
  optional: true,
  description: "The extra columns, keyed by database name.",
} as const;

/** What `create` takes. */
export const contractInputSchema: EntitySchema<ContractInput> =
  entitySchema<ContractInput>({
    title: "ContractInput",
    fields: {
      title: { kind: "string", minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 10_000 },
      counterparty: subject,
      ownerId: { kind: "uuid", optional: true },
      value: { ...moneyField, optional: true },
      startsOn: { kind: "plainDate", optional: true },
      endsOn: { kind: "plainDate", optional: true },
      autoRenew: { kind: "boolean", optional: true },
      renewalMonths: {
        kind: "integer",
        optional: true,
        minimum: 1,
        maximum: 120,
      },
      noticeDays: {
        kind: "integer",
        optional: true,
        minimum: 0,
        maximum: 3650,
      },
      fields,
    },
  });

/** What `update` takes: a key left out keeps its value. */
export const contractChangesSchema: EntitySchema<ContractChanges> =
  entitySchema<ContractChanges>({
    title: "ContractChanges",
    fields: {
      title: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 10_000 },
      counterparty: subject,
      ownerId: { kind: "uuid", optional: true },
      value: { ...moneyField, optional: true },
      startsOn: { kind: "plainDate", optional: true },
      endsOn: { kind: "plainDate", optional: true },
      autoRenew: { kind: "boolean", optional: true },
      renewalMonths: {
        kind: "integer",
        optional: true,
        minimum: 1,
        maximum: 120,
      },
      noticeDays: {
        kind: "integer",
        optional: true,
        minimum: 0,
        maximum: 3650,
      },
      fields,
    },
  });

/** What `saveObligation` takes. */
export const obligationInputSchema: EntitySchema<ObligationInput> =
  entitySchema<ObligationInput>({
    title: "ObligationInput",
    fields: {
      title: { kind: "string", minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 4000 },
      dueOn: { kind: "plainDate", optional: true },
      ownerId: { kind: "uuid", optional: true },
      obligationId: { kind: "uuid", optional: true },
    },
  });

/** What read and write endpoints return for a contract. */
export const contractOutputSchema: EntitySchema<Contract> =
  entitySchema<Contract>({
    title: "Contract",
    description: "Public contract payload.",
    fields: {
      id: { kind: "uuid" },
      organizationId: { kind: "uuid" },
      title: { kind: "string" },
      description: { kind: "string", optional: true },
      counterparty: {
        kind: "custom",
        schema: recordRefSchema,
        optional: true,
        description: "The counterparty, a registered subject: `{ type, id }`.",
      },
      ownerId: { kind: "uuid", optional: true },
      status: { kind: "enum", values: CONTRACT_STATUSES },
      value: { ...moneyField, optional: true },
      startsOn: { kind: "plainDate", optional: true },
      endsOn: { kind: "plainDate", optional: true },
      autoRenew: { kind: "boolean" },
      renewalMonths: { kind: "integer" },
      noticeDays: { kind: "integer" },
      noticeDeadline: { kind: "plainDate", optional: true },
      renewedCount: { kind: "integer" },
      signatureRequestId: { kind: "uuid", optional: true },
      signedAt: { kind: "instant", optional: true },
      terminatedAt: { kind: "instant", optional: true },
      terminationReason: { kind: "string", optional: true },
      createdBy: { kind: "uuid", optional: true },
      createdAt: { kind: "instant" },
      updatedAt: { kind: "instant" },
      fields: {
        kind: "json",
        description: "The extra columns, keyed by database name.",
      },
    },
  });
