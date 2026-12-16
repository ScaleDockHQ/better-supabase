/**
 * A copy of `@supabase/postgrest-typegen`'s `GeneratorMetadata` contract
 * (version 1), so the published types don't reference the package: it is an
 * optional peer that only the CLI loads. It ships a dependency-free `/types`
 * entry (supabase/sdk#384), but a re-export would still make an app without the
 * peer resolve these types to `any`, so the copy stays.
 * `tests/config/generator-metadata.test-d.ts` checks it against the pinned
 * version's `/types` entry.
 */

export interface PostgresColumn {
  table_id: number;
  schema: string;
  table: string;
  id: string;
  ordinal_position: number;
  name: string;
  default_value: unknown;
  data_type: string;
  format: string;
  type_schema: string;
  /**
   * The domain the column is typed as, or for an array of a domain the
   * element's domain; `format` and `type_schema` name the base type. Absent
   * before postgrest-typegen 0.11, which reads as `null`.
   */
  domain?: { schema: string; name: string } | null;
  is_identity: boolean;
  identity_generation: "ALWAYS" | "BY DEFAULT" | null;
  is_generated: boolean;
  is_nullable: boolean;
  is_updatable: boolean;
  is_unique: boolean;
  enums: string[];
  check: string | null;
  comment: string | null;
  /**
   * Whether an insert may leave the column out: it has a `DEFAULT`, or a line
   * of its comment is `@hasDefault`. Absent before postgrest-typegen 0.11,
   * which reads as `default_value !== null`.
   */
  has_default?: boolean;
}

export interface PostgresFunctionArg {
  mode: "in" | "inout" | "out" | "table" | "variadic";
  name: string;
  type_id: number;
  has_default: boolean | null;
  /**
   * Set on the `table` arguments: `false` when the column can never be null.
   * Absent before postgrest-typegen 0.8, which reads as `true`.
   */
  is_nullable?: boolean;
}

export interface PostgresFunction {
  id: number;
  schema: string;
  name: string;
  language: string;
  definition: string;
  complete_statement: string;
  args: PostgresFunctionArg[];
  argument_types: string;
  identity_argument_types: string;
  return_type_id: number;
  return_type: string;
  return_type_relation_id: number | null;
  is_set_returning_function: boolean;
  prorows: number | null;
  behavior: "IMMUTABLE" | "STABLE" | "VOLATILE";
  security_definer: boolean;
  config_params: Record<string, string> | null;
}

/**
 * A reference to a `types` entry by oid. The names are those of the type
 * `base_type_id` points at, or of the type itself without one; `null` when it
 * is not in `types`.
 */
export interface RpcTypeReference {
  type_id: number;
  format: string | null;
  type_schema: string | null;
}

export interface RpcFunctionArg extends RpcTypeReference {
  name: string;
  mode: "in" | "inout" | "variadic";
  has_default: boolean;
  relation_id: number | null;
}

export interface RpcReturnColumn extends RpcTypeReference {
  name: string;
  /** Absent before postgrest-typegen 0.8, which reads as `true`. */
  is_nullable?: boolean;
}

export interface RpcFunctionReturns extends RpcTypeReference {
  relation_id: number | null;
  columns: RpcReturnColumn[] | null;
}

export interface RpcFunctionOverload {
  function_id: number;
  args: RpcFunctionArg[];
  returns: RpcFunctionReturns;
  is_set_returning: boolean;
  rows_estimate: number | null;
  setof_options: {
    from: string;
    to: string;
    is_one_to_one: boolean;
    is_setof_return: boolean;
  } | null;
  computed_field_of: number | null;
  error: string | null;
}

/** A function PostgREST exposes under `/rpc`, with its overloads resolved. */
export interface RpcFunction {
  schema: string;
  name: string;
  overloads: RpcFunctionOverload[];
}

export interface GeneratorMetadata {
  version: 1;
  schemas: { id: number; name: string; owner: string }[];
  tables: {
    bytes: number;
    comment: string | null;
    dead_rows_estimate: number;
    id: number;
    live_rows_estimate: number;
    name: string;
    replica_identity: "DEFAULT" | "FULL" | "INDEX" | "NOTHING";
    rls_enabled: boolean;
    rls_forced: boolean;
    schema: string;
    size: string;
  }[];
  foreignTables: {
    comment: string | null;
    id: number;
    name: string;
    schema: string;
  }[];
  views: {
    comment: string | null;
    id: number;
    is_insert_enabled?: boolean;
    is_updatable: boolean;
    is_update_enabled?: boolean;
    name: string;
    schema: string;
  }[];
  materializedViews: {
    comment: string | null;
    id: number;
    is_populated: boolean;
    name: string;
    schema: string;
  }[];
  columns: PostgresColumn[];
  primaryKeys: {
    schema: string;
    table_name: string;
    name: string;
    table_id: number;
  }[];
  relationships: {
    foreign_key_name: string;
    schema: string;
    relation: string;
    columns: string[];
    is_one_to_one: boolean;
    referenced_schema: string;
    referenced_relation: string;
    referenced_columns: string[];
  }[];
  functions: PostgresFunction[];
  types: {
    id: number;
    name: string;
    schema: string;
    format: string;
    enums: string[];
    attributes: { name: string; type_id: number }[];
    comment: string | null;
    type_relation_id: number | null;
    /**
     * The base type of a domain, or the array type of that base for an array of
     * a domain. Absent before postgrest-typegen 0.11, which reads as `null`.
     */
    base_type_id?: number | null;
  }[];
  /**
   * Derived from `functions`; generators resolve it themselves when it is
   * absent, which is how better-supabase stores metadata.
   */
  rpcFunctions?: RpcFunction[];
}
