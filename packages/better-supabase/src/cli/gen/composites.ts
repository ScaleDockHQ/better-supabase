import type { CatalogColumn, ExtrasDomain } from "../../config/index.ts";
import type { ColumnMeta, FieldSpec } from "../../index.ts";
import type { TypeEntry } from "../introspect/domains.ts";

import { columnField, unmappedType } from "../../core/column-kind.ts";
import { parseCheckBounds } from "../../generators/index.ts";
import { baseTypeOf, domainChainOf, typesById } from "../introspect/domains.ts";
import { parseCheckNotNull } from "./shared.ts";

export interface ResolvedColumnType {
  readonly type: string;
  readonly array: boolean;
  readonly notNull: boolean;
  /**
   * Element nullability when the column is an array of a domain (for example
   * `positive_int[]`). Kept separate from `notNull`, which describes the column
   * itself.
   */
  readonly elementNotNull?: boolean;
  readonly bounds?: Pick<
    ColumnMeta,
    | "minimum"
    | "exclusiveMinimum"
    | "maximum"
    | "exclusiveMaximum"
    | "minLength"
    | "maxLength"
  >;
  /**
   * Bounds on array elements when the column is an array of a constrained
   * domain.
   */
  readonly elementBounds?: Pick<
    ColumnMeta,
    | "minimum"
    | "exclusiveMinimum"
    | "maximum"
    | "exclusiveMaximum"
    | "minLength"
    | "maxLength"
  >;
  readonly fields?: Readonly<Record<string, ColumnMeta>>;
}

type TypedColumn = Pick<
  CatalogColumn,
  "name" | "udt" | "format" | "typeSchema" | "isArray" | "domain"
>;

/** Resolves a column and records it when the type stays unknown. */
export function columnResolution(
  column: TypedColumn,
  table: { readonly schema: string; readonly name: string },
  ctx: {
    readonly domains: ReadonlyMap<string, ExtrasDomain>;
    readonly introspection: { readonly types: readonly TypeEntry[] };
    readonly unmapped: string[];
  },
  hasValues: boolean,
): ResolvedColumnType {
  const resolved = resolveColumnType(
    column,
    ctx.domains,
    ctx.introspection.types,
  );

  noteColumnType(
    ctx.unmapped,
    `${table.schema}.${table.name}.${column.name}`,
    resolved,
    hasValues,
  );

  return resolved;
}

function collectDomainConstraints(
  columnName: string,
  domainRef: { readonly schema: string; readonly name: string },
  domains: ReadonlyMap<string, ExtrasDomain>,
  types: readonly TypeEntry[],
): { known: boolean; notNull: boolean; bounds?: ResolvedColumnType["bounds"] } {
  const declared = types.find(
    (entry) =>
      entry.schema === domainRef.schema && entry.name === domainRef.name,
  );

  const chain = declared ? domainChainOf(types, declared) : [];
  const entries: ExtrasDomain[] = [];
  const seenKeys = new Set<string>();

  for (const link of chain) {
    const key = `${link.schema}.${link.name}`;
    const entry = domains.get(key);

    if (entry && !seenKeys.has(key)) {
      seenKeys.add(key);
      entries.push(entry);
    }
  }

  const directKey = `${domainRef.schema}.${domainRef.name}`;
  const direct = domains.get(directKey);

  if (direct && !seenKeys.has(directKey)) {
    entries.push(direct);
  }

  let notNull = false;
  const collected: ResolvedColumnType["bounds"] = {};
  let hasBounds = false;
  const seenChecks = new Set<string>();

  for (const entry of entries) {
    if (entry.notNull) {
      notNull = true;
    }

    for (const check of entry.checks ?? []) {
      if (seenChecks.has(check)) {
        continue;
      }

      seenChecks.add(check);
      const rewritten = check.replaceAll(/\bVALUE\b/gi, columnName);
      const parsed = parseCheckBounds(rewritten).get(columnName);

      if (parsed) {
        Object.assign(collected, parsed);
        hasBounds = true;
      }

      if (parseCheckNotNull(rewritten).includes(columnName)) {
        notNull = true;
      }
    }
  }

  return {
    known: entries.length > 0,
    notNull,
    ...(hasBounds ? { bounds: collected } : {}),
  };
}

/**
 * The type validators use. A domain becomes its base type, and a NOT NULL
 * domain or a `VALUE IS NOT NULL` check makes the column not null. Inherited
 * checks across nested domains are preserved. Simple CHECK bounds (`VALUE >=
 * 0`) are kept. The constraints of an array's element domain are reported on
 * `elementNotNull` and `elementBounds` rather than on the column itself.
 * Composite attributes are attached.
 */
export function resolveColumnType(
  column: TypedColumn,
  domains: ReadonlyMap<string, ExtrasDomain>,
  types: readonly TypeEntry[],
): ResolvedColumnType {
  const named = (schema: string, name: string): TypeEntry | undefined => {
    const found = types.find(
      (type) => type.schema === schema && type.name === name,
    );

    return found && baseTypeOf(types, found);
  };

  // Typegen names a column's base type one domain deep, so a domain over a
  // domain still needs its base looked up transitively.
  const base = named(column.typeSchema, column.format);

  const domainBase = column.domain
    ? named(column.domain.schema, column.domain.name)
    : undefined;

  const isColumnDomain =
    column.domain !== undefined &&
    (!column.isArray ||
      domainBase?.id === base?.id ||
      (domainBase?.name.startsWith("_") ?? false));

  const isElementDomain = column.domain !== undefined && !isColumnDomain;

  const type = base ? base.name.replace(/^_/, "") : column.udt;
  const array = column.isArray || (base?.name.startsWith("_") ?? false);

  const ownConstraints =
    column.domain && isColumnDomain
      ? collectDomainConstraints(column.name, column.domain, domains, types)
      : { known: false, notNull: false, bounds: undefined };

  const elementConstraints =
    column.domain && isElementDomain
      ? collectDomainConstraints(column.name, column.domain, domains, types)
      : undefined;

  const fields = compositeFields(
    types,
    base?.schema ?? column.typeSchema,
    type,
    domains,
  );

  return {
    type,
    array,
    notNull: ownConstraints.notNull,
    ...(ownConstraints.bounds ? { bounds: ownConstraints.bounds } : {}),
    ...(elementConstraints?.known
      ? { elementNotNull: elementConstraints.notNull }
      : {}),
    ...(elementConstraints?.bounds
      ? { elementBounds: elementConstraints.bounds }
      : {}),
    ...(fields ? { fields } : {}),
  };
}

/**
 * Attributes of a composite type, keyed by attribute name. Nested attributes
 * are nullable unless their declared type is a NOT NULL domain (non-array).
 * Returns nothing for enums, scalars and unknown names.
 */
export function compositeFields(
  types: readonly TypeEntry[],
  schema: string,
  name: string,
  domains: ReadonlyMap<string, ExtrasDomain> = new Map(),
): Readonly<Record<string, ColumnMeta>> | undefined {
  const found =
    types.find((type) => type.schema === schema && type.name === name) ??
    types.find((type) => type.name === name);

  if (!found || found.attributes.length === 0 || found.enums.length > 0) {
    return undefined;
  }

  return attributesOf(found, typesById(types), new Set([found.id]), domains);
}

function attributesOf(
  type: TypeEntry,
  byId: ReadonlyMap<number, TypeEntry>,
  seen: ReadonlySet<number>,
  domains: ReadonlyMap<string, ExtrasDomain>,
): Readonly<Record<string, ColumnMeta>> {
  const fields: Record<string, ColumnMeta> = {};

  for (const attribute of type.attributes) {
    fields[attribute.name] = attributeMeta(
      attribute.name,
      byId.get(attribute.type_id),
      byId,
      seen,
      domains,
    );
  }

  return fields;
}

function attributeMeta(
  name: string,
  declared: TypeEntry | undefined,
  byId: ReadonlyMap<number, TypeEntry>,
  seen: ReadonlySet<number>,
  domains: ReadonlyMap<string, ExtrasDomain>,
): ColumnMeta {
  const allTypes = [...byId.values()];
  const type = declared && baseTypeOf(allTypes, declared);

  if (!type || seen.has(type.id)) {
    return { db: name, type: type?.name ?? "unknown", nullable: true };
  }

  const array = type.name.startsWith("_");
  const elementName = array ? type.name.slice(1) : type.name;

  const element = array
    ? (allTypes.find(
        (entry) => entry.name === elementName && entry.schema === type.schema,
      ) ?? type)
    : type;

  const domainConstraints =
    declared.base_type_id !== null &&
    declared.base_type_id !== undefined &&
    !declared.name.startsWith("_")
      ? collectDomainConstraints(name, declared, domains, allTypes)
      : undefined;

  const nullable = !domainConstraints?.notNull;

  if (
    element.attributes.length > 0 &&
    element.enums.length === 0 &&
    !seen.has(element.id)
  ) {
    return {
      db: name,
      type: elementName,
      ...(nullable ? { nullable: true } : {}),
      ...(array ? { array: true } : {}),
      fields: attributesOf(
        element,
        byId,
        new Set([...seen, element.id]),
        domains,
      ),
    };
  }

  return {
    db: name,
    type: elementName,
    ...(nullable ? { nullable: true } : {}),
    ...domainConstraints?.bounds,
    ...(array ? { array: true } : {}),
    ...(element.enums.length > 0 ? { enum: [...element.enums] } : {}),
    ...(elementName === "json" || elementName === "jsonb"
      ? { json: true }
      : {}),
  };
}

/** Appends the unknown-type notice when any column stayed unmapped. */
export function recordUnmapped(
  columns: readonly string[],
  notices: string[],
): void {
  const notice = unmappedNotice(columns);

  if (notice !== undefined) {
    notices.push(notice);
  }
}

/** The notice `gen` prints when a column type stays unknown. */
function unmappedNotice(columns: readonly string[]): string | undefined {
  if (columns.length === 0) {
    return undefined;
  }

  return `gen left these column types unknown: ${columns.join(", ")}. Map them in gen.json, or name the column in standardSchema({ json }).`;
}

/** Field specs for a composite or `returns table` result. */
export function columnFields(
  fields: Readonly<Record<string, ColumnMeta>>,
): Record<string, FieldSpec> {
  return Object.fromEntries(
    Object.entries(fields).map(([name, column]) => [name, columnField(column)]),
  );
}

/**
 * Records a column whose type `gen` cannot map. A CHECK union is mapped (it is
 * an enum), and so are `record` and `void`.
 */
function noteColumnType(
  unmapped: string[],
  path: string,
  resolved: ResolvedColumnType,
  hasValues: boolean,
): void {
  if (resolved.fields) {
    noteUnmappedFields(unmapped, path, resolved.fields);

    return;
  }

  if (!hasValues && unmappedType(resolved.type)) {
    unmapped.push(`${path} (${resolved.type})`);
  }
}

function noteUnmappedFields(
  unmapped: string[],
  path: string,
  fields: Readonly<Record<string, ColumnMeta>>,
): void {
  for (const [name, field] of Object.entries(fields)) {
    const next = `${path}.${name}`;

    if (field.fields) {
      noteUnmappedFields(unmapped, next, field.fields);
    } else if (unmappedType(field.type)) {
      unmapped.push(`${next} (${field.type})`);
    }
  }
}
