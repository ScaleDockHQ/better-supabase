import type { EntitySchema } from "../entity-schema.ts";
import type {
  Incident,
  IncidentChanges,
  IncidentImpact,
  IncidentInput,
  IncidentUpdate,
  Postmortem,
  PostmortemAction,
  PostmortemInput,
  StatusComponentInput,
  StatusPageInput,
} from "./incidents.ts";

import { entitySchema } from "../entity-schema.ts";

const SEVERITIES = ["sev1", "sev2", "sev3", "sev4"] as const;

const INCIDENT_STATUSES = [
  "investigating",
  "identified",
  "monitoring",
  "resolved",
] as const;

const COMPONENT_IMPACTS = [
  "maintenance",
  "degraded",
  "partial_outage",
  "major_outage",
] as const;

const POSTMORTEM_STATUSES = ["draft", "published"] as const;

/** Public response payload of an incident (collection item or detail read). */
export interface IncidentOutput<
  F extends object = Record<never, never>,
> extends Incident<F> {
  readonly updates?: readonly IncidentUpdate[];
  readonly postmortem?: Postmortem;
}

const incidentImpactSchema: EntitySchema<IncidentImpact> =
  entitySchema<IncidentImpact>({
    title: "IncidentImpact",
    fields: {
      componentId: { kind: "uuid" },
      name: { kind: "string" },
      impact: { kind: "enum", values: COMPONENT_IMPACTS },
    },
  });

const incidentUpdateSchema: EntitySchema<IncidentUpdate> =
  entitySchema<IncidentUpdate>({
    title: "IncidentUpdate",
    fields: {
      id: { kind: "uuid" },
      incidentId: { kind: "uuid" },
      status: { kind: "enum", values: INCIDENT_STATUSES },
      body: { kind: "string" },
      public: { kind: "boolean" },
      authorId: { kind: "uuid", optional: true },
      createdAt: { kind: "instant" },
    },
  });

const postmortemActionSchema: EntitySchema<PostmortemAction> =
  entitySchema<PostmortemAction>({
    title: "PostmortemAction",
    fields: {
      id: { kind: "uuid" },
      postmortemId: { kind: "uuid" },
      taskId: { kind: "uuid" },
      title: { kind: "string" },
      state: { kind: "string" },
      dueAt: { kind: "instant", optional: true },
      closedAt: { kind: "instant", optional: true },
      createdAt: { kind: "instant", optional: true },
    },
  });

const postmortemSchema: EntitySchema<Postmortem> = entitySchema<Postmortem>({
  title: "Postmortem",
  fields: {
    id: { kind: "uuid" },
    incidentId: { kind: "uuid" },
    summary: { kind: "string", optional: true },
    impact: { kind: "string", optional: true },
    rootCause: { kind: "string", optional: true },
    resolution: { kind: "string", optional: true },
    actions: { kind: "custom", schema: postmortemActionSchema, array: true },
    status: { kind: "enum", values: POSTMORTEM_STATUSES },
    publishedAt: { kind: "instant", optional: true },
    authorId: { kind: "uuid", optional: true },
    createdAt: { kind: "instant" },
    updatedAt: { kind: "instant" },
  },
});

const fields = {
  kind: "json",
  optional: true,
  description: "The extra columns, keyed by database name.",
} as const;

/** What `open` takes. */
export const incidentInputSchema: EntitySchema<IncidentInput> =
  entitySchema<IncidentInput>({
    title: "IncidentInput",
    fields: {
      title: { kind: "string", minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 10_000 },
      severity: { kind: "enum", values: SEVERITIES, optional: true },
      public: { kind: "boolean", optional: true },
      commanderId: { kind: "uuid", optional: true },
      message: { kind: "string", optional: true, maxLength: 10_000 },
      impacts: {
        kind: "json",
        optional: true,
        array: true,
        description: "The affected components: `[{ componentId, impact }]`.",
      },
      fields,
    },
  });

/** What `update` takes. */
export const incidentChangesSchema: EntitySchema<IncidentChanges> =
  entitySchema<IncidentChanges>({
    title: "IncidentChanges",
    fields: {
      title: { kind: "string", optional: true, minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 10_000 },
      severity: { kind: "enum", values: SEVERITIES, optional: true },
      public: { kind: "boolean", optional: true },
      commanderId: { kind: "uuid", optional: true },
      fields,
    },
  });

/** What `saveComponent` takes. */
export const statusComponentInputSchema: EntitySchema<StatusComponentInput> =
  entitySchema<StatusComponentInput>({
    title: "StatusComponentInput",
    fields: {
      name: { kind: "string", minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 2000 },
      group: { kind: "string", optional: true, maxLength: 200 },
      public: { kind: "boolean", optional: true },
      position: { kind: "integer", optional: true },
      componentId: { kind: "uuid", optional: true },
    },
  });

/** What `savePostmortem` takes. */
export const postmortemInputSchema: EntitySchema<PostmortemInput> =
  entitySchema<PostmortemInput>({
    title: "PostmortemInput",
    fields: {
      summary: { kind: "string", optional: true, maxLength: 10_000 },
      impact: { kind: "string", optional: true, maxLength: 10_000 },
      rootCause: { kind: "string", optional: true, maxLength: 10_000 },
      resolution: { kind: "string", optional: true, maxLength: 10_000 },
    },
  });

/** What `saveStatusPage` takes. */
export const statusPageInputSchema: EntitySchema<StatusPageInput> =
  entitySchema<StatusPageInput>({
    title: "StatusPageInput",
    fields: {
      slug: { kind: "string", minLength: 2, maxLength: 63 },
      title: { kind: "string", minLength: 1, maxLength: 200 },
      description: { kind: "string", optional: true, maxLength: 2000 },
      published: { kind: "boolean", optional: true },
    },
  });

/** What read and write endpoints return for an incident. */
export const incidentOutputSchema: EntitySchema<IncidentOutput> =
  entitySchema<IncidentOutput>({
    title: "Incident",
    description: "Public incident payload.",
    fields: {
      id: { kind: "uuid" },
      organizationId: { kind: "uuid" },
      title: { kind: "string" },
      description: { kind: "string", optional: true },
      severity: { kind: "enum", values: SEVERITIES },
      status: { kind: "enum", values: INCIDENT_STATUSES },
      public: { kind: "boolean" },
      commanderId: { kind: "uuid", optional: true },
      startedAt: { kind: "instant" },
      resolvedAt: { kind: "instant", optional: true },
      createdBy: { kind: "uuid", optional: true },
      createdAt: { kind: "instant" },
      updatedAt: { kind: "instant" },
      impacts: { kind: "custom", schema: incidentImpactSchema, array: true },
      fields: {
        kind: "json",
        description: "The extra columns, keyed by database name.",
      },
      updates: {
        kind: "custom",
        schema: incidentUpdateSchema,
        array: true,
        optional: true,
      },
      postmortem: { kind: "custom", schema: postmortemSchema, optional: true },
    },
  });
