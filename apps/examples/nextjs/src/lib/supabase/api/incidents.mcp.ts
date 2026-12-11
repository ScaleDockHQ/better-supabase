// Written by `better-supabase gen api` for incidents.incident. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:364a0c59720da028f130a2f6312efe488b5d6bde8b114dd8c8cc1d9361c9dd52

import type { StandardSchemaV1 } from "better-supabase";
import type { ClientOf } from "better-supabase/blocks";
import type { incidentsBlock } from "better-supabase/blocks/incidents";

import { dbError, err } from "better-supabase";
import { entitySchema, entityWireSchema } from "better-supabase/blocks";
import {
  incidentChangesSchema,
  incidentInputSchema,
} from "better-supabase/blocks/incidents";

import { incidentsList } from "./incidents.list";

type InputOf<S extends StandardSchemaV1> = StandardSchemaV1.InferOutput<S>;

/** What a tool reads from the MCP server's context. */
interface Context {
  readonly db: { readonly incidents: ClientOf<typeof incidentsBlock> };
  readonly tenant?: string | undefined;
}

/** The list query's parameters, as tool arguments. */
const listInput = entitySchema<{
  readonly q?: string;
  readonly sort?: string;
  readonly limit?: number;
  readonly after?: string;
  readonly status?: readonly string[];
  readonly severity?: readonly string[];
  readonly componentId?: readonly string[];
}>({
  fields: {
    q: { kind: "string", optional: true, description: "Free text." },
    sort: {
      kind: "string",
      optional: true,
      description: "`key` or `key:asc|desc`. Keys: startedAt, severity.",
    },
    limit: {
      kind: "integer",
      optional: true,
      minimum: 1,
      description: "The most rows to return.",
    },
    after: {
      kind: "string",
      optional: true,
      description: "The previous page's `nextCursor`, passed back unchanged.",
    },
    status: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
    severity: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
    componentId: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
  },
});

const idInput = entitySchema<{ readonly id: string }>({
  fields: {
    id: { kind: "string", minLength: 1, description: "The record's id." },
  },
});

const input = entityWireSchema(incidentInputSchema);

const updateInput = entityWireSchema(
  entitySchema<{
    readonly id: string;
    readonly changes: InputOf<typeof incidentChangesSchema>;
  }>({
    fields: {
      id: { kind: "string", minLength: 1, description: "The record's id." },
      changes: { kind: "custom", schema: incidentChangesSchema },
    },
  }),
);

const noTenant = () =>
  err(dbError("forbidden", "The caller has no active organization"));

/**
 * The MCP tools of `incidents.incident` by operation: add each with
 * `server.tool(...)`.
 */
export const incidentsTools = {
  list: {
    name: "incidents_incident_list",
    description:
      "List incidents the caller can read, one keyset page at a time.",
    input: listInput,
    annotations: { readOnlyHint: true, openWorldHint: false },
    // The block declares no permission key: its own checks and RLS decide.
    permission: null,
    run(args: InputOf<typeof listInput>, { db, tenant }: Context) {
      if (tenant === undefined) {
        return noTenant();
      }

      const query = incidentsList.parse({
        q: args.q,
        sort: args.sort,
        after: args.after,
        status: args.status,
        severity: args.severity,
        componentId: args.componentId,
        limit: args.limit === undefined ? undefined : String(args.limit),
      });

      if (!query.ok) {
        return err(
          dbError("validation", "Invalid list query", { issues: query.issues }),
        );
      }

      return db.incidents.page({ ...query.value, organizationId: tenant });
    },
  },
  get: {
    name: "incidents_incident_get",
    description: "One incident by id.",
    input: idInput,
    annotations: { readOnlyHint: true, openWorldHint: false },
    // The block declares no permission key: its own checks and RLS decide.
    permission: null,
    run(args: InputOf<typeof idInput>, { db }: Context) {
      return db.incidents.getIncident(args.id);
    },
  },
  create: {
    name: "incidents_incident_create",
    description: "Create a incident.",
    input,
    annotations: {
      readOnlyHint: false,
      destructiveHint: false,
      openWorldHint: false,
    },
    // The block declares no permission key: its own checks and RLS decide.
    permission: null,
    run(args: InputOf<typeof input>, { db, tenant }: Context) {
      if (tenant === undefined) {
        return noTenant();
      }

      return db.incidents.open({ organizationId: tenant, input: args });
    },
  },
  update: {
    name: "incidents_incident_update",
    description: "Change a incident: only the keys `changes` sets.",
    input: updateInput,
    annotations: {
      readOnlyHint: false,
      destructiveHint: true,
      idempotentHint: true,
      openWorldHint: false,
    },
    // The block declares no permission key: its own checks and RLS decide.
    permission: null,
    run(args: InputOf<typeof updateInput>, { db }: Context) {
      return db.incidents.update({
        incidentId: args.id,
        changes: args.changes,
      });
    },
  },
};
