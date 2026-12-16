import type { BlockSqlContext } from "./context.ts";
import type { DocumentContribution } from "./contributions.ts";

import { sqlString } from "../core/template.ts";
import { registeredSubjects } from "./subject-registry.ts";

/**
 * The document type `own` registers its `logical` table under: the
 * `config.recordTypes` entry on that table, else the entity's singular after
 * `blocks.<name>.entities`. Lineage, origins and payments all name a record by
 * this one type, so a renamed entity keeps its chain.
 */
export function documentType(
  own: BlockSqlContext,
  logical: string,
  entity: string,
): string {
  const table = own.tableName(logical);

  const found = registeredSubjects(own.subjects, own.naming).find(
    (subject) =>
      subject.schema === table.schema && subject.table === table.name,
  );

  return found?.type ?? own.resolved.entities[entity]?.to.singular ?? entity;
}

/** A renamed document type, with the name rows were stored under before. */
export interface StoredType {
  readonly type: string;
  readonly was: string;
}

/**
 * SQL that is true when `column` holds the type. A row written before the
 * rename reached origins (ADR 1422) still has the default name.
 */
export const isDocumentType = (
  column: string,
  { type, was }: StoredType,
): string =>
  type === was
    ? `${column} = ${sqlString(type)}`
    : `${column} in (${sqlString(type)}, ${sqlString(was)})`;

/** The type of `own`'s entity with its default name. */
export const storedType = (
  own: BlockSqlContext,
  logical: string,
  entity: string,
): StoredType => ({ type: documentType(own, logical, entity), was: entity });

/** The columns a `DocumentContribution.stored` query returns, in order. */
export const STORED_LINK_COLUMNS = [
  "tenant",
  "source_type",
  "source_id",
  "source_line",
  "target_type",
  "target_id",
  "target_line",
  "quantity",
  "created_at",
] as const;

/** One stored link as SQL expressions over the query's own aliases. */
export interface StoredLink {
  readonly tenant: string;
  readonly from: { readonly type: string; readonly id: string };
  readonly to: { readonly type: string; readonly id: string };
  readonly fromLine?: string;
  readonly toLine?: string;
  readonly quantity?: string;
  readonly at: string;
  /** Everything after `from`. */
  readonly source: string;
}

/** A `DocumentContribution.stored` query. */
export const storedLink = (link: StoredLink): string =>
  `select ${link.tenant}, ${link.from.type}, ${link.from.id}::text, ${link.fromLine ?? "null"}::text, ${link.to.type}, ${link.to.id}::text, ${link.toLine ?? "null"}::text, ${link.quantity ?? "null"}::numeric, ${link.at}
    from ${link.source}`;

/**
 * The stored lineage of a table with `origin_type` and `origin_id` columns.
 * `fixed` is the type of a table that keeps only the id.
 */
export function storedOrigin(
  own: BlockSqlContext,
  logical: string,
  type: string,
  options: { readonly fixed?: string; readonly at?: string } = {},
): readonly string[] {
  const { fixed, at = "createdAt" } = options;
  const pair = own.has(logical, "originType");

  if (!own.has(logical, "originId") || (!pair && fixed === undefined)) {
    return [];
  }

  const c = (column: string): string => `x.${own.col(logical, column)}`;

  return [
    storedLink({
      tenant: c("tenant"),
      from: {
        type: pair ? c("originType") : sqlString(fixed ?? ""),
        id: c("originId"),
      },
      to: { type: sqlString(type), id: c("id") },
      at: own.has(logical, at) ? c(at) : "now()",
      source: `${own.table(logical)} x where ${c("originId")} is not null${pair ? ` and ${c("originType")} is not null` : ""}`,
    }),
  ];
}

/** What `documentOf` needs besides the table's own names. */
export interface DocumentSpec {
  readonly logical: string;
  readonly entity: string;
  /** The default key of the action that reads it. */
  readonly read: string;
  readonly lines?: {
    readonly logical: string;
    readonly parent: string;
    readonly quantity: string;
  };
  /** The default labels of `status` that cancel it. */
  readonly cancel?: readonly string[];
  readonly stored?: (type: string) => readonly string[];
}

/** A block's `document-links` contribution for one of its tables. */
export function documentOf(
  own: BlockSqlContext,
  spec: DocumentSpec,
): readonly DocumentContribution[] {
  if (!own.hasTable(spec.logical) || own.mode === "custom") {
    return [];
  }

  const type = documentType(own, spec.logical, spec.entity);
  const { lines } = spec;

  const cancel = (spec.cancel ?? []).flatMap((label) =>
    own.appValues(spec.logical, "status", label),
  );

  return [
    {
      type,
      ...(type === spec.entity ? {} : { was: spec.entity }),
      table: own.table(spec.logical),
      id: own.colName(spec.logical, "id"),
      tenant: own.colName(spec.logical, "tenant"),
      read: own.permission("read", spec.read),
      ...(lines === undefined || !own.hasTable(lines.logical)
        ? {}
        : {
            lines: {
              table: own.table(lines.logical),
              id: own.colName(lines.logical, "id"),
              parent: own.colName(lines.logical, lines.parent),
              quantity: own.colName(lines.logical, lines.quantity),
            },
          }),
      ...(cancel.length === 0
        ? {}
        : {
            cancel: {
              column: own.colName(spec.logical, "status"),
              values: cancel,
            },
          }),
      ...(spec.stored === undefined ? {} : { stored: spec.stored(type) }),
    },
  ];
}
