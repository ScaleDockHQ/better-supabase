import type { AnyPlugin } from "../core/plugin.ts";
import type { AnyFunctions, AnyModels, Schema, SchemaMeta } from "./types.ts";

import { defineSchema } from "./define.ts";

/**
 * `contract.json`: what `better-supabase gen` knows about the database, as
 * data. The client reads its tables, relations and functions from here, and the
 * hashes say which database it was made for.
 */
export interface Contract {
  readonly $schema?: string;
  readonly version: 1;
  /** `sha256:<hex>` over `storage` and `schema`. Changes with either. */
  readonly hash: string;
  /**
   * `sha256:<hex>` over the database objects alone: columns, keys, checks,
   * indexes, policies, triggers, grants and function bodies. A config change
   * such as `gen.casing` leaves it as it was.
   */
  readonly storage: string;
  readonly schema: Omit<SchemaMeta, "contract">;
}

/** The hashes of the contract a schema was built from, on `schema.meta`. */
export interface ContractIdentity {
  readonly hash: string;
  readonly storage: string;
}

/**
 * Builds the schema a client takes from a contract document. Called from the
 * generated module; apps import the returned `schema`, never call this
 * themselves.
 */
/*#__NO_SIDE_EFFECTS__*/
export function contractSchema<
  M extends AnyModels,
  D = unknown,
  F extends AnyFunctions = AnyFunctions,
  S extends string = string,
  E = unknown,
>(
  contract: Contract,
  extensions: readonly AnyPlugin[] = [],
): Schema<M, D, F, S, E> {
  // oxlint-disable-next-line typescript/no-unnecessary-condition -- a contract file from another release can carry another version.
  if (contract.version !== 1) {
    throw new TypeError(
      `better-supabase: unsupported contract version ${String(contract.version)}. Run \`better-supabase gen\` again.`,
    );
  }

  return defineSchema(
    {
      ...contract.schema,
      contract: { hash: contract.hash, storage: contract.storage },
    },
    extensions,
  );
}
