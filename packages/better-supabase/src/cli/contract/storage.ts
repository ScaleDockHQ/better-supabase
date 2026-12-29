import { hash } from "node:crypto";

import type { Catalog, CatalogTable } from "../../config/index.ts";
import type { Snapshot } from "../introspect/types.ts";
import type { BlockOwners } from "./block-owners.ts";

import { canonicalJson } from "../../core/canonical-json.ts";
import { byCodePoint } from "../compare.ts";
import { toCatalog } from "../introspect/index.ts";
import { ownerKey } from "./block-owners.ts";

/** What the contract records about the database it was read from. */
export interface ContractStorage {
  /** `sha256:<hex>` over every object below, in full. */
  readonly hash: string;
  /**
   * A short hash per object, by `table public.notes` or `function
   * public.search(query text)`, so a mismatch names what changed. The objects a
   * block created are one entry per block, `block invoices`, and what no block
   * file names is `schema better_supabase`.
   */
  readonly objects: Readonly<Record<string, string>>;
}

/** Which parts of a snapshot the storage hash covers. */
export interface StorageScope {
  /** Schemas listed object by object. */
  readonly schemas: readonly string[];
  /** Schemas listed per block, or as a whole for what no block owns. */
  readonly whole: readonly string[];
  /** Which block created an object of a `whole` schema. */
  readonly owners?: BlockOwners;
}

export const sha256 = (text: string): string => hash("sha256", text, "hex");

/** Enough of the digest to tell two versions of one object apart. */
const OBJECT_HASH_LENGTH = 16;

/** Roles the Data API uses. Grants to others differ between environments. */
const API_ROLES = new Set(["anon", "authenticated", "service_role", "public"]);

/** Entries in name order, since a catalog query promises no order. */
const byName = <T extends { readonly name: string }>(
  entries: readonly T[],
): T[] => entries.toSorted((a, b) => byCodePoint(a.name, b.name));

const sorted = (values: readonly string[]): string[] =>
  values.toSorted(byCodePoint);

/** Postgres line endings and trailing blanks don't change a function. */
const tidy = (text: string): string =>
  /[^\S\n]\n/.test(text)
    ? text
        .split("\n")
        .map((line) => line.trimEnd())
        .join("\n")
        .trim()
    : text.trim();

/**
 * The parts of a table that DDL sets. Left out: object ids, statistics and
 * comments, which differ between databases with the same schema or don't change
 * what a query does, and column order, which depends on the migration path.
 */
function tableFacts(table: CatalogTable): unknown {
  return {
    kind: table.kind,
    rls: table.rls,
    forceRls: table.forceRls,
    partitionOf: table.partitionOf,
    columns: byName(table.columns).map((column) => ({
      name: column.name,
      type: `${column.typeSchema}.${column.format}`,
      domain: column.domain,
      nullable: column.nullable,
      default: column.default,
      identity: column.identity,
      generated: column.generated,
    })),
    primaryKey: table.primaryKey,
    uniques: byName(table.uniques),
    foreignKeys: byName(table.foreignKeys),
    checks: byName(table.checks).map(({ name, definition }) => ({
      name,
      definition,
    })),
    indexes: byName(table.indexes),
    policies: byName(table.policies).map((policy) => ({
      name: policy.name,
      command: policy.command,
      roles: sorted(policy.roles),
      permissive: policy.permissive,
      using: policy.using,
      check: policy.check,
    })),
    triggers: byName(table.triggers).map((trigger) => ({
      name: trigger.name,
      timing: trigger.timing,
      events: sorted(trigger.events),
      level: trigger.level,
      function: trigger.function,
      args: trigger.args,
      updateOf: trigger.updateOf,
      disabled: trigger.disabled,
      conditional: trigger.conditional,
    })),
    grants: table.grants
      .filter((grant) => API_ROLES.has(grant.role))
      .map((grant) => ({
        role: grant.role,
        privileges: sorted(grant.privileges),
      }))
      .toSorted((a, b) => byCodePoint(a.role, b.role)),
    columnGrants: (table.columnGrants ?? [])
      .map((grant) => ({ ...grant, privileges: sorted(grant.privileges) }))
      .toSorted((a, b) =>
        byCodePoint(`${a.column} ${a.role}`, `${b.column} ${b.role}`),
      ),
  };
}

interface ObjectFacts {
  readonly schema: string;
  /** What `BlockOwners` keys the object by. */
  readonly key: string;
  /** `table public.notes`. */
  readonly label: string;
  /** What gets hashed. */
  readonly facts: unknown;
}

/** Every object of `schemas`, in label order. */
function storageFacts(
  snapshot: Snapshot,
  schemas: readonly string[],
  catalog: Catalog,
): readonly ObjectFacts[] {
  const keep = new Set(schemas);

  const definitions = new Map(
    snapshot.generator.functions.map((fn) => [
      `${fn.schema}.${fn.name}(${fn.identity_argument_types})`,
      fn.definition,
    ]),
  );

  const objects: ObjectFacts[] = [
    ...catalog.tables
      .filter((table) => keep.has(table.schema))
      .map((table) => ({
        schema: table.schema,
        key: ownerKey(table.kind, `${table.schema}.${table.name}`),
        label: `${table.kind} ${table.schema}.${table.name}`,
        facts: tableFacts(table),
      })),
    ...catalog.enums
      .filter((entry) => keep.has(entry.schema))
      .map((entry) => ({
        schema: entry.schema,
        key: ownerKey("enum", `${entry.schema}.${entry.name}`),
        label: `enum ${entry.schema}.${entry.name}`,
        facts: { values: entry.values },
      })),
    ...catalog.functions
      .filter((fn) => keep.has(fn.schema))
      .map((fn) => {
        const id = `${fn.schema}.${fn.name}(${fn.signature})`;

        return {
          schema: fn.schema,
          key: ownerKey("function", `${fn.schema}.${fn.name}`),
          label: `function ${id}`,
          facts: {
            args: fn.args,
            returns: `${fn.returnsSchema ?? ""}.${fn.returns}`,
            returnsSet: fn.returnsSet,
            returnsTable: fn.returnsTable,
            volatility: fn.volatility,
            securityDefiner: fn.securityDefiner,
            language: fn.language,
            searchPath: fn.searchPath,
            definition: tidy(definitions.get(id) ?? ""),
          },
        };
      }),
  ];

  return objects.toSorted((a, b) => byCodePoint(a.label, b.label));
}

const digestLines = (digests: readonly (readonly [string, string])[]): string =>
  sha256(digests.map(([label, digest]) => `${label} ${digest}`).join("\n"));

/**
 * The storage half of the contract: one hash, and a short one per object. The
 * hash covers every object by itself, so it doesn't depend on which block an
 * object is listed under. A caller that already built the snapshot's catalog
 * passes it.
 */
export function storageOf(
  snapshot: Snapshot,
  scope: StorageScope,
  catalog: Catalog = toCatalog(snapshot),
): ContractStorage {
  const digests = storageFacts(
    snapshot,
    [...scope.schemas, ...scope.whole],
    catalog,
  ).map(({ schema, key, label, facts }) => ({
    schema,
    key,
    entry: [label, sha256(canonicalJson(facts))] as const,
  }));

  const listed = digests
    .filter(({ schema }) => scope.schemas.includes(schema))
    .map(({ entry }) => entry);

  const grouped = new Map<string, (readonly [string, string])[]>();

  for (const { schema, key, entry } of digests) {
    if (scope.schemas.includes(schema)) {
      continue;
    }

    const block = scope.owners?.get(key);
    const label = block === undefined ? `schema ${schema}` : `block ${block}`;
    const group = grouped.get(label);

    if (group === undefined) {
      grouped.set(label, [entry]);
    } else {
      group.push(entry);
    }
  }

  const objects = [
    ...listed,
    ...[...grouped].map(
      ([label, entries]) => [label, digestLines(entries)] as const,
    ),
  ].toSorted(([a], [b]) => byCodePoint(a, b));

  return {
    hash: `sha256:${digestLines(digests.map(({ entry }) => entry))}`,
    objects: Object.fromEntries(
      objects.map(([label, digest]) => [
        label,
        digest.slice(0, OBJECT_HASH_LENGTH),
      ]),
    ),
  };
}
