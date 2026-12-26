import type { RelationsEvents } from "../../blocks/relations/events.ts";
import type { RelationKindOptions } from "../../blocks/relations/options.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { Subject } from "../subjects.ts";

import { sqlString } from "../../core/template.ts";
import { uniqueContributions } from "../contributions.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  columnsObject,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  lockTable,
  schemaPreamble,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { subjectMergeHandler } from "../subject-merge-sql.ts";
import {
  qualifiedTable,
  subjectCascades,
  subjectReadable,
  subjectsOption,
} from "../subjects.ts";
import { OPERATIONS } from "./permissions-model.ts";

/** The kinds `options.kinds` falls back to. */
const DEFAULT_RELATION_KINDS: Readonly<Record<string, RelationKindOptions>> = {
  blocks: { inverse: "blocked_by", acyclic: true },
  parent: { inverse: "children", cardinality: "one", acyclic: true },
  relates: { symmetric: true },
  created_from: { inverse: "converted_to", cardinality: "one", acyclic: true },
};

/** The aggregates `rollup` accepts. */
const RELATION_ROLLUPS = ["count", "sum", "avg", "min", "max"] as const;

const NAME: RegExp = /^[a-z][a-z0-9_]{0,62}$/;
const MAX_DATA_BYTES = 8192;
const MAX_DEPTH = 100;
const MAX_EDGES = 10_000;

const EVENTS: BlockSqlEvents<RelationsEvents> = {
  "subject.linked": {
    subject: "subjects",
    payload: [
      "organizationId",
      "id",
      "kind",
      "subjectType",
      "subjectId",
      "targetType",
      "targetId",
    ],
  },
  "subject.unlinked": {
    subject: "subjects",
    payload: [
      "organizationId",
      "id",
      "kind",
      "subjectType",
      "subjectId",
      "targetType",
      "targetId",
    ],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    relation: { table: "relations", singular: "relation", primary: true },
  },
  events: EVENTS,
  hooks: ["before_relation_link", "after_relation_link"],
  options: ["kinds"],
  tables: {
    relations: {
      name: "relations",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        kind: "kind",
        sourceType: "source_type",
        sourceId: "source_id",
        targetType: "target_type",
        targetId: "target_id",
        data: "data",
        createdBy: "created_by",
        createdAt: "created_at",
      },
    },
  },
};

/** One `{ source, target }` entry of a kind's `types`. */
interface KindTypePair {
  /** Subject types allowed at the stored source end; undefined is any. */
  readonly sourceTypes: readonly string[] | undefined;
  /** Subject types allowed at the stored target end; undefined is any. */
  readonly targetTypes: readonly string[] | undefined;
}

interface ResolvedKind {
  readonly name: string;
  readonly inverse: string | undefined;
  readonly acyclic: boolean;
  readonly single: boolean;
  readonly symmetric: boolean;
  /** The pairs of subject types `link` accepts; empty is any pair. */
  readonly pairs: readonly KindTypePair[];
  /** The kind's own permission keys; undefined is the block's key. */
  readonly read: string | undefined;
  readonly manage: string | undefined;
  /** The contributing block's check of a link's data. */
  readonly data: ((data: string) => string) | undefined;
}

const KIND_OPTIONS = [
  "inverse",
  "acyclic",
  "cardinality",
  "symmetric",
  "types",
  "permissions",
];

const KIND_PERMISSIONS = ["read", "manage"] as const;

/** `types.source` or `types.target` of a kind, checked. */
function typeList(
  where: string,
  value: unknown,
): readonly string[] | undefined {
  if (value === undefined) {
    return undefined;
  }

  const list: unknown[] = Array.isArray(value) ? value : [];

  const types = list.filter(
    (type): type is string => typeof type === "string" && NAME.test(type),
  );

  if (types.length === 0 || types.length !== list.length) {
    throw new TypeError(
      `${where} must be a non-empty list of subject types (lowercase letters, digits and underscores)`,
    );
  }

  return types;
}

/** One `{ source, target }` entry of a kind's `types`, checked. */
function kindTypePair(where: string, value: unknown): KindTypePair {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(
      `${where} must be an object with source and target, or a list of them`,
    );
  }

  const entry = new Map<string, unknown>(Object.entries(value));

  for (const key of entry.keys()) {
    if (key !== "source" && key !== "target") {
      throw new TypeError(
        `${where}.${key} is not an option. Options: source, target`,
      );
    }
  }

  return {
    sourceTypes: typeList(`${where}.source`, entry.get("source")),
    targetTypes: typeList(`${where}.target`, entry.get("target")),
  };
}

/**
 * `types` of a kind, checked: one `{ source, target }` entry, or a non-empty
 * list of them that each allow their own pair.
 */
function kindTypes(where: string, value: unknown): readonly KindTypePair[] {
  if (value === undefined) {
    return [];
  }

  if (!Array.isArray(value)) {
    return [kindTypePair(where, value)];
  }

  if (value.length === 0) {
    throw new TypeError(
      `${where} must be an object with source and target, or a non-empty list of them`,
    );
  }

  return value.map((raw: unknown, index) => {
    const at = `${where}[${String(index)}]`;
    const pair = kindTypePair(at, raw);

    if (pair.sourceTypes === undefined && pair.targetTypes === undefined) {
      throw new TypeError(`${at} must name source, target or both`);
    }

    return pair;
  });
}

/** `permissions` of a kind, checked: `read` and `manage` keys, both optional. */
function kindPermissions(
  where: string,
  value: unknown,
): Pick<ResolvedKind, "read" | "manage"> {
  if (value === undefined) {
    return { read: undefined, manage: undefined };
  }

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${where} must be an object with read and manage`);
  }

  const entry = new Map<string, unknown>(Object.entries(value));

  for (const key of entry.keys()) {
    if (!KIND_PERMISSIONS.some((name) => name === key)) {
      throw new TypeError(
        `${where}.${key} is not an option. Options: ${KIND_PERMISSIONS.join(", ")}`,
      );
    }
  }

  const keyOf = (name: string): string | undefined => {
    const key = entry.get(name);

    if (key !== undefined && (typeof key !== "string" || key.trim() === "")) {
      throw new TypeError(`${where}.${name} must be a permission key`);
    }

    return key;
  };

  return { read: keyOf("read"), manage: keyOf("manage") };
}

/** The names of the kinds that name their own `action` key, by that key. */
function kindsByKey(
  kinds: readonly ResolvedKind[],
  action: "read" | "manage",
): ReadonlyMap<string, readonly string[]> {
  const byKey = new Map<string, string[]>();

  for (const kind of kinds) {
    const key = kind[action];

    if (key !== undefined) {
      byKey.set(key, [...(byKey.get(key) ?? []), kind.name]);
    }
  }

  return byKey;
}

/**
 * The select policy: a link is visible with its kind's read key. A stored kind
 * the config no longer declares, or that another block writes itself, needs the
 * block's key.
 */
function readableLinks(
  ctx: BlockSqlContext,
  kinds: readonly ResolvedKind[],
  columns: { readonly tenant: string; readonly kind: string },
  read: string,
): string {
  const byKey = kindsByKey(kinds, "read");

  const holds = (permission: string): string =>
    ctx.scope.check(columns.tenant, permission);

  if (byKey.size === 0) {
    return holds(read);
  }

  const list = (names: readonly string[]): string =>
    names.map((name) => sqlString(name)).join(", ");

  return [
    `(${columns.kind} not in (${list([...byKey.values()].flat())}) and ${holds(read)})`,
    ...[...byKey].map(
      ([key, names]) =>
        `(${columns.kind} in (${list(names)}) and ${holds(sqlString(key))})`,
    ),
  ].join(" or ");
}

/** Whether the caller may link and unlink records with the kind in `v_kind`. */
function manageable(
  ctx: BlockSqlContext,
  kinds: readonly ResolvedKind[],
  tenant: string,
  manage: string,
): string {
  const byKey = kindsByKey(kinds, "manage");

  if (byKey.size === 0) {
    return ctx.scope.can(tenant, manage);
  }

  const branches = [...byKey].map(
    ([key, names]) =>
      `when v_kind in (${names.map((name) => sqlString(name)).join(", ")}) then ${ctx.scope.can(tenant, sqlString(key))}`,
  );

  return `(case ${branches.join(" ")} else ${ctx.scope.can(tenant, manage)} end)`;
}

/**
 * `options.kinds` (or the defaults), then the kinds other blocks contribute
 * that the app doesn't name, checked: names, inverses that clash, and symmetric
 * kinds without direction.
 */
function relationKinds(ctx: BlockSqlContext): readonly ResolvedKind[] {
  const where = "blocks.relations.options.kinds";
  const raw: unknown = ctx.option("kinds") ?? DEFAULT_RELATION_KINDS;

  if (typeof raw !== "object" || raw === null || Array.isArray(raw)) {
    throw new TypeError(`${where} must be an object of kind name to options`);
  }

  const own = new Map<string, unknown>(Object.entries(raw));

  const contributions = uniqueContributions(
    "relations",
    ctx.contributions("relations"),
    (contribution) => contribution.kind,
  ).filter((contribution) => !own.has(contribution.kind));

  const contributed = contributions.map(
    ({ kind, data: _data, ...entry }) => [kind, entry] as const,
  );

  const checks = new Map(
    contributions.map((contribution) => [contribution.kind, contribution.data]),
  );

  const kinds: ResolvedKind[] = [];
  const names = new Set<string>();

  const claim = (name: string): void => {
    if (!NAME.test(name)) {
      throw new TypeError(
        `${where}: "${name}" must be lowercase letters, digits and underscores`,
      );
    }

    if (names.has(name)) {
      throw new TypeError(`${where}: "${name}" is named twice`);
    }

    names.add(name);
  };

  for (const [name, value] of [...own, ...contributed]) {
    claim(name);

    if (typeof value !== "object" || value === null || Array.isArray(value)) {
      throw new TypeError(`${where}.${name} must be an object`);
    }

    const entry = new Map<string, unknown>(Object.entries(value));

    for (const key of entry.keys()) {
      if (!KIND_OPTIONS.includes(key)) {
        throw new TypeError(
          `${where}.${name}.${key} is not an option. Options: ${KIND_OPTIONS.join(", ")}`,
        );
      }
    }

    const inverse = entry.get("inverse");

    if (inverse !== undefined && typeof inverse !== "string") {
      throw new TypeError(`${where}.${name}.inverse must be a string`);
    }

    const cardinality = entry.get("cardinality") ?? "many";

    if (cardinality !== "one" && cardinality !== "many") {
      throw new TypeError(`${where}.${name}.cardinality must be one or many`);
    }

    const symmetric = entry.get("symmetric") === true;

    if (symmetric && (inverse !== undefined || cardinality === "one")) {
      throw new TypeError(
        `${where}.${name}: a symmetric kind has no inverse and no cardinality`,
      );
    }

    if (inverse !== undefined) {
      claim(inverse);
    }

    kinds.push({
      name,
      inverse,
      acyclic: entry.get("acyclic") === true,
      single: cardinality === "one",
      symmetric,
      pairs: kindTypes(`${where}.${name}.types`, entry.get("types")),
      ...kindPermissions(
        `${where}.${name}.permissions`,
        entry.get("permissions"),
      ),
      data: checks.get(name),
    });
  }

  return kinds;
}

/**
 * The checks `link` runs on the stored ends of each kind that names its subject
 * types. A symmetric kind accepts either order, and a list of pairs accepts any
 * one of them.
 */
function typeChecks(kinds: readonly ResolvedKind[]): string {
  const within = (
    column: string,
    types: readonly string[] | undefined,
  ): string | undefined =>
    types === undefined
      ? undefined
      : `${column} in (${types.map((type) => sqlString(type)).join(", ")})`;

  const both = (source: string, target: string, pair: KindTypePair): string =>
    [within(source, pair.sourceTypes), within(target, pair.targetTypes)]
      .filter((part) => part !== undefined)
      .join(" and ");

  const allowedBy = (kind: ResolvedKind, pair: KindTypePair): string => {
    const forward = both("v_source_type", "v_target_type", pair);

    return kind.symmetric
      ? `(${forward}) or (${both("v_target_type", "v_source_type", pair)})`
      : forward;
  };

  return kinds
    .filter((kind) =>
      kind.pairs.some(
        (pair) =>
          pair.sourceTypes !== undefined || pair.targetTypes !== undefined,
      ),
    )
    .map((kind) => {
      const parts = kind.pairs.map((pair) => allowedBy(kind, pair));

      const allowed =
        parts.length === 1
          ? parts.join("")
          : parts.map((part) => `(${part})`).join(" or ");

      return `
  if v_kind = ${sqlString(kind.name)} and not (${allowed}) then
    ${fail("RELATION_TYPE_NOT_ALLOWED", `this kind of link doesn't accept these record types`, "22023")}
  end if;`;
    })
    .join("");
}

/** The checks `link` runs on the data it stores, for kinds that check it. */
function dataChecks(kinds: readonly ResolvedKind[], data: string): string {
  return kinds
    .flatMap((kind) =>
      kind.data === undefined
        ? []
        : [
            `
    if v_kind = ${sqlString(kind.name)} and not coalesce(${kind.data(data)}, false) then
      ${fail("RELATION_DATA_INVALID", "this kind of link doesn't accept this data", "22023")}
    end if;`,
          ],
    )
    .join("");
}

/** A `values` list of every name a caller may pass, with the kind it stands for. */
function kindTable(kinds: readonly ResolvedKind[]): string {
  const rows = kinds.flatMap((kind) => {
    const flags = `${String(kind.acyclic)}, ${String(kind.single)}, ${String(kind.symmetric)}`;
    const own = `(${sqlString(kind.name)}, ${sqlString(kind.name)}, false, ${flags}, ${sqlString(kind.inverse ?? kind.name)})`;

    return kind.inverse === undefined
      ? [own]
      : [
          own,
          `(${sqlString(kind.inverse)}, ${sqlString(kind.name)}, true, ${flags}, ${sqlString(kind.name)})`,
        ];
  });

  return `(values ${rows.join(", ")}) as k(name, canonical, inverted, acyclic, single, both_ways, opposite)`;
}

/** Subject type to table, id column and id type, for `rollup`. */
function subjectTables(list: readonly (readonly [string, Subject])[]): string {
  if (list.length === 0) {
    return "";
  }

  return list
    .map(
      ([type, subject]) =>
        `    when ${sqlString(type)} then v_table := ${sqlString(qualifiedTable(subject.table))}; v_id_col := ${sqlString(subject.id ?? "id")}; v_tenant_col := ${subject.tenant === false ? "null" : sqlString(subject.tenant ?? "organization_id")};`,
    )
    .join("\n");
}

/**
 * The columns your schema files add, added to a managed relations table. The
 * keys `relations_of` returns next to them are reserved.
 */
const extrasOf = (ctx: BlockSqlContext) =>
  ctx.extraColumns("relations", [
    "direction",
    "type",
    "other_type",
    "other_id",
  ]);

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const extras = extrasOf(ctx);
  const relations = ctx.table("relations");
  const c = (column: string): string => ctx.col("relations", column);

  const [id, tenant, kind, sourceType, sourceId, targetType, targetId, data] = [
    c("id"),
    c("tenant"),
    c("kind"),
    c("sourceType"),
    c("sourceId"),
    c("targetType"),
    c("targetId"),
    c("data"),
  ];

  const createdBy = c("createdBy");
  const createdAt = c("createdAt");
  const read = ctx.permission("read", OPERATIONS["relations.read"]);
  const manage = ctx.permission("manage", OPERATIONS["relations.manage"]);
  const kinds = relationKinds(ctx);
  const list = subjectsOption(ctx);
  const kindsOf = kindTable(kinds);
  const fn = (value: string): string => ctx.fn(value);

  const readable = (prefix: string, type: string, idValue: string): string =>
    subjectReadable(
      ctx,
      list,
      { type, id: idValue, tenant: `${prefix}.tenant` },
      { service: "v_service" },
    );

  const tables = ctx.manages
    ? `create table if not exists ${relations} (
  ${id} uuid primary key default gen_random_uuid(),
  ${tenant} ${ctx.idType} not null,
  ${kind} text not null,
  ${sourceType} text not null,
  ${sourceId} text not null,
  ${targetType} text not null,
  ${targetId} text not null,
  ${data} jsonb not null default '{}'::jsonb check (jsonb_typeof(${data}) = 'object' and pg_column_size(${data}) <= ${String(MAX_DATA_BYTES)}),
  ${createdBy} uuid,
  ${createdAt} timestamptz not null default now(),
  unique (${tenant}, ${kind}, ${sourceType}, ${sourceId}, ${targetType}, ${targetId}),
  check (not (${sourceType} = ${targetType} and ${sourceId} = ${targetId}))
);
create index if not exists ${ctx.naming.rename("relations_target_idx")} on ${relations} (${tenant}, ${targetType}, ${targetId}, ${kind});
create index if not exists ${ctx.naming.rename("relations_source_idx")} on ${relations} (${tenant}, ${sourceType}, ${sourceId}, ${kind});
create index if not exists ${ctx.naming.rename("relations_source_lookup_idx")} on ${relations} (${sourceType}, ${sourceId}, ${kind});
create index if not exists ${ctx.naming.rename("relations_target_lookup_idx")} on ${relations} (${targetType}, ${targetId}, ${kind});
${lockTable(relations, { read: true })}
`
    : "";

  const cascades = subjectCascades(
    ctx,
    list,
    (tenantAnd) =>
      `delete from ${relations} x
  where ((x.${sourceType} = v_type and x.${sourceId} = v_id)
     or (x.${targetType} = v_type and x.${targetId} = v_id))${tenantAnd("x", tenant)};`,
    { tenant: true },
  );

  const symmetric = kinds
    .filter((k) => k.symmetric)
    .map((k) => sqlString(k.name));

  // A merge points drop's relations at keep: a relation between the two goes,
  // a symmetric kind keeps its smaller end first, and a relation keep already
  // has goes instead of turning into a duplicate.
  const merges = subjectMergeHandler(
    ctx,
    list,
    `declare
      v_row record;
      v_st text; v_si text; v_tt text; v_ti text;
    begin
      for v_row in
        select x.${id} as id, x.${tenant}::text as tenant, x.${kind} as kind, x.${sourceType} as st, x.${sourceId} as si, x.${targetType} as tt, x.${targetId} as ti
        from ${relations} x
        where (x.${sourceType} = v_type and x.${sourceId} = v_drop) or (x.${targetType} = v_type and x.${targetId} = v_drop)
        for update
      loop
        v_st := v_row.st; v_tt := v_row.tt;
        v_si := case when v_row.st = v_type and v_row.si = v_drop then v_keep else v_row.si end;
        v_ti := case when v_row.tt = v_type and v_row.ti = v_drop then v_keep else v_row.ti end;${
          symmetric.length === 0
            ? ""
            : `
        if v_row.kind in (${symmetric.join(", ")}) and (v_st, v_si) > (v_tt, v_ti) then
          select v_tt, v_ti, v_st, v_si into v_st, v_si, v_tt, v_ti;
        end if;`
        }
        if (v_st = v_tt and v_si = v_ti) or exists (
          select 1 from ${relations} y
          where y.${id} <> v_row.id and y.${tenant}::text = v_row.tenant and y.${kind} = v_row.kind
            and y.${sourceType} = v_st and y.${sourceId} = v_si and y.${targetType} = v_tt and y.${targetId} = v_ti
        ) then
          delete from ${relations} y where y.${id} = v_row.id;
        else
          update ${relations} y set ${sourceType} = v_st, ${sourceId} = v_si, ${targetType} = v_tt, ${targetId} = v_ti
          where y.${id} = v_row.id;
        end if;
      end loop;
    end;`,
  );

  // Puts (source, target) in the stored direction: an inverse name swaps the
  // ends, and a symmetric kind stores the smaller end first.
  const canonical = (prefix: string): string => `
  select k.canonical, k.inverted, k.acyclic, k.single, k.both_ways
    into v_kind, v_inverted, v_acyclic, v_single, v_symmetric
    from ${kindsOf} where k.name = ${prefix}.kind;
  if v_kind is null then
    ${fail("RELATION_KIND_UNKNOWN", "unknown relation kind", "22023")}
  end if;
  if v_inverted then
    v_source_type := ${prefix}.target_type; v_source_id := ${prefix}.target_id;
    v_target_type := ${prefix}.source_type; v_target_id := ${prefix}.source_id;
  else
    v_source_type := ${prefix}.source_type; v_source_id := ${prefix}.source_id;
    v_target_type := ${prefix}.target_type; v_target_id := ${prefix}.target_id;
  end if;
  if v_symmetric and (v_source_type, v_source_id) > (v_target_type, v_target_id) then
    select v_target_type, v_target_id, v_source_type, v_source_id
      into v_source_type, v_source_id, v_target_type, v_target_id;
  end if;`;

  const canonicalVars = `  v_kind text;
  v_inverted boolean;
  v_acyclic boolean;
  v_single boolean;
  v_symmetric boolean;
  v_source_type text;
  v_source_id text;
  v_target_type text;
  v_target_id text;`;

  const event = (
    type: "subject.linked" | "subject.unlinked",
    idValue: string,
    tenantValue: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${tenantValue}, 'id', ${idValue}, 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_target_type, 'targetId', v_target_id)`,
      subject: `'subjects/' || v_source_type || '/' || v_source_id`,
      tenant: tenantValue,
      audit: false,
    });

  const tableCase = subjectTables(list);

  return `${schemaPreamble(ctx)}
${tables}
${renderPolicy(makePolicy({ table: relations, name: ctx.naming.rename("relations_read"), command: "select", roles: ["authenticated"], using: readableLinks(ctx, kinds, { tenant, kind }, read) }), { target: relations })}

-- Links two subjects. An inverse name (blocked_by) stores the link from the
-- other end. Acyclic kinds take an advisory lock per tenant and kind, then
-- refuse a link whose target already reaches its source.
${extraFieldsArg(extras).drop(fn("link"), `${ctx.idType}, text, text, text, text, text, jsonb`)}
create or replace function ${fn("link")}(tenant ${ctx.idType}, kind text, source_type text, source_id text, target_type text, target_id text, data jsonb${extraFieldsArg(extras).param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
${canonicalVars}
  v_service constant boolean := coalesce(auth.role() = 'service_role', false);
  v_id uuid;
  v_created boolean := false;
  v_previous jsonb;
  v_replaced jsonb;
  v_old ${relations};
begin
${canonical("link")}
  if not (v_service or ${manageable(ctx, kinds, "link.tenant", manage)}) then
    ${fail("RELATION_FORBIDDEN", "not allowed to link records")}
  end if;
  if link.data is not null and jsonb_typeof(link.data) <> 'object' then
    ${fail("RELATION_INVALID", "data must be an object", "22023")}
  end if;
  if link.source_type = link.target_type and link.source_id = link.target_id then
    ${fail("RELATION_SELF", "a record can't link to itself", "22023")}
  end if;${typeChecks(kinds)}
  if not (${readable("link", "link.source_type", "link.source_id")})
     or not (${readable("link", "link.target_type", "link.target_id")}) then
    ${fail("RELATION_SUBJECT_FORBIDDEN", "not allowed to link these records")}
  end if;
  ${ctx.hook("before_relation_link", [
    [ctx.idType, "link.tenant"],
    ["text", "v_kind"],
    ["text", "v_source_type"],
    ["text", "v_source_id"],
    ["text", "v_target_type"],
    ["text", "v_target_id"],
  ])}
  if v_acyclic or v_single then
    perform pg_advisory_xact_lock(hashtext(link.tenant::text || ':relation:' || v_kind));
  end if;
  select ${id}, ${data} into v_id, v_previous from ${relations}
    where ${tenant} = link.tenant and ${kind} = v_kind
      and ${sourceType} = v_source_type and ${sourceId} = v_source_id
      and ${targetType} = v_target_type and ${targetId} = v_target_id;
  if v_id is null then${dataChecks(kinds, "coalesce(link.data, '{}'::jsonb)")}
    if v_acyclic and exists (
      with recursive reach(t, i, depth) as (
        select v_target_type, v_target_id, 0
        union
        select r.${targetType}, r.${targetId}, reach.depth + 1
        from ${relations} r join reach
          on r.${sourceType} = reach.t and r.${sourceId} = reach.i
        where r.${tenant} = link.tenant and r.${kind} = v_kind and reach.depth < ${String(MAX_DEPTH * 10)}
      )
      select 1 from reach where t = v_source_type and i = v_source_id
    ) then
      ${fail("RELATION_CYCLE", "this link would create a cycle", "23514")}
    end if;
    if v_single then
      delete from ${relations}
        where ${tenant} = link.tenant and ${kind} = v_kind
          and ${sourceType} = v_source_type and ${sourceId} = v_source_id
        returning * into v_old;
      if v_old.${id} is not null then
        v_replaced := jsonb_build_object('targetType', v_old.${targetType}, 'targetId', v_old.${targetId}, 'data', v_old.${data});
        ${ctx.record({
          type: "subject.unlinked",
          payload: `jsonb_build_object('organizationId', link.tenant, 'id', v_old.${id}, 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_old.${targetType}, 'targetId', v_old.${targetId})`,
          subject: `'subjects/' || v_source_type || '/' || v_source_id`,
          tenant: "link.tenant",
          audit: false,
        })}
      end if;
    end if;
    insert into ${relations} (${tenant}, ${kind}, ${sourceType}, ${sourceId}, ${targetType}, ${targetId}, ${data}, ${createdBy})
    values (link.tenant, v_kind, v_source_type, v_source_id, v_target_type, v_target_id, coalesce(link.data, '{}'::jsonb), auth.uid())
    returning ${id} into v_id;
    v_created := true;
    ${event("subject.linked", "v_id", "link.tenant")}
  elsif link.data is not null then${dataChecks(kinds, "link.data")}
    update ${relations} set ${data} = link.data where ${id} = v_id;
  end if;${writeExtraColumns(relations, extras, "link.fields", `x.${id} = v_id`)}
  ${ctx.hook("after_relation_link", [["uuid", "v_id"]])}
  return jsonb_build_object(
    'id', v_id, 'kind', v_kind, 'created', v_created,
    'sourceType', v_source_type, 'sourceId', v_source_id,
    'targetType', v_target_type, 'targetId', v_target_id,
    'previousData', case when v_created then null else v_previous end,
    'replaced', v_replaced${
      extras.length === 0
        ? ""
        : `,
    'fields', (select ${columnsObject(
      "r",
      extras.map((extra) => extra.name),
    )} from ${relations} r where r.${id} = v_id)`
    });
end;
$$;
${userGrant(`${fn("link")}(${ctx.idType}, text, text, text, text, text, jsonb${extraFieldsArg(extras).type})`)}

create or replace function ${fn("unlink")}(tenant ${ctx.idType}, kind text, source_type text, source_id text, target_type text, target_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
${canonicalVars}
  v_service constant boolean := coalesce(auth.role() = 'service_role', false);
  v_old ${relations};
begin
${canonical("unlink")}
  if not (v_service or ${manageable(ctx, kinds, "unlink.tenant", manage)}) then
    ${fail("RELATION_FORBIDDEN", "not allowed to unlink records")}
  end if;
  if not (${readable("unlink", "unlink.source_type", "unlink.source_id")})
     or not (${readable("unlink", "unlink.target_type", "unlink.target_id")}) then
    ${fail("RELATION_SUBJECT_FORBIDDEN", "not allowed to unlink these records")}
  end if;
  delete from ${relations}
    where ${tenant} = unlink.tenant and ${kind} = v_kind
      and ${sourceType} = v_source_type and ${sourceId} = v_source_id
      and ${targetType} = v_target_type and ${targetId} = v_target_id
    returning * into v_old;
  if v_old.${id} is null then
    return jsonb_build_object('removed', false, 'data', null);
  end if;
  ${event("subject.unlinked", `v_old.${id}`, "unlink.tenant")}
  return jsonb_build_object('removed', true, 'data', v_old.${data});
end;
$$;
${userGrant(`${fn("unlink")}(${ctx.idType}, text, text, text, text, text)`)}

-- A subject's links in both directions, each named from the subject's side.
create or replace function ${fn("relations_of")}(tenant ${ctx.idType}, subject_type text, subject_id text, kind text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', e.id, 'kind', n.seen, 'direction', e.direction,
    'type', e.other_type, 'subjectId', e.other_id,
    'data', e.data, 'createdAt', e.created_at${extras.length === 0 ? "" : ", 'fields', e.fields"}
  ) order by n.seen, e.created_at, e.id), '[]'::jsonb)
  from (
    select r.${id} as id, r.${kind} as canonical, 'out' as direction,
      r.${targetType} as other_type, r.${targetId} as other_id, r.${data} as data, r.${createdAt} as created_at${
        extras.length === 0
          ? ""
          : `, ${columnsObject(
              "r",
              extras.map((extra) => extra.name),
            )} as fields`
      }
    from ${relations} r
    where r.${tenant} = relations_of.tenant and r.${sourceType} = relations_of.subject_type and r.${sourceId} = relations_of.subject_id
    union all
    select r.${id}, r.${kind}, 'in', r.${sourceType}, r.${sourceId}, r.${data}, r.${createdAt}${
      extras.length === 0
        ? ""
        : `, ${columnsObject(
            "r",
            extras.map((extra) => extra.name),
          )}`
    }
    from ${relations} r
    where r.${tenant} = relations_of.tenant and r.${targetType} = relations_of.subject_type and r.${targetId} = relations_of.subject_id
  ) e
  cross join lateral (
    select case when e.direction = 'in' and not k.both_ways then k.opposite else k.canonical end as seen
    from ${kindsOf}
    where k.name = e.canonical
  ) n
  where relations_of.kind is null or n.seen = relations_of.kind
$$;
${userGrant(`${fn("relations_of")}(${ctx.idType}, text, text, text)`)}

-- Every link of one kind in a tenant, for a Gantt chart or a tree.
create or replace function ${fn("relations_by_kind")}(tenant ${ctx.idType}, kind text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', r.${id}, 'kind', r.${kind},
    'sourceType', r.${sourceType}, 'sourceId', r.${sourceId},
    'targetType', r.${targetType}, 'targetId', r.${targetId},
    'data', r.${data}${extraFieldsJson("r", extras)}
  ) order by r.${createdAt}, r.${id}), '[]'::jsonb)
  from (
    select * from ${relations} r
    where r.${tenant} = relations_by_kind.tenant
      and r.${kind} = (select k.canonical from ${kindsOf} where k.name = relations_by_kind.kind)
    order by r.${createdAt}, r.${id}
    limit ${String(MAX_EDGES)}
  ) r
$$;
${userGrant(`${fn("relations_by_kind")}(${ctx.idType}, text)`)}

-- Every record a subject reaches through links of one kind, with its depth.
-- up follows source to target (a parent's parents); down follows target to source.
create or replace function ${fn("relation_walk")}(tenant ${ctx.idType}, kind text, subject_type text, subject_id text, up boolean, max_depth integer)
returns table (type text, id text, depth integer)
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_kind text;
  v_inverted boolean;
  v_up boolean;
begin
  select k.canonical, k.inverted into v_kind, v_inverted from ${kindsOf} where k.name = relation_walk.kind;
  if v_kind is null then
    ${fail("RELATION_KIND_UNKNOWN", "unknown relation kind", "22023")}
  end if;
  v_up := relation_walk.up <> v_inverted;
  return query
  with recursive walk(t, i, d) as (
    select relation_walk.subject_type, relation_walk.subject_id, 0
    union
    select case when v_up then r.${targetType} else r.${sourceType} end,
      case when v_up then r.${targetId} else r.${sourceId} end,
      walk.d + 1
    from ${relations} r join walk on (
      case when v_up then r.${sourceType} = walk.t and r.${sourceId} = walk.i
      else r.${targetType} = walk.t and r.${targetId} = walk.i end)
    where r.${tenant} = relation_walk.tenant and r.${kind} = v_kind
      and walk.d < least(coalesce(relation_walk.max_depth, ${String(MAX_DEPTH)}), ${String(MAX_DEPTH)})
  )
  select w.t, w.i, min(w.d)::integer from walk w where w.d > 0
  group by w.t, w.i
  order by min(w.d), w.t, w.i;
end;
$$;
${userGrant(`${fn("relation_walk")}(${ctx.idType}, text, text, text, boolean, integer)`)}

create or replace function ${fn("ancestors")}(tenant ${ctx.idType}, kind text, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('type', w.type, 'id', w.id, 'depth', w.depth) order by w.depth, w.type, w.id), '[]'::jsonb)
  from ${fn("relation_walk")}(ancestors.tenant, ancestors.kind, ancestors.subject_type, ancestors.subject_id, true, null) w
$$;
${userGrant(`${fn("ancestors")}(${ctx.idType}, text, text, text)`)}

create or replace function ${fn("descendants")}(tenant ${ctx.idType}, kind text, subject_type text, subject_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('type', w.type, 'id', w.id, 'depth', w.depth) order by w.depth, w.type, w.id), '[]'::jsonb)
  from ${fn("relation_walk")}(descendants.tenant, descendants.kind, descendants.subject_type, descendants.subject_id, false, null) w
$$;
${userGrant(`${fn("descendants")}(${ctx.idType}, text, text, text)`)}

-- The record of into_type an origin was already converted into: the source
-- of a created_from link whose target is the origin. Conversions call it
-- first, so converting the same deal twice returns the first quote.
create or replace function ${fn("converted_into")}(tenant ${ctx.idType}, origin_type text, origin_id text, into_type text)
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select r.${sourceId}
  from ${relations} r
  where r.${tenant} = converted_into.tenant
    and r.${kind} = (select k.canonical from ${kindsOf} where k.name = 'created_from')
    and r.${targetType} = converted_into.origin_type and r.${targetId} = converted_into.origin_id
    and r.${sourceType} = converted_into.into_type
  order by r.${createdAt}, r.${id}
  limit 1
$$;
${userGrant(`${fn("converted_into")}(${ctx.idType}, text, text, text)`)}

-- Aggregates a column over a subject's descendants of one type, such as the
-- sum of estimates under an epic. Runs as the caller, so the subject table's
-- policies decide which rows count. agg is count, sum, avg, min or max.
create or replace function ${fn("relation_rollup")}(tenant ${ctx.idType}, kind text, subject_type text, subject_id text, of_type text, column_name text, agg text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_table text;
  v_id_col text;
  v_tenant_col text;
  v_ids text[];
  v_result jsonb;
begin
  if relation_rollup.agg is null or relation_rollup.agg not in (${RELATION_ROLLUPS.map((agg) => `'${agg}'`).join(", ")}) then
    ${fail("RELATION_ROLLUP_INVALID", "agg must be count, sum, avg, min or max", "22023")}
  end if;
  if relation_rollup.agg <> 'count' and relation_rollup.column_name is null then
    ${fail("RELATION_ROLLUP_INVALID", "this aggregate needs a column", "22023")}
  end if;
  ${
    tableCase === ""
      ? ""
      : `case relation_rollup.of_type
${tableCase}
    else null;
  end case;`
  }
  if v_table is null then
    ${fail("RELATION_SUBJECT_UNKNOWN", "this subject type has no table", "22023")}
  end if;
  select array_agg(w.id) into v_ids
  from ${fn("relation_walk")}(relation_rollup.tenant, relation_rollup.kind, relation_rollup.subject_type, relation_rollup.subject_id, false, null) w
  where w.type = relation_rollup.of_type;
  execute format(
    'select to_jsonb(%s) from %s s where s.%I::text = any ($1)%s',
    case when relation_rollup.agg = 'count' and relation_rollup.column_name is null then 'count(*)'
      else format('%s(s.%I)', relation_rollup.agg, relation_rollup.column_name) end,
    v_table,
    v_id_col,
    case when v_tenant_col is null then '' else format(' and s.%I = $2', v_tenant_col) end
  ) into v_result using coalesce(v_ids, '{}'::text[]), relation_rollup.tenant;
  return v_result;
end;
$$;
${userGrant(`${fn("relation_rollup")}(${ctx.idType}, text, text, text, text, text, text)`)}
${cascades}${merges}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "link",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "text",
        "text",
        "jsonb",
        ...extraFieldsArg(extrasOf(ctx)).contract,
      ],
      returns: "jsonb",
    },
    {
      name: "unlink",
      args: ["{id}", "text", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "relations_of",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    { name: "relations_by_kind", args: ["{id}", "text"], returns: "jsonb" },
    {
      name: "ancestors",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "descendants",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "converted_into",
      args: ["{id}", "text", "text", "text"],
      returns: "text",
    },
    {
      name: "relation_rollup",
      args: ["{id}", "text", "text", "text", "text", "text", "text"],
      returns: "jsonb",
    },
  ];
}

/**
 * The keys `options.kinds` names, for the provider and catalog checks. The
 * block that contributes a kind reports that kind's keys itself.
 */
function ownKindKeys(
  ctx: BlockSqlContext,
): ReturnType<NonNullable<BlockSqlDefinition["permissionKeys"]>> {
  const own = Object.keys(ctx.option("kinds") ?? {});

  return relationKinds(ctx)
    .filter((kind) => own.includes(kind.name))
    .flatMap((kind) =>
      KIND_PERMISSIONS.flatMap((action) => {
        const key = kind[action];

        return key === undefined
          ? []
          : [
              {
                action: `kinds.${kind.name}.${action}`,
                key,
                scope: "tenant" as const,
                setting: `blocks.relations.options.kinds.${kind.name}.permissions.${action}`,
              },
            ];
      }),
    );
}

const CONTRIBUTES: BlockContributes = {
  "bulk-actions": (own) => [
    {
      name: "relations.link",
      run: `perform ${own.fn("link")}(bulk_row.tenant, bulk_row.args ->> 'kind', bulk_row.subject_type, bulk_row.subject_id, bulk_row.args ->> 'targetType', bulk_row.args ->> 'targetId', bulk_row.args -> 'data');`,
    },
  ],
};

export const RELATIONS: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "relations",
  scopes: ["tenant"],
  title: "Relations",
  description:
    "Typed links between subjects (blocks, parent, relates, or your own kinds), with inverse names, cycle checks, one-target kinds, walks and rollups.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
  permissionKeys: ownKindKeys,
};
