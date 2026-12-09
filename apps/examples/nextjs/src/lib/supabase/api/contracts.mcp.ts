// Written by `better-supabase gen api` for contracts.contract. This file is yours: edit it, and `gen api` keeps your version once the hash below no longer matches.
// @bsb-hash sha256:63616491f998e706d64e2b2d1465ced631b9a654741d3aa8c962f4a5f9c12e5a

import type { StandardSchemaV1 } from "better-supabase";
import type { ClientOf } from "better-supabase/blocks";
import type { contractsBlock } from "better-supabase/blocks/contracts";

import { dbError, err } from "better-supabase";
import { entitySchema, entityWireSchema } from "better-supabase/blocks";
import {
  contractChangesSchema,
  contractInputSchema,
} from "better-supabase/blocks/contracts";

import { contractsList } from "./contracts.list";

type InputOf<S extends StandardSchemaV1> = StandardSchemaV1.InferOutput<S>;

/** What a tool reads from the MCP server's context. */
interface Context {
  readonly db: { readonly contracts: ClientOf<typeof contractsBlock> };
  readonly tenant?: string | undefined;
}

/** The list query's parameters, as tool arguments. */
const listInput = entitySchema<{
  readonly q?: string;
  readonly sort?: string;
  readonly limit?: number;
  readonly after?: readonly string[];
  readonly status?: readonly string[];
  readonly ownerId?: readonly string[];
  readonly counterpartyType?: readonly string[];
  readonly counterpartyId?: readonly string[];
  readonly renewingBefore?: readonly string[];
}>({
  fields: {
    q: { kind: "string", optional: true, description: "Free text." },
    sort: {
      kind: "string",
      optional: true,
      description:
        "`key` or `key:asc|desc`. Keys: createdAt, endsOn, startsOn, title.",
    },
    limit: {
      kind: "integer",
      optional: true,
      minimum: 1,
      description: "The most rows to return.",
    },
    after: {
      kind: "string",
      array: true,
      optional: true,
      description: "The previous page's `nextCursor`.",
    },
    status: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
    ownerId: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
    counterpartyType: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
    counterpartyId: {
      kind: "string",
      array: true,
      optional: true,
      description: "Any of these values.",
    },
    renewingBefore: {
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

const input = entityWireSchema(contractInputSchema);

const updateInput = entityWireSchema(
  entitySchema<{
    readonly id: string;
    readonly changes: InputOf<typeof contractChangesSchema>;
  }>({
    fields: {
      id: { kind: "string", minLength: 1, description: "The record's id." },
      changes: { kind: "custom", schema: contractChangesSchema },
    },
  }),
);

const noTenant = () =>
  err(dbError("forbidden", "The caller has no active organization"));

/**
 * The MCP tools of `contracts.contract` by operation: add each with
 * `server.tool(...)`.
 */
export const contractsTools = {
  list: {
    name: "contracts_contract_list",
    description:
      "List contracts the caller can read, one keyset page at a time.",
    input: listInput,
    annotations: { readOnlyHint: true, openWorldHint: false },
    run(args: InputOf<typeof listInput>, { db, tenant }: Context) {
      if (tenant === undefined) {
        return noTenant();
      }

      const query = contractsList.parse({
        q: args.q,
        sort: args.sort,
        after: args.after,
        status: args.status,
        ownerId: args.ownerId,
        counterpartyType: args.counterpartyType,
        counterpartyId: args.counterpartyId,
        renewingBefore: args.renewingBefore,
        limit: args.limit === undefined ? undefined : String(args.limit),
      });

      if (!query.ok) {
        return err(
          dbError("validation", "Invalid list query", { issues: query.issues }),
        );
      }

      return db.contracts.page({ ...query.value, organizationId: tenant });
    },
  },
  get: {
    name: "contracts_contract_get",
    description: "One contract by id.",
    input: idInput,
    annotations: { readOnlyHint: true, openWorldHint: false },
    run(args: InputOf<typeof idInput>, { db }: Context) {
      return db.contracts.get(args.id);
    },
  },
  create: {
    name: "contracts_contract_create",
    description: "Create a contract.",
    input,
    annotations: {
      readOnlyHint: false,
      destructiveHint: false,
      openWorldHint: false,
    },
    run(args: InputOf<typeof input>, { db, tenant }: Context) {
      if (tenant === undefined) {
        return noTenant();
      }

      return db.contracts.create({ organizationId: tenant, input: args });
    },
  },
  update: {
    name: "contracts_contract_update",
    description: "Change a contract: only the keys `changes` sets.",
    input: updateInput,
    annotations: {
      readOnlyHint: false,
      destructiveHint: true,
      idempotentHint: true,
      openWorldHint: false,
    },
    run(args: InputOf<typeof updateInput>, { db }: Context) {
      return db.contracts.update({
        contractId: args.id,
        changes: args.changes,
      });
    },
  },
};
