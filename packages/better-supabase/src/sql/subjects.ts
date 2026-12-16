import type {
  SubjectConfig,
  SubjectPermission,
} from "../config/types/subjects.ts";
import type { BlockSqlContext } from "./context.ts";
import type { BlockSqlAccessProvider } from "./module-types.ts";
import type { GuestAction } from "./scope.ts";

import { fillTemplate } from "../core/access-sql.ts";
import { isRecord } from "../core/guards.ts";
import {
  subjectPermissionKey,
  subjectPermissionOf,
} from "../core/subject-permission.ts";
import { SUBJECT_TYPE_PATTERN } from "../core/subject-type.ts";
import { sqlIdent, sqlString } from "../core/template.ts";
import { accessModel } from "./modules/permissions-model.ts";
import { quotedTable, splitTable } from "./shared.ts";
import { checkCall } from "./subject-registry.ts";

/**
 * One subject type a module's rows belong to (`on`): the table its ids point
 * at, and who may read it.
 */
export interface Subject {
  /** `schema.table`, or a table in `public`. */
  readonly table: string;
  /** Default `id`. */
  readonly id?: string;
  /**
   * The id column's type, such as `uuid` or `bigint`. With it, the stored text
   * id is cast to that type; without it, to the type the subject table's id
   * column has in the database. Either way the lookup uses the table's primary
   * key, and a stored id that is not a valid id matches no row.
   */
  readonly idType?: string;
  /**
   * Set when `idType` was inferred from the schema files rather than
   * configured: the comparison then casts only an id that has the type's shape,
   * so a malformed stored id reads as not found instead of raising. The
   * comparison stays outside the `case`, so the id column's index still serves
   * it.
   */
  readonly idInferred?: boolean;
  /**
   * The subject's tenant column, default `organization_id`. `false` for a
   * subject without a tenant (a user's own records), where the subject table's
   * policies alone decide, in modules that allow it.
   */
  readonly tenant?: string | false;
  /** A permission the caller also needs in the tenant, e.g. `projects.read`. */
  readonly permission?: string;
  /** Delete the module's rows for a subject when the subject row is deleted. */
  readonly cascade?: boolean;
  /**
   * The registered `permissions.read` when it grants per row (`rows`) or to an
   * owner column, so a read check runs the same grants as `can_subject`.
   */
  readonly read?: {
    readonly entry: SubjectPermission;
    readonly scope?: string;
  };
  /** The module's own keys, such as a bucket per subject. */
  readonly extra: Readonly<Record<string, unknown>>;
}

const BASE_KEYS = new Set([
  "table",
  "id",
  "idType",
  "tenant",
  "permission",
  "cascade",
]);

const ID_TYPE: RegExp = /^[a-z][a-z0-9_ ]{0,62}$/;

const UUID_PATTERN =
  "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$";

/** `s.<id> = <value>`, comparing on the id column's own type when it is known. */
export function subjectIdMatches(subject: Subject, value: string): string {
  const column = `s.${sqlIdent(subject.id ?? "id")}`;

  if (subject.idType === undefined) {
    return `${column} = better_supabase.try_column_type(${value}, (null::${quotedTable(subject.table)}).${sqlIdent(subject.id ?? "id")})`;
  }

  if (subject.idInferred === true && subject.idType === "uuid") {
    return `${column} = (case when ${value} ~* '${UUID_PATTERN}' then (${value})::uuid end)`;
  }

  const digits =
    subject.idType === "bigint" ? 18 : subject.idType === "integer" ? 9 : 4;

  return subject.idInferred === true
    ? `${column} = (case when ${value} ~ '^-?[0-9]{1,${String(digits)}}$' then (${value})::${subject.idType} end)`
    : `${column} = (${value})::${subject.idType}`;
}

/** The keys of a registry entry (`config.recordTypes.<type>`) a module reads. */
function fromRegistry(
  entry: SubjectConfig,
  extraKeys: readonly string[],
): Record<string, unknown> {
  const read = subjectPermissionKey(entry.permissions?.["read"]);

  return {
    table: entry.table,
    ...(entry.id !== undefined && { id: entry.id }),
    ...(entry.idType !== undefined && { idType: entry.idType }),
    ...(entry.tenant !== undefined && { tenant: entry.tenant }),
    ...(read !== undefined && { permission: read }),
    ...(entry.cascade === true && { cascade: true }),
    ...(entry.scope !== undefined &&
      extraKeys.includes("scope") && { scope: entry.scope }),
    ...(entry.deletedAt !== undefined &&
      extraKeys.includes("deletedAt") && { deletedAt: entry.deletedAt }),
    ...(entry.title !== undefined &&
      extraKeys.includes("title") && { title: entry.title }),
    ...(entry.held !== undefined &&
      extraKeys.includes("held") && { held: entry.held }),
    ...(entry.versions !== undefined &&
      extraKeys.includes("versions") && { versions: entry.versions }),
    ...(entry.readAccess !== undefined &&
      extraKeys.includes("readAccess") && { readAccess: entry.readAccess }),
    ...(entry.team !== undefined &&
      extraKeys.includes("team") && { team: entry.team }),
  };
}

/**
 * The module's subject entries before they are checked: the instance's `on` as
 * an object (entries for registered types merge onto the registry's), as a list
 * of registered type names, or, when unset, every registered type the module
 * can hold.
 */
function rawSubjects(
  ctx: BlockSqlContext,
  where: string,
  extraKeys: readonly string[],
  allow: {
    readonly tenantless?: boolean;
    readonly fallback?: boolean;
    readonly registryOnly?: boolean;
  },
): Record<string, unknown> {
  const registry = ctx.subjects;

  const raw = allow.registryOnly === true ? undefined : ctx.on;

  const tenantless = allow.tenantless === true;

  if (raw === undefined) {
    if (allow.fallback === false) {
      return {};
    }

    return Object.fromEntries(
      Object.entries(registry)
        .filter(([, entry]) => tenantless || entry.tenant !== false)
        .map(([type, entry]) => [type, fromRegistry(entry, extraKeys)]),
    );
  }

  if (Array.isArray(raw)) {
    if (raw.length === 0) {
      throw new TypeError(
        `${where}: list at least one config.recordTypes type, or pass an object of subject type to { table, ... }`,
      );
    }

    return Object.fromEntries(
      raw.map((type: unknown) => {
        if (typeof type !== "string" || !Object.hasOwn(registry, type)) {
          throw new TypeError(
            `${where}: "${String(type)}" is not a subject type in config.recordTypes. Types: ${Object.keys(registry).join(", ") || "none"}`,
          );
        }

        return [type, fromRegistry(registry[type]!, extraKeys)];
      }),
    );
  }

  if (!isRecord(raw)) {
    throw new TypeError(
      `${where}: pass a list of config.recordTypes types, or an object of subject type to { table, id?, tenant?, permission?, cascade? }`,
    );
  }

  return Object.fromEntries(
    Object.entries(raw).map(([type, entry]) => {
      const registered = Object.hasOwn(registry, type)
        ? registry[type]
        : undefined;

      return [
        type,
        registered && isRecord(entry)
          ? { ...fromRegistry(registered, extraKeys), ...entry }
          : entry,
      ];
    }),
  );
}

function withAlways(
  ctx: BlockSqlContext,
  raw: Record<string, unknown>,
  extraKeys: readonly string[],
  always: ((entry: SubjectConfig) => boolean) | undefined,
): Record<string, unknown> {
  if (always === undefined) {
    return raw;
  }

  const joined = Object.entries(ctx.subjects)
    .filter(([type, entry]) => !Object.hasOwn(raw, type) && always(entry))
    .map(([type, entry]) => [type, fromRegistry(entry, extraKeys)] as const);

  return { ...Object.fromEntries(joined), ...raw };
}

/**
 * The registered read entry of `entry` when it grants per row, to an owner or
 * through a check function, and `permission` (the subject's resolved key) is
 * still the registry's.
 */
function registeredRead(
  entry: SubjectConfig | undefined,
  permission: string | undefined,
): Subject["read"] {
  const read = subjectPermissionOf(entry?.permissions?.["read"]);

  if (
    read === undefined ||
    (read.rows === undefined &&
      read.owner === undefined &&
      read.also === undefined &&
      read.check === undefined) ||
    read.key !== permission
  ) {
    return undefined;
  }

  return {
    entry: read,
    ...(entry?.scope === undefined ? {} : { scope: entry.scope }),
  };
}

/**
 * `blocks.<instance>.on`: subject type to `{ table, id?, tenant?, permission?,
 * cascade? }` plus the `extra` keys the module reads, falling back to the
 * app-wide `config.recordTypes` registry.
 */
export function subjectsOption(
  ctx: BlockSqlContext,
  extraKeys: readonly string[] = [],
  allow: {
    readonly tenantless?: boolean;
    /** `false`: read the registry only for the types `on` names. */
    readonly fallback?: boolean;
    /** Every registered type, for a module that takes no `on`. */
    readonly registryOnly?: boolean;
    /**
     * Registered types this picks join the module's subjects even when `on`
     * lists others, such as app tables with `subject.versions` for the versions
     * block.
     */
    readonly always?: (entry: SubjectConfig) => boolean;
    /**
     * Record types other blocks contribute, as `on.<type>` entries, that join
     * the subjects when neither `on` nor the registry names them.
     */
    readonly joined?: Readonly<Record<string, Record<string, unknown>>>;
  } = {},
): readonly [string, Subject][] {
  const where = `blocks.${ctx.instance}.on`;

  const listed = withAlways(
    ctx,
    rawSubjects(ctx, where, extraKeys, allow),
    extraKeys,
    allow.always,
  );

  const raw = {
    ...Object.fromEntries(
      Object.entries(allow.joined ?? {}).filter(
        ([type]) => !Object.hasOwn(listed, type),
      ),
    ),
    ...listed,
  };

  return Object.entries(raw).map(([type, entry]): [string, Subject] => {
    if (!SUBJECT_TYPE_PATTERN.test(type)) {
      throw new TypeError(
        `${where}: "${type}" must be lowercase letters, digits, hyphens and underscores`,
      );
    }

    if (!isRecord(entry) || typeof entry["table"] !== "string") {
      throw new TypeError(`${where}.${type} needs a table`);
    }

    for (const key of Object.keys(entry)) {
      if (!BASE_KEYS.has(key) && !extraKeys.includes(key)) {
        throw new TypeError(
          `${where}.${type}.${key} is not an option. Options: ${[...BASE_KEYS, ...extraKeys].join(", ")}`,
        );
      }
    }

    const text = (key: string): string | undefined => {
      const value = entry[key];

      if (value === undefined) {
        return undefined;
      }

      if (typeof value !== "string") {
        throw new TypeError(`${where}.${type}.${key} must be a string`);
      }

      return value;
    };

    const cascade = entry["cascade"];

    if (cascade !== undefined && typeof cascade !== "boolean") {
      throw new TypeError(`${where}.${type}.cascade must be true or false`);
    }

    const id = text("id");
    const written = text("idType");

    const inferred =
      written === undefined ? inferredIdType(ctx, entry) : undefined;

    const idType = written ?? inferred;

    if (idType !== undefined && !ID_TYPE.test(idType)) {
      throw new TypeError(
        `${where}.${type}.idType must be a type name such as uuid, text or bigint`,
      );
    }

    const tenantless = entry["tenant"] === false;

    if (tenantless && allow.tenantless !== true) {
      throw new TypeError(
        `${where}.${type}.tenant can't be false: this module keeps a tenant on every row`,
      );
    }

    const tenant = tenantless ? false : text("tenant");
    const permission = text("permission");
    const read = registeredRead(ctx.subjects[type], permission);

    return [
      type,
      {
        table: text("table") ?? "",
        ...(id !== undefined && { id }),
        ...(idType !== undefined && { idType }),
        ...(inferred !== undefined && { idInferred: true }),
        ...(tenant !== undefined && { tenant }),
        ...(permission !== undefined && { permission }),
        ...(cascade === true && { cascade }),
        ...(read !== undefined && { read }),
        extra: Object.fromEntries(
          Object.entries(entry).filter(([key]) => extraKeys.includes(key)),
        ),
      },
    ];
  });
}

const INFERRED_TYPES = new Set(["uuid", "bigint", "integer", "smallint"]);

/**
 * The declared type of the subject's id column in the app's schema files, when
 * it is `uuid` or an integer type. A `text` id needs no cast.
 */
function inferredIdType(
  ctx: BlockSqlContext,
  entry: Readonly<Record<string, unknown>>,
): string | undefined {
  const table = entry["table"];

  if (typeof table !== "string") {
    return undefined;
  }

  const id = typeof entry["id"] === "string" ? entry["id"] : "id";

  const type =
    ctx.idTypes[table.includes(".") ? table : `public.${table}`]?.[id];

  return type !== undefined && INFERRED_TYPES.has(type) ? type : undefined;
}

/**
 * The record types `blocks.<instance>.on` allows, checked against
 * `config.recordTypes`, or `undefined` when `on` is unset and every registered
 * type is allowed.
 */
function allowedSubjectTypes(
  ctx: BlockSqlContext,
): readonly string[] | undefined {
  return ctx.on === undefined
    ? undefined
    : subjectsOption(ctx).map(([type]) => type);
}

/**
 * A PL/pgSQL `if` that fails with `hint` unless the text expression `type` is
 * one of the types `blocks.<instance>.on` allows; empty when `on` is unset.
 */
export function subjectTypeGuard(
  ctx: BlockSqlContext,
  type: string,
  hint: string,
  indent: string,
): string {
  const allowed = allowedSubjectTypes(ctx);

  if (allowed === undefined) {
    return "";
  }

  const list = allowed.map((each) => sqlString(each)).join(", ");

  return `\n${indent}if ${allowed.length === 0 ? "true" : `${type} is null or ${type} not in (${list})`} then
${indent}  raise exception 'blocks.${ctx.instance}.on does not allow this record type'
${indent}    using errcode = '22023', hint = '${hint}';
${indent}end if;`;
}

/**
 * `blocks.<instance>.on` keyed by record type: a list gives each type empty
 * settings, and unset gives none.
 */
export function onSettings(
  ctx: BlockSqlContext,
): Readonly<Record<string, unknown>> {
  const on = ctx.on;

  if (on === undefined) {
    return {};
  }

  if (Array.isArray(on)) {
    return Object.fromEntries(
      on.map((type: unknown): [string, object] => [String(type), {}]),
    );
  }

  if (!isRecord(on)) {
    throw new TypeError(
      `blocks.${ctx.instance}.on must be a list of record types or an object keyed by record type`,
    );
  }

  return on;
}

export const qualifiedTable = (table: string): string => quotedTable(table);

const COLUMN_NAME = /^[a-z_][a-z0-9_]*$/;

/**
 * One adopted table a subject carries (`on.<type>.<key>`), so a module can
 * write per-entity link or history tables instead of one polymorphic table. ADR 0018.
 */
export interface SubjectTableBinding {
  readonly type: string;
  readonly key: string;
  readonly schema: string;
  readonly table: string;
  readonly qualified: string;
  /** Logical column to the physical name the adopted table uses. */
  readonly columns: Readonly<Record<string, string>>;
}

/**
 * `on.<type>.<key>` as `{ table, <column>... }`. Undefined when the subject
 * doesn't set it (the module's polymorphic table is used). `columns` are
 * required; `optional` may be omitted.
 */
function subjectTableBinding(
  ctx: BlockSqlContext,
  type: string,
  subject: Subject,
  key: string,
  spec: {
    readonly columns: readonly string[];
    readonly optional?: readonly string[];
  },
): SubjectTableBinding | undefined {
  const raw = subject.extra[key];

  if (raw === undefined) {
    return undefined;
  }

  const where = `blocks.${ctx.instance}.on.${type}.${key}`;

  if (!isRecord(raw) || typeof raw["table"] !== "string") {
    throw new TypeError(`${where} needs { table, ${spec.columns.join(", ")} }`);
  }

  let schema: string;
  let table: string;

  try {
    [schema, table] = splitTable(raw["table"]);
  } catch {
    throw new TypeError(`${where}.table must be "table" or "schema.table"`);
  }

  if (!COLUMN_NAME.test(schema) || !COLUMN_NAME.test(table)) {
    throw new TypeError(`${where}.table must be "table" or "schema.table"`);
  }

  const columns: Record<string, string> = {};
  const optional = new Set(spec.optional);
  const known = new Set([...spec.columns, ...optional, "table"]);

  for (const name of Object.keys(raw)) {
    if (!known.has(name)) {
      throw new TypeError(
        `${where}.${name} is not a column. Columns: ${[...spec.columns, ...optional].join(", ")}`,
      );
    }
  }

  for (const name of spec.columns) {
    const value = raw[name];

    if (typeof value !== "string" || !COLUMN_NAME.test(value)) {
      throw new TypeError(`${where}.${name} must be a column name`);
    }

    columns[name] = value;
  }

  for (const name of optional) {
    const value = raw[name];

    if (value === undefined) {
      continue;
    }

    if (typeof value !== "string" || !COLUMN_NAME.test(value)) {
      throw new TypeError(`${where}.${name} must be a column name`);
    }

    columns[name] = value;
  }

  return {
    type,
    key,
    schema,
    table,
    qualified: `${sqlIdent(schema)}.${sqlIdent(table)}`,
    columns,
  };
}

/**
 * Every subject table binding `key` declares, for the column checks over app
 * tables.
 */
export function subjectTableBindings(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
  key: string,
  spec: {
    readonly columns: readonly string[];
    readonly optional?: readonly string[];
  },
): readonly SubjectTableBinding[] {
  return subjects.flatMap(([type, subject]) => {
    const binding = subjectTableBinding(ctx, type, subject, key, spec);

    return binding === undefined ? [] : [binding];
  });
}

/**
 * The grants of a registered `permissions.read` with `rows`, `owner`, `also` or
 * `check` on subject row `s`, as `can_subject` runs them: the key in the tenant
 * (and on the subject's scope), the provider's row grants for it, and the owner
 * column, or-ed, then `also` and `check` on top.
 */
function recordGrant(
  ctx: Pick<BlockSqlContext, "scope" | "can" | "providerRowsWith">,
  where: string,
  subject: Subject,
  tenant: string,
  asSet = false,
): string {
  const { entry, scope } = subject.read!;

  // A tenant column in a policy is checked as a set; a parameter, per call.
  const tenantCan = (key: string): string =>
    asSet ? ctx.scope.check(tenant, key) : ctx.scope.can(tenant, key);

  const id = `s.${sqlIdent(subject.id ?? "id")}::text`;
  const parts: string[] = [];

  if (entry.key !== undefined) {
    parts.push(tenantCan(sqlString(entry.key)));

    if (scope !== undefined) {
      parts.push(ctx.can(scope, id, sqlString(entry.key)));
    }

    if (entry.rows !== undefined) {
      if (ctx.providerRowsWith === undefined) {
        throw new TypeError(
          `${where}.rows needs blocks.permissions.model "provider" and an authorization provider with functions.rowsWith`,
        );
      }

      parts.push(
        `${id} in (select r.id::text from ${fillTemplate(
          "authorization.functions.rowsWith",
          ctx.providerRowsWith,
          {
            resource: entry.rows,
            permission: sqlString(entry.key),
            ids: `array[${id}]`,
          },
        )} as r(id))`,
      );
    }
  }

  if (entry.owner !== undefined) {
    parts.push(`s.${sqlIdent(entry.owner)} = auth.uid()`);
  }

  const any =
    parts.length === 0
      ? undefined
      : parts.length === 1
        ? parts[0]!
        : `(${parts.join(" or ")})`;

  const checked =
    entry.check === undefined
      ? undefined
      : `coalesce(${checkCall(entry.check, sqlIdent(subject.id ?? "id"))}, false)`;

  const granted =
    any === undefined
      ? checked!
      : checked === undefined
        ? any
        : `(${any} and ${checked})`;

  if (entry.also === undefined) {
    return granted;
  }

  const also = [
    tenantCan(sqlString(entry.also)),
    ...(scope === undefined ? [] : [ctx.can(scope, id, sqlString(entry.also))]),
  ];

  return `((${also.join(" or ")}) and ${granted})`;
}

/**
 * The permission each type of `subjects` is read under when nothing but the key
 * decides beyond the row itself: a tenant type with a `permission`, no record
 * grants (`read`) and no record team. These keys can be checked as a set per
 * statement, apart from the per-row lookup of the subject.
 */
export function gatedSubjectKeys(
  subjects: readonly (readonly [string, Subject])[],
  team?: (type: string, id: string) => string | undefined,
): ReadonlyMap<string, string> {
  return new Map(
    subjects.flatMap(([type, subject]) =>
      subject.tenant !== false &&
      subject.read === undefined &&
      subject.permission &&
      team?.(type, "") === undefined
        ? [[type, subject.permission] as const]
        : [],
    ),
  );
}

/**
 * Whether the caller may read the subject `type`/`id` in `tenant`: its row is
 * visible to them (the subject table's own policies apply) and they hold its
 * permission. `true` without `subjects`, `false` for an unlisted type.
 */
export function subjectReadable(
  ctx: Pick<BlockSqlContext, "scope" | "naming" | "can" | "providerRowsWith">,
  subjects: readonly (readonly [string, Subject])[],
  args: { readonly type: string; readonly id: string; readonly tenant: string },
  options: {
    /**
     * Also require the subject row to be live: its `deletedAt` column (read
     * with the `deletedAt` extra key) is null.
     */
    readonly live?: boolean;
    /**
     * Also let in a guest granted `read` on the record (ADR 0070), whom the
     * subject table's policies and the tenant permission don't.
     */
    readonly guest?: boolean;
    /**
     * `args.tenant` is a column of the table the check guards (a policy), so
     * the tenant permission is checked as a set, not once per row.
     */
    readonly tenantColumn?: boolean;
    /**
     * What a type outside `subjects` answers, instead of false: a call to a
     * plpgsql function that binds late, for a subject table a later module
     * creates. Without `subjects` it is the whole answer.
     */
    readonly fallback?: string;
    /**
     * The check that the caller is on the record team of `type`/`id` (text),
     * for a type whose team holds the read action; or-ed with the permission,
     * as `can_subject` does.
     */
    readonly team?: (type: string, id: string) => string | undefined;
    /**
     * Types whose permission the caller checks as a set outside this expression
     * (`gatedSubjectKeys`), so their branch tests only the row.
     */
    readonly gated?: ReadonlySet<string>;
    /**
     * Return plpgsql statements, one `return` per type, not an expression, so a
     * function plans only the branch it runs. Needs no `guest`.
     */
    readonly statements?: boolean;
    /**
     * A boolean expression that is true for the service role, which holds no
     * permission of the tenant. It then passes on the row alone: the record
     * still has to exist in `args.tenant`.
     */
    readonly service?: string;
  } = {},
): string {
  if (subjects.length === 0) {
    return options.fallback ?? "true";
  }

  const orService = (check: string): string =>
    options.service === undefined ? check : `(${options.service} or ${check})`;

  const asSet = options.tenantColumn === true;

  const guest =
    options.guest === true
      ? ctx.scope.guest(args.tenant, args.type, args.id, "read")
      : "false";

  const branches = subjects.map(([type, subject]) => {
    const deletedAt = subject.extra["deletedAt"];

    const live =
      options.live === true && typeof deletedAt === "string"
        ? ` and s.${sqlIdent(deletedAt)} is null`
        : "";

    if (subject.tenant === false) {
      return [
        type,
        `exists (select 1 from ${qualifiedTable(subject.table)} s where ${subjectIdMatches(subject, args.id)}${live})`,
      ] as const;
    }

    const member = options.team?.(type, args.id);

    const recordRead =
      subject.read === undefined
        ? undefined
        : recordGrant(
            ctx,
            `records.${type}.permissions.read`,
            subject,
            args.tenant,
            asSet,
          );

    const granted =
      recordRead === undefined
        ? ""
        : ` and ${orService(member === undefined ? recordRead : `(${recordRead} or ${member})`)}`;

    const key =
      subject.read === undefined &&
      subject.permission &&
      options.gated?.has(type) !== true
        ? asSet
          ? ctx.scope.check(args.tenant, sqlString(subject.permission))
          : ctx.scope.can(args.tenant, sqlString(subject.permission))
        : undefined;

    const held =
      key === undefined
        ? member
        : member === undefined
          ? key
          : `(${key} or ${member})`;

    const extra =
      subject.read === undefined && held !== undefined
        ? ` and ${orService(held)}`
        : "";

    return [
      type,
      `exists (select 1 from ${qualifiedTable(subject.table)} s where ${subjectIdMatches(subject, args.id)} and ${ctx.scope.eq(`s.${sqlIdent(subject.tenant ?? ctx.naming.rename("organization_id"))}`, args.tenant)}${live}${granted})${extra}`,
    ] as const;
  });

  const otherwise = options.fallback ?? "false";

  if (options.statements === true) {
    return `case ${args.type}\n${branches
      .map(
        ([type, expr]) =>
          `    when ${sqlString(type)} then return coalesce(${expr}, false);`,
      )
      .join(
        "\n",
      )}\n    else return coalesce(${otherwise}, false);\n  end case;`;
  }

  const readable = `case ${args.type}\n${branches
    .map(([type, expr]) => `    when ${sqlString(type)} then ${expr}`)
    .join("\n")}\n    else ${otherwise}\n  end`;

  return guest === "false" ? readable : `(${guest} or ${readable})`;
}

/**
 * Whether the caller may take `action` on subject `type`/`id`, for each of
 * `subjects` whose `config.recordTypes` entry declares it (the first of
 * `actions` it declares): `can_subject(type, id, action)` as the caller, so a
 * key, the provider's per-row grants and an owner column all count. Other types
 * pass. `undefined` when no subject declares one of `actions` or the `subjects`
 * module isn't installed, so the module's own check stays as it was; a module
 * that uses it lists `subjects` in `integrates`.
 */
export function subjectActionCheck(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
  args: { readonly type: string; readonly id: string },
  actions: readonly string[],
): string | undefined {
  const declared = subjects.flatMap(([type]) => {
    const permissions = ctx.subjects[type]?.permissions ?? {};
    const action = actions.find((name) => Object.hasOwn(permissions, name));

    return action === undefined ? [] : [[type, action] as const];
  });

  if (declared.length === 0 || !ctx.installed("subjects")) {
    return undefined;
  }

  const canSubject = ctx.of("subjects").fn("can_subject");

  return `(case ${args.type}\n${declared
    .map(
      ([type, action]) =>
        `    when ${sqlString(type)} then coalesce(${canSubject}(${args.type}, ${args.id}, ${sqlString(action)}), false)`,
    )
    .join("\n")}\n    else true\n  end)`;
}

/** `check` and `extra` (from `subjectActionCheck`), or `check` alone. */
export const andSubjectAction = (
  check: string,
  extra: string | undefined,
): string => (extra === undefined ? check : `(${check}) and ${extra}`);

/**
 * What a cascade deletes. A function receives `tenantAnd(alias, column)`, the
 * tenant predicate for a statement, so the delete reads a tenant-led subject
 * index; it only gets the predicate for a subject that has a tenant.
 */
export type CascadeRemove =
  | string
  | ((tenantAnd: (alias: string, column: string) => string) => string);

/**
 * A `CascadeRemove` that deletes a table's rows for the deleted subject, and
 * scopes them to its tenant column when it has one.
 */
const deleteBySubject =
  (
    table: string,
    columns: { type: string; id: string; tenant?: string | undefined },
  ): CascadeRemove =>
  (tenantAnd) =>
    `delete from ${table} x where x.${columns.type} = v_type and x.${columns.id} = v_id${columns.tenant === undefined ? "" : tenantAnd("x", columns.tenant)};`;

/**
 * `subjectCascades` for a module table with the logical columns `subjectType`,
 * `subjectId` and, when it has one, `tenant`.
 */
export function tableCascades(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
  table: string,
): string {
  const tenanted = ctx.has(table, "tenant");

  const remove = deleteBySubject(ctx.table(table), {
    type: ctx.col(table, "subjectType"),
    id: ctx.col(table, "subjectId"),
    tenant: tenanted ? ctx.col(table, "tenant") : undefined,
  });

  return subjectCascades(ctx, subjects, remove, { tenant: tenanted });
}

/**
 * `after delete` triggers on the subject tables with `cascade: true` that
 * delete the module's rows for the deleted subject. `remove` is the SQL that
 * deletes them, with `v_type` and `v_id` (text) in scope. With `tenant: true`,
 * `v_tenant` (text) holds the subject row's tenant, or null for a subject with
 * `tenant: false`. A `remove` function then runs twice: with the tenant
 * predicate when the subject has a tenant, and without it when it has none.
 */
export function subjectCascades(
  ctx: BlockSqlContext,
  subjects: readonly (readonly [string, Subject])[],
  remove: CascadeRemove,
  options: { readonly tenant?: boolean } = {},
): string {
  const cascading = subjects.filter(([, subject]) => subject.cascade);

  if (cascading.length === 0) {
    return "";
  }

  const name = `${ctx.module.replaceAll("-", "_")}_subject_deleted`;

  const removalFor = (tenanted: boolean): string =>
    typeof remove === "string"
      ? remove
      : tenanted
        ? `if v_tenant is null then
    ${remove(() => "")}
  else
    ${remove((alias, column) => ` and ${alias}.${column} = v_tenant::${ctx.idType}`)}
  end if;`
        : remove(() => "");

  // One function per subject type reads the key columns straight off `old`:
  // to_jsonb(old) ->> column costs about 3 microseconds a row, which a bulk
  // delete pays once per cascading module (ADR 0610).
  const blocks = cascading.map(([type, subject]) => {
    const fnName = `${name}_${type.replaceAll("-", "_")}`;

    if (fnName.length > 63) {
      throw new TypeError(
        `${ctx.module}: the cascade function for subject type "${type}" would be ${String(fnName.length)} characters; Postgres allows 63. Shorten the type.`,
      );
    }

    const fn = ctx.fn(fnName);

    const trigger = sqlIdent(
      `bsb_${ctx.module.replaceAll("-", "_")}_${type}_cascade`.slice(0, 63),
    );

    const table = qualifiedTable(subject.table);

    const tenantColumn =
      options.tenant === true && subject.tenant !== false
        ? (subject.tenant ?? ctx.naming.rename("organization_id"))
        : undefined;

    const tenantVariable =
      options.tenant === true
        ? `\n  v_tenant text := ${tenantColumn === undefined ? "null" : `old.${sqlIdent(tenantColumn)}::text`};`
        : "";

    return `create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_type text := ${sqlString(type)};
  v_id text := old.${sqlIdent(subject.id ?? "id")}::text;${tenantVariable}
begin
  ${removalFor(tenantColumn !== undefined)}
  return null;
end;
$$;
revoke execute on function ${fn}() from public, anon, authenticated;

drop trigger if exists ${trigger} on ${table};
create trigger ${trigger}
  after delete on ${table}
  for each row execute function ${fn}();`;
  });

  return `
-- on with cascade: deleting a subject row deletes its ${ctx.module} rows.
${blocks.join("\n\n")}
`;
}

/** The permission checks of a module whose rows belong to subjects. */
export interface SubjectAccess<A extends string> {
  /**
   * Whether the caller holds the action's key for a row of subject `type` and
   * `id` in `tenant`: in the tenant, or on the subject record itself when its
   * type sets `scope`. One `can()` call per row, for functions. A guest granted
   * the action's guest action on the record passes too.
   */
  canOn(tenant: string, type: string, id: string, action: A): string;
  /**
   * The policy form of `canOn`: one `tenant_ids_with` (or provider `idsWith`)
   * set per key, each computed once per statement.
   */
  memberOn(tenant: string, type: string, id: string, action: A): string;
  /** The action's key for subject `type`, as a SQL expression. */
  keyFor(type: string, action: A): string;
}

/**
 * The checks for `on.<type>.permissions` (a key per action in place of the
 * module's) and `on.<type>.scope` (a scope the authorization provider declares,
 * whose ids are the subject ids, so a grant on the record counts as well as one
 * on the tenant).
 */
export function subjectAccess<A extends string>(
  ctx: BlockSqlContext,
  options: {
    readonly subjects: readonly (readonly [string, Subject])[];
    readonly actions: readonly A[];
    /** The module's key for an action, as a SQL literal. */
    readonly permission: (action: A) => string;
    readonly provider: BlockSqlAccessProvider | undefined;
    /**
     * The guest action each module action needs (ADR 0070): a guest granted it
     * on the record passes the check without being a member.
     */
    readonly guest?: Partial<Readonly<Record<A, GuestAction>>>;
  },
): SubjectAccess<A> {
  const { subjects, actions, permission, provider } = options;
  const where = `blocks.${ctx.instance}.on`;
  const allowed: ReadonlySet<string> = new Set(actions);

  const entries = subjects.map(([type, subject]) => {
    const keys = new Map<string, string>();
    const rows = new Map<string, SubjectPermission>();
    const raw = subject.extra["permissions"];

    // `read` in the registry is the subject's own read key (`subject.permission`), not this module's action.
    for (const [key, entry] of Object.entries(
      ctx.subjects[type]?.permissions ?? {},
    )) {
      if (key === "read" || !allowed.has(key)) {
        continue;
      }

      const value = subjectPermissionKey(entry);
      const parts = subjectPermissionOf(entry);

      if (value !== undefined && value.length > 0) {
        keys.set(key, value);
      }

      if (parts !== undefined && grantsPerRow(parts)) {
        rows.set(key, parts);
      }
    }

    if (raw !== undefined) {
      if (!isRecord(raw)) {
        throw new TypeError(
          `${where}.${type}.permissions must be { ${actions.map((action) => `${action}?`).join(", ")} }`,
        );
      }

      for (const [key, value] of Object.entries(raw)) {
        if (
          !allowed.has(key) ||
          typeof value !== "string" ||
          value.length === 0
        ) {
          throw new TypeError(
            `${where}.${type}.permissions.${key}: use ${actions.slice(0, -1).join(", ")} and ${actions.at(-1) ?? ""} with a permission key`,
          );
        }

        keys.set(key, value);
        rows.delete(key);
      }
    }

    return {
      type,
      subject,
      keys,
      rows,
      scope: subjectScope(ctx, provider, type, subject),
    };
  });

  const keyed = (action: A) =>
    entries.flatMap((entry) => {
      const key = entry.keys.get(action);
      const row = entry.rows.get(action);

      return key === undefined && entry.scope === undefined && row === undefined
        ? []
        : [
            {
              type: entry.type,
              subject: entry.subject,
              key: key === undefined ? permission(action) : sqlString(key),
              row,
              scope: entry.scope,
            },
          ];
    });

  // A registered action that grants per row, to an owner or through a check
  // runs on the subject row, so an own or team grant counts as it does in
  // can_subject; a tenant key alone would miss it.
  const onRow = (
    entry: ReturnType<typeof keyed>[number],
    tenant: string,
    id: string,
    asSet: boolean,
  ): string | undefined => {
    if (entry.row === undefined) {
      return undefined;
    }

    const subject: Subject = {
      ...entry.subject,
      read: {
        entry: entry.row,
        ...(ctx.subjects[entry.type]?.scope === undefined
          ? {}
          : { scope: ctx.subjects[entry.type]!.scope! }),
      },
    };

    const tenantMatch =
      subject.tenant === false
        ? ""
        : ` and ${ctx.scope.eq(`s.${sqlIdent(subject.tenant ?? ctx.naming.rename("organization_id"))}`, tenant)}`;

    return `exists (select 1 from ${qualifiedTable(subject.table)} s where ${subjectIdMatches(subject, id)}${tenantMatch} and ${recordGrant(ctx, `records.${entry.type}.permissions`, subject, tenant, asSet)})`;
  };

  const onRecord = (
    scope: string | undefined,
    id: string,
    key: string,
  ): string =>
    scope === undefined || provider === undefined
      ? ""
      : ` or ${id} in (select t.id::text from ${fillTemplate(
          `${where} scope ${scope}`,
          provider.functions.idsWith,
          { permission: key, scope },
        )} as t(id))`;

  const branches = (
    action: A,
    tenant: string,
    type: string,
    id: string,
    check: (key: string) => string,
    asSet: boolean,
  ): string => {
    const list = keyed(action);

    const parts = list.map(
      (entry) =>
        `(${type} = ${sqlString(entry.type)} and (${onRow(entry, tenant, id, asSet) ?? check(entry.key)}${onRecord(entry.scope, id, entry.key)}))`,
    );

    parts.push(
      `(not coalesce(${type} in (${list.map((entry) => sqlString(entry.type)).join(", ")}), false) and ${check(permission(action))})`,
    );

    return `(${parts.join(" or ")})`;
  };

  const scoped = entries.some(
    (entry) => entry.scope !== undefined || entry.rows.size > 0,
  );

  const can = (tenant: string, key: string): string =>
    ctx.can("tenant", tenant, key);

  const orGuest = (
    sql: string,
    tenant: string,
    type: string,
    id: string,
    action: A,
  ): string => {
    const as = options.guest?.[action];

    const check =
      as === undefined ? "false" : ctx.scope.guest(tenant, type, id, as);

    return check === "false" ? sql : `(${sql} or ${check})`;
  };

  const member = (tenant: string, type: string, id: string, action: A) => {
    const list = keyed(action);

    if (list.length === 0) {
      return can(tenant, permission(action));
    }

    if (scoped) {
      return branches(
        action,
        tenant,
        type,
        id,
        (key) => can(tenant, key),
        false,
      );
    }

    const cases = list.map(
      (entry) => `when ${sqlString(entry.type)} then ${entry.key}`,
    );

    return ctx.scope.can(
      tenant,
      `case ${type} ${cases.join(" ")} else ${permission(action)} end`,
    );
  };

  return {
    canOn(tenant, type, id, action) {
      return orGuest(
        member(tenant, type, id, action),
        tenant,
        type,
        id,
        action,
      );
    },
    memberOn(tenant, type, id, action) {
      const check =
        keyed(action).length === 0
          ? ctx.scope.check(tenant, permission(action))
          : branches(
              action,
              tenant,
              type,
              id,
              (key) => ctx.scope.check(tenant, key),
              true,
            );

      return orGuest(check, tenant, type, id, action);
    },
    keyFor(type, action) {
      const cases = entries.flatMap((entry) => {
        const key = entry.keys.get(action);

        return key === undefined
          ? []
          : [`when ${sqlString(entry.type)} then ${sqlString(key)}`];
      });

      return cases.length === 0
        ? permission(action)
        : `case ${type} ${cases.join(" ")} else ${permission(action)} end`;
    },
  };
}

/**
 * Whether a registered permission grants per row, to an owner or through a
 * check.
 */
const grantsPerRow = (entry: SubjectPermission): boolean =>
  entry.rows !== undefined ||
  entry.owner !== undefined ||
  entry.check !== undefined;

/** `on.<type>.scope`, checked against the provider's scopes. */
function subjectScope(
  ctx: BlockSqlContext,
  provider: BlockSqlAccessProvider | undefined,
  type: string,
  subject: Subject,
): string | undefined {
  const scope = subject.extra["scope"];

  if (scope === undefined) {
    return undefined;
  }

  const where = `blocks.${ctx.instance}.on.${type}.scope`;

  if (typeof scope !== "string") {
    throw new TypeError(`${where} must be the name of a provider scope`);
  }

  if (accessModel(ctx) !== "provider" || provider === undefined) {
    throw new TypeError(
      `${where} needs blocks.permissions.model "provider" and an authorization provider that declares the scope`,
    );
  }

  if (scope === provider.scope || !(provider.scopes ?? []).includes(scope)) {
    throw new TypeError(
      `${where}: "${scope}" is not a scope ${provider.name} declares below its tenant scope "${provider.scope}". Scopes: ${(provider.scopes ?? []).filter((name) => name !== provider.scope).join(", ") || "none"}`,
    );
  }

  return scope;
}

/**
 * Whether the caller may read the subject row `alias` points at through its
 * `subject_type` and `subject_id` columns: `can_subject(..., 'read')`, so a
 * record team (`subjects.<type>.team`) counts. For read policies of blocks that
 * render after `subjects` and list it in `requires`.
 */
export function subjectRowReadable(
  ctx: Pick<BlockSqlContext, "installed" | "of">,
  alias: string,
  columns: { readonly type?: string; readonly id?: string } = {},
): string {
  if (!ctx.installed("subjects")) {
    throw new TypeError(
      "subjectRowReadable needs the subjects block: add it to the module's requires",
    );
  }

  const type = `${alias}.${sqlIdent(columns.type ?? "subject_type")}`;
  const id = `${alias}.${sqlIdent(columns.id ?? "subject_id")}`;

  return `coalesce(${ctx.of("subjects").fn("can_subject")}(${type}, ${id}::text, 'read'), false)`;
}
