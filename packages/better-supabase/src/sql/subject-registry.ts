import type {
  SubjectConfig,
  SubjectsConfig,
} from "../config/types/subjects.ts";
import type { EntityNames } from "../core/entity-naming.ts";

import { tenantNames } from "../core/entity-naming.ts";
import { isRecord } from "../core/guards.ts";
import {
  subjectPermissionKey,
  subjectPermissionOf,
} from "../core/subject-permission.ts";
import {
  SUBJECT_TYPE_PATTERN,
  subjectTypeIdent,
} from "../core/subject-type.ts";
import { sqlIdent, sqlString } from "../core/template.ts";
import { splitTable } from "./shared.ts";

/** A `config.recordTypes` entry, checked, with its table split and quoted. */
export interface RegisteredSubject {
  readonly type: string;
  readonly config: SubjectConfig;
  readonly schema: string;
  readonly table: string;
  /** `"schema"."table"`. */
  readonly qualified: string;
  /** The id column, quoted. */
  readonly id: string;
  /** The tenant column, quoted, or `undefined` for a subject without one. */
  readonly tenant: string | undefined;
}

const TYPE = SUBJECT_TYPE_PATTERN;
const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;
const ID_TYPE = /^[a-z][a-z0-9_ ]{0,62}$/;
const ACTION = /^[a-z][a-z0-9_.-]{0,62}$/;
const PLACEHOLDER = /\{([^}]*)\}/g;
const CHECK_FUNCTION = /^[a-z_][a-z0-9_]{0,62}\.[a-z_][a-z0-9_]{0,62}$/;

function column(where: string, value: unknown): string {
  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return value;
}

const RESOURCE = /^[a-z][a-z0-9_]{0,62}$/;

/** `search.from` and `search.watch`: tables and columns. */
function checkSearchSources(where: string, entry: SubjectConfig): void {
  const table = (at: string, value: unknown): void => {
    if (typeof value !== "string") {
      throw new TypeError(`${at} must be "table" or "schema.table"`);
    }

    try {
      const [schema, name] = splitTable(value);
      column(at, schema);
      column(at, name);
    } catch {
      throw new TypeError(`${at} must be "table" or "schema.table"`);
    }
  };

  const from = entry.search?.from;

  if (from !== undefined) {
    table(`${where}.from.view`, from.view);
    column(`${where}.from.key`, from.key);

    const columns = entry.search?.columns;

    if (columns === undefined || columns.length === 0) {
      throw new TypeError(
        `${where}.columns: list the columns of ${entry.table} that ${from.view} reads. The generator cannot see what a view reads, so without the list every update of the row would re-index it.`,
      );
    }

    for (const [index, name] of columns.entries()) {
      column(`${where}.columns[${String(index)}]`, name);
    }
  }

  for (const [index, watched] of (entry.search?.watch ?? []).entries()) {
    const at = `${where}.watch[${String(index)}]`;
    table(`${at}.table`, watched.table);
    column(`${at}.key`, watched.key);

    if (watched.via !== undefined) {
      column(`${at}.via`, watched.via);
    }

    for (const [at2, name] of (watched.columns ?? []).entries()) {
      column(`${at}.columns[${String(at2)}]`, name);
    }

    for (const [hop, through] of (watched.through ?? []).entries()) {
      const step = `${at}.through[${String(hop)}]`;
      table(`${step}.table`, through.table);
      column(`${step}.from`, through.from);
      column(`${step}.to`, through.to);
    }
  }
}

/**
 * One `permissions.<action>` entry: a key, or `{ key?, rows?, owner?, also?,
 * check? }`.
 */
function checkPermission(where: string, action: string, value: unknown): void {
  if (!ACTION.test(action)) {
    throw new TypeError(`${where}: use an action name with a permission key`);
  }

  if (typeof value === "string") {
    if (value === "") {
      throw new TypeError(`${where}: use an action name with a permission key`);
    }

    return;
  }

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(
      `${where}: use a permission key or { key, rows, owner, also, check }`,
    );
  }

  const entry: Readonly<Record<string, unknown>> = { ...value };

  for (const name of Object.keys(entry)) {
    if (!["key", "rows", "owner", "also", "check"].includes(name)) {
      throw new TypeError(
        `${where}.${name} is not an option. Options: key, rows, owner, also, check`,
      );
    }
  }

  const { key, rows, owner, also, check } = entry;

  if (also !== undefined && (typeof also !== "string" || also === "")) {
    throw new TypeError(`${where}.also must be a permission key`);
  }

  if (key !== undefined && (typeof key !== "string" || key === "")) {
    throw new TypeError(`${where}.key must be a permission key`);
  }

  if (rows !== undefined) {
    if (typeof rows !== "string" || !RESOURCE.test(rows)) {
      throw new TypeError(
        `${where}.rows must be the provider's SQL name of a resource, such as file_node`,
      );
    }

    if (key === undefined) {
      throw new TypeError(
        `${where}.rows needs the key the rows are granted for`,
      );
    }
  }

  if (owner !== undefined) {
    column(`${where}.owner`, owner);
  }

  if (
    check !== undefined &&
    (typeof check !== "string" || !CHECK_FUNCTION.test(check))
  ) {
    throw new TypeError(
      `${where}.check must be a schema-qualified function name, such as better_supabase.drive_node_writable`,
    );
  }

  if (key === undefined && owner === undefined && check === undefined) {
    throw new TypeError(`${where} needs a key, an owner column or a check`);
  }
}

/** The SQL call of a `check` function on `id` (quoted) of row `alias`. */
export function checkCall(check: string, id: string, alias = "s"): string {
  const [schema = "", name = ""] = check.split(".");

  return `${sqlIdent(schema)}.${sqlIdent(name)}(${alias}.${id})`;
}

/** `team`: `{ actions }` with at least one action name, on a type with a tenant. */
function checkTeam(
  where: string,
  entry: SubjectConfig,
  tenant: string | undefined,
): void {
  const team: unknown = entry.team;

  if (team === undefined) {
    return;
  }

  const actions: unknown = isRecord(team) ? team["actions"] : undefined;

  if (
    !Array.isArray(actions) ||
    actions.length === 0 ||
    actions.some((action) => typeof action !== "string" || !ACTION.test(action))
  ) {
    throw new TypeError(
      `${where}.team must be { actions: [...] } with at least one action name, such as ["read", "write"]`,
    );
  }

  if (tenant === undefined) {
    throw new TypeError(
      `${where}.team needs a tenant column: record team rows belong to the record's tenant`,
    );
  }
}

/** `auditReads`: a boolean, on a type with a tenant. */
function checkAuditReads(
  where: string,
  entry: SubjectConfig,
  tenant: string | undefined,
): void {
  const auditReads: unknown = entry.auditReads;

  if (auditReads === undefined) {
    return;
  }

  if (typeof auditReads !== "boolean") {
    throw new TypeError(`${where}.auditReads must be true or false`);
  }

  if (auditReads && tenant === undefined) {
    throw new TypeError(
      `${where}.auditReads needs a tenant column: read entries belong to the record's tenant`,
    );
  }
}

/** Whether some type in `config.recordTypes` logs its reads. */
export function logsSubjectReads(
  subjects: SubjectsConfig | undefined,
): boolean {
  return Object.values(subjects ?? {}).some(
    (subject) => subject.auditReads === true && subject.tenant !== false,
  );
}

/** The subjects with `auditReads: true`, whose reads land in the audit log. */
export function auditedSubjects(
  subjects: readonly RegisteredSubject[],
): readonly RegisteredSubject[] {
  return subjects.filter(
    (subject) =>
      subject.config.auditReads === true && subject.tenant !== undefined,
  );
}

/** The actions `subjects.<type>.team` grants to the record's team. */
export function teamActions(subject: RegisteredSubject): readonly string[] {
  return subject.tenant === undefined
    ? []
    : (subject.config.team?.actions ?? []);
}

/**
 * `config.recordTypes`, checked: every entry with its table split and quoted. A
 * subject without `tenant` gets the tenant column `naming` names
 * (`organization_id`, or `workspace_id` for
 * `blocks.memberships.names.organization: workspace`).
 */
export function registeredSubjects(
  subjects: SubjectsConfig,
  naming: EntityNames = tenantNames(),
): readonly RegisteredSubject[] {
  const idents = new Map<string, string>();

  for (const type of Object.keys(subjects)) {
    const other = idents.get(subjectTypeIdent(type));

    if (other !== undefined) {
      throw new TypeError(
        `subjects.${type}: "${type}" and "${other}" name the same SQL objects. Keep one of them.`,
      );
    }

    idents.set(subjectTypeIdent(type), type);
  }

  return Object.entries(subjects).map(([type, entry]) => {
    const where = `subjects.${type}`;

    if (!TYPE.test(type)) {
      throw new TypeError(
        `${where}: a subject type is lowercase letters, digits, hyphens and underscores, starting with a letter`,
      );
    }

    let schema: string;
    let table: string;

    try {
      [schema, table] = splitTable(entry.table);
    } catch {
      throw new TypeError(`${where}.table must be "table" or "schema.table"`);
    }

    column(`${where}.table`, schema);
    column(`${where}.table`, table);
    const id = column(`${where}.id`, entry.id ?? "id");

    if (entry.idType !== undefined && !ID_TYPE.test(entry.idType)) {
      throw new TypeError(
        `${where}.idType must be a type name such as uuid, text or bigint`,
      );
    }

    const tenant =
      entry.tenant === false
        ? undefined
        : column(
            `${where}.tenant`,
            entry.tenant ?? naming.rename("organization_id"),
          );

    if (entry.title !== undefined) {
      column(`${where}.title`, entry.title);
    }

    if (entry.deletedAt !== undefined) {
      column(`${where}.deletedAt`, entry.deletedAt);
    }

    const template = entry.template;

    if (typeof template === "string") {
      column(`${where}.template`, template);
    } else if (template !== undefined) {
      column(`${where}.template.column`, template.column);

      for (const [index, child] of (template.children ?? []).entries()) {
        column(
          `${where}.template.children[${String(index)}].column`,
          child.column,
        );

        if (
          typeof child.table !== "string" ||
          !/^[a-z_][a-z0-9_]{0,62}(\.[a-z_][a-z0-9_]{0,62})?$/.test(child.table)
        ) {
          throw new TypeError(
            `${where}.template.children[${String(index)}].table must be "table" or "schema.table"`,
          );
        }
      }
    }

    if (entry.url !== undefined) {
      for (const [, name] of entry.url.matchAll(PLACEHOLDER)) {
        column(`${where}.url {${name ?? ""}}`, name);
      }
    }

    for (const [action, value] of Object.entries(entry.permissions ?? {})) {
      checkPermission(`${where}.permissions.${action}`, action, value);
    }

    const readAccess: unknown = entry.readAccess;

    if (
      readAccess !== undefined &&
      readAccess !== "tenant" &&
      readAccess !== "record"
    ) {
      throw new TypeError(`${where}.readAccess must be "tenant" or "record"`);
    }

    checkTeam(where, entry, tenant);
    checkAuditReads(where, entry, tenant);

    if (
      tenant === undefined &&
      entry.scope === undefined &&
      Object.values(entry.permissions ?? {}).some(
        (value) => subjectPermissionKey(value) !== undefined,
      )
    ) {
      throw new TypeError(
        `${where}.permissions need a tenant column or a scope to check them in`,
      );
    }

    if (entry.rank !== undefined) {
      column(`${where}.rank.column`, entry.rank.column);

      if (entry.rank.group !== undefined) {
        column(`${where}.rank.group`, entry.rank.group);
      }
    }

    for (const name of [
      entry.search?.title,
      ...(entry.search?.body ?? []),
      entry.search?.description,
      entry.search?.exclude,
      ...(entry.search?.facets ?? []),
    ]) {
      if (name !== undefined) {
        column(`${where}.search`, name);
      }
    }

    checkSearchSources(`${where}.search`, entry);

    return {
      type,
      config: entry,
      schema,
      table,
      qualified: `${sqlIdent(schema)}.${sqlIdent(table)}`,
      id: sqlIdent(id),
      tenant: tenant === undefined ? undefined : sqlIdent(tenant),
    };
  });
}

/**
 * The tenant column of `table` (`schema.table`, or a table in `public`): the
 * `tenant` of the `config.recordTypes` entry for that table, else the tenant
 * column `naming` names. `undefined` when the entry says the table has no
 * tenant.
 */
export function tenantColumnOf(
  table: string,
  subjects: SubjectsConfig,
  naming: EntityNames = tenantNames(),
  fallback?: string,
): string | undefined {
  const qualify = (name: string): string =>
    name.includes(".") ? name : `public.${name}`;

  const entry = Object.values(subjects).find(
    (candidate) => qualify(candidate.table) === qualify(table),
  );

  if (entry?.tenant === false) {
    return undefined;
  }

  return entry?.tenant ?? fallback ?? naming.rename("organization_id");
}

/**
 * Every column a registry entry names, keyed by the config path that names it.
 * A subject without `tenant` gets the tenant column of `tenant`, the noun
 * `blocks.memberships.entities.organization` renames the tenant to.
 */
export function subjectColumns(
  entry: SubjectConfig,
  tenant?: string,
): readonly (readonly [path: string, column: string])[] {
  const columns: [string, string][] = [["id", entry.id ?? "id"]];

  if (entry.tenant !== false) {
    columns.push([
      "tenant",
      entry.tenant ?? tenantNames(tenant).rename("organization_id"),
    ]);
  }

  if (entry.title !== undefined) {
    columns.push(["title", entry.title]);
  }

  if (entry.deletedAt !== undefined) {
    columns.push(["deletedAt", entry.deletedAt]);
  }

  if (typeof entry.template === "string") {
    columns.push(["template", entry.template]);
  } else if (entry.template !== undefined) {
    columns.push(["template.column", entry.template.column]);
  }

  for (const [, name] of entry.url?.matchAll(PLACEHOLDER) ?? []) {
    if (name !== undefined) {
      columns.push([`url {${name}}`, name]);
    }
  }

  if (entry.rank !== undefined) {
    columns.push(["rank.column", entry.rank.column]);

    if (entry.rank.group !== undefined) {
      columns.push(["rank.group", entry.rank.group]);
    }
  }

  if (entry.search?.from === undefined) {
    if (entry.search?.title !== undefined) {
      columns.push(["search.title", entry.search.title]);
    }

    for (const name of entry.search?.body ?? []) {
      columns.push(["search.body", name]);
    }

    for (const name of entry.search?.facets ?? []) {
      columns.push(["search.facets", name]);
    }

    for (const key of ["description", "exclude"] as const) {
      const name = entry.search?.[key];

      if (name !== undefined) {
        columns.push([`search.${key}`, name]);
      }
    }
  }

  for (const watched of entry.search?.watch ?? []) {
    if (watched.via !== undefined) {
      columns.push(["search.watch.via", watched.via]);
    }
  }

  for (const [action, value] of Object.entries(entry.permissions ?? {})) {
    const owner = subjectPermissionOf(value)?.owner;

    if (owner !== undefined) {
      columns.push([`permissions.${action}.owner`, owner]);
    }
  }

  return columns;
}

/**
 * `s.<id> = <value>` on the id column's own type: the registry's `idType`, or
 * the column's type read from the table, so an index on the id column serves
 * the match. Text that is not a valid id matches no row.
 */
export function registeredIdMatches(
  subject: RegisteredSubject,
  value: string,
  alias = "s",
): string {
  return subject.config.idType === undefined
    ? `${alias}.${subject.id} = better_supabase.try_column_type(${value}, (null::${subject.qualified}).${subject.id})`
    : `${alias}.${subject.id} = (${value})::${subject.config.idType}`;
}

/** The `url` template as a SQL text expression over row `alias`. */
export function urlExpression(template: string, alias = "s"): string {
  const parts: string[] = [];
  let last = 0;

  for (const match of template.matchAll(PLACEHOLDER)) {
    const index = match.index;

    if (index > last) {
      parts.push(sqlString(template.slice(last, index)));
    }

    parts.push(`${alias}.${sqlIdent(match[1] ?? "")}::text`);
    last = index + match[0].length;
  }

  if (last < template.length) {
    parts.push(sqlString(template.slice(last)));
  }

  return parts.length === 0 ? "''" : parts.join(" || ");
}
