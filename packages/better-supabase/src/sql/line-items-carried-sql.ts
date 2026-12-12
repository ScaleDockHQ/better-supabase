import type { BlockSqlContext, ExtraColumn } from "./context.ts";

import { sqlString } from "../core/template.ts";
import { tryColumnType } from "./column-type.ts";
import { declared } from "./line-items-sql.ts";

const CARRIED_LINE_COLUMNS = ["unit", "discountKind", "section"] as const;

export interface CarriedLineTarget {
  readonly has: (column: string) => boolean;
  readonly table: string;
  readonly extras: readonly ExtraColumn[];
  readonly values?: Readonly<Record<string, Readonly<Record<string, string>>>>;
}

export interface CarriedLineValues {
  readonly keys: readonly string[];
  readonly fields: readonly string[];
}

export function carriedLineValues(
  source: BlockSqlContext,
  lines: string,
  alias: string,
  target: CarriedLineTarget,
): CarriedLineValues {
  const keys: string[] = [];
  const fields: string[] = [];

  for (const column of CARRIED_LINE_COLUMNS) {
    if (!declared(source, lines, column)) {
      continue;
    }

    const value = `${alias}.${source.col(lines, column)}`;

    if (target.has(column)) {
      keys.push(
        `case when ${value} is null then '{}'::jsonb else jsonb_build_object(${sqlString(column)}, ${value}::text) end`,
      );
      continue;
    }

    const name = source.colName(lines, column);

    if (!target.extras.some((extra) => extra.name === name)) {
      continue;
    }

    const map = Object.entries(target.values?.[name] ?? {});

    const text =
      map.length === 0
        ? `${value}::text`
        : `case ${value}::text ${map.map(([from, to]) => `when ${sqlString(from)} then ${sqlString(to)}`).join(" ")} else ${value}::text end`;

    fields.push(
      `case when ${value} is not null and ${tryColumnType(target.table, name, text)} is not null then jsonb_build_object(${sqlString(name)}, ${text}) else '{}'::jsonb end`,
    );
  }

  return { keys, fields };
}
