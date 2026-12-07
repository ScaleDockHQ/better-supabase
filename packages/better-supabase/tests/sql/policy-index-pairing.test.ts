import { readdirSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { arrayMemberships } from "../../src/sql/policy-shape.ts";

// The fixture schema: every block module as `upgrade` renders it, and the
// example app's own tables.
const SCHEMAS = new URL("../../../../supabase/schemas/", import.meta.url);

const unquote = (name: string): string =>
  name.replaceAll('"', "").toLowerCase();

const qualify = (name: string): string => {
  const plain = unquote(name);

  return plain.includes(".") ? plain : `public.${plain}`;
};

function fixtureSql(): string {
  return readdirSync(SCHEMAS, { recursive: true, encoding: "utf-8" })
    .filter((path) => path.endsWith(".sql"))
    .toSorted()
    .map((path) => readFileSync(new URL(path, SCHEMAS), "utf-8"))
    .join("\n");
}

/** `table:column` for every index, primary key and unique key a column leads. */
function leadingColumns(sql: string): Set<string> {
  const leads = new Set<string>();

  for (const match of sql.matchAll(
    /create\s+(?:unique\s+)?index\s+(?:concurrently\s+)?(?:if\s+not\s+exists\s+)?\S+\s+on\s+(?:only\s+)?([\w."]+)\s+(?:using\s+\w+\s*)?\(\s*([\w"]+)/gi,
  )) {
    leads.add(`${qualify(match[1]!)}:${unquote(match[2]!)}`);
  }

  for (const match of sql.matchAll(
    /create\s+table\s+(?:if\s+not\s+exists\s+)?([\w."]+)\s*\(([\s\S]*?)\n\);/gi,
  )) {
    const table = qualify(match[1]!);

    for (const key of match[2]!.matchAll(
      /(?:primary\s+key|unique)\s*(?:nulls\s+not\s+distinct\s*)?\(\s*([\w"]+)/gi,
    )) {
      leads.add(`${table}:${unquote(key[1]!)}`);
    }

    for (const column of match[2]!.matchAll(
      /^\s*([\w"]+)\s+[^,\n]*\b(?:primary\s+key|unique)\b/gim,
    )) {
      leads.add(`${table}:${unquote(column[1]!)}`);
    }
  }

  return leads;
}

describe("generated policies and their indexes (ADR 1301, BS247)", () => {
  it("tests set membership with = any(array(...)) only on a column an index leads with", () => {
    const sql = fixtureSql();
    const leads = leadingColumns(sql);
    const missing: string[] = [];
    let checked = 0;

    for (const policy of sql.matchAll(
      /create\s+policy\s+(\S+)\s+on\s+([\w."]+)([\s\S]*?);\n/gi,
    )) {
      const table = qualify(policy[2]!);
      const name = table.split(".").at(-1)!;

      for (const found of arrayMemberships(policy[3]!)) {
        const parts = found.column.split(".").map(unquote);

        // A column of another table, such as `i.tenant_id` in an `exists`.
        if (parts.length > 1 && parts.at(-2) !== name) {
          continue;
        }

        checked += 1;

        if (!leads.has(`${table}:${parts.at(-1)!}`)) {
          missing.push(`${policy[1]!} on ${table} (${parts.at(-1)!})`);
        }
      }
    }

    expect(checked).toBeGreaterThan(100);
    expect(missing).toEqual([]);
  });
});
