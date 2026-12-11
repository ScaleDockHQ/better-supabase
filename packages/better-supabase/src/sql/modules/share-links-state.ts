import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { asColumnType, tryColumnType } from "../column-type.ts";
import { subjectTenant } from "../subject-check-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";

/**
 * The share-links block's per-user state (stars and last opened) as the modules
 * that write and read it see it: `share-links` itself, `drive` and `search`. By
 * default the table keys a row by subject type, subject id and user. With
 * `options.stateSubjectType` it is an app table of one subject type with no
 * subject type column, such as a `file_node_user_state` keyed by node and user;
 * a row of another type is then never stored.
 */
export interface UserState {
  readonly table: string;
  /** A logical state column, quoted. */
  readonly col: (column: string) => string;
  /** The one subject type of the table, with `options.stateSubjectType`. */
  readonly fixedType: string | undefined;
  /** The subject type of row `alias`, as text. */
  readonly typeOf: (alias: string) => string;
  /** The subject id of row `alias`, as text. */
  readonly idOf: (alias: string) => string;
  /** Whether row `alias` is the subject of `type` and `id` (text expressions). */
  readonly is: (alias: string, type: string, id: string) => string;
  /**
   * PL/pgSQL that stores the caller's state of `type` and `id`: inserts
   * `values` (logical column to SQL) and on a conflict runs `update` (a `set`
   * list that may read the old row as `alias`, default `st`). A type the table
   * does not hold stores nothing. Callers keep their own statement for a table
   * keyed by subject type, so that output stays as it was.
   */
  readonly upsert: (input: {
    readonly type: string;
    readonly id: string;
    readonly values: Readonly<Record<string, string>>;
    readonly update: string;
    readonly alias?: string;
  }) => string;
}

/** `blocks.share-links.options.stateSubjectType`, checked. */
export function stateSubjectType(links: BlockSqlContext): string | undefined {
  const raw = links.option("stateSubjectType");

  if (raw === undefined || !links.hasTable("state")) {
    return undefined;
  }

  if (typeof raw !== "string" || raw.trim() === "") {
    throw new TypeError(
      "blocks.share-links.options.stateSubjectType must be a subject type",
    );
  }

  if (links.owns("state")) {
    throw new TypeError(
      "blocks.share-links.options.stateSubjectType needs your own state table, mapped in tables.state",
    );
  }

  if (links.has("state", "subjectType")) {
    throw new TypeError(
      "blocks.share-links.options.stateSubjectType: map columns.state.subjectType to null, since the table holds one subject type",
    );
  }

  return raw;
}

/** Whether the app maps the state table's tenant column, which it fills. */
const stateTenant = (links: BlockSqlContext): boolean =>
  typeof links.config.columns["state"]?.["recordTenant"] === "string";

/** The per-user state of the share-links context `links`, if it has one. */
export function userState(links: BlockSqlContext): UserState | undefined {
  if (!links.hasTable("state")) {
    return undefined;
  }

  const table = links.table("state");
  const col = (column: string): string => links.col("state", column);
  const fixedType = stateSubjectType(links);
  const tenant = fixedType !== undefined && stateTenant(links);

  if (
    tenant &&
    !registeredSubjects(links.subjects, links.naming).some(
      (subject) => subject.type === fixedType && subject.tenant !== undefined,
    )
  ) {
    throw new TypeError(
      `blocks.share-links.columns.state.recordTenant: the block fills it from config.recordTypes.${fixedType}, which needs a tenant column`,
    );
  }

  const typeOf = (alias: string): string =>
    fixedType === undefined
      ? `${alias}.${col("subjectType")}`
      : sqlString(fixedType);

  const idOf = (alias: string): string =>
    fixedType === undefined
      ? `${alias}.${col("subjectId")}`
      : `${alias}.${col("subjectId")}::text`;

  const is = (alias: string, type: string, id: string): string =>
    fixedType === undefined
      ? `${alias}.${col("subjectType")} = ${type} and ${alias}.${col("subjectId")} = ${id}`
      : `${type} = ${sqlString(fixedType)} and ${alias}.${col("subjectId")} = ${tryColumnType(table, links.colName("state", "subjectId"), id)}`;

  const upsert: UserState["upsert"] = ({
    type,
    id,
    values,
    update,
    alias = "st",
  }) => {
    const keys = [
      ...(fixedType === undefined ? [["subjectType", type]] : []),
      [
        "subjectId",
        fixedType === undefined
          ? id
          : asColumnType(table, links.colName("state", "subjectId"), id),
      ],
      ["user", "auth.uid()"],
    ];

    const rows = [
      ...keys,
      ...(tenant
        ? [
            [
              "recordTenant",
              `(${subjectTenant(links, type, id)})::${links.idType}`,
            ],
          ]
        : []),
      ...Object.entries(values),
    ];

    const statement = `insert into ${table} as ${alias} (${rows.map(([column]) => col(column ?? "")).join(", ")})
  values (${rows.map(([, value]) => value).join(", ")})
  on conflict (${keys.map(([column]) => col(column ?? "")).join(", ")})
  do update set ${update};`;

    return fixedType === undefined
      ? statement
      : `if ${type} = ${sqlString(fixedType)} then
    ${statement}
  end if;`;
  };

  return { table, col, fixedType, typeOf, idOf, is, upsert };
}

/** The per-user state of `links` when it holds one subject type. */
export function fixedUserState(links: BlockSqlContext): UserState | undefined {
  const state = userState(links);

  return state?.fixedType === undefined ? undefined : state;
}
