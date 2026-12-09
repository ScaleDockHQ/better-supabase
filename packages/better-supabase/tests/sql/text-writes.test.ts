import { describe, expect, it } from "vitest";

import { defaultWritersOf } from "../../src/cli/adopted-columns.ts";
import { computedWrites } from "../../src/cli/plpgsql-text-writes.ts";
import { primeSchemaTexts } from "../../src/cli/sql-facts.ts";
import { moduleContext, SQL_MODULES } from "../../src/sql/index.ts";

const written = async (sql: string): Promise<Record<string, string[]>> => {
  await primeSchemaTexts([sql]);

  return Object.fromEntries(
    [...computedWrites([sql])].map(([table, columns]) => [
      table,
      [...columns].toSorted(),
    ]),
  );
};

describe("computedWrites", () => {
  it("lists the columns an insert, update or upsert computes a value for", async () => {
    expect(
      await written(`
create function f(p_kind text, p_name text) returns void language plpgsql as $$
begin
  insert into "app"."tags" ("kind", "name", "status", "note")
  values (p_kind, f.p_name, 'active', null)
  on conflict ("kind") do update set "name" = excluded."name", "note" = coalesce(f.p_name, 'x');
  update "app"."tags" t set "status" = 'archived', "slug" = lower(p_name) where t."kind" = p_kind;
  insert into app.runs (kind, status) select p_kind, 'queued' from app.tags where true;
end;
$$;`),
    ).toEqual({
      "app.runs": ["kind"],
      "app.tags": ["kind", "name", "note", "slug"],
    });
  });

  it("treats literals, null, default and copies of the same column as safe", async () => {
    expect(
      await written(`insert into public.items (status, label, kind) values ('done', default, null)
on conflict (id) do update set status = excluded.status, kind = 'x';
-- update public.items set status = p_status;`),
    ).toEqual({});
  });
});

describe("defaultWritersOf", () => {
  // The adoption check renders only these modules to find what is written
  // into a module's tables by default, so no other module may write there.
  it("names every module whose default render writes into a module's tables", async () => {
    const names = Object.keys(SQL_MODULES);

    const texts = names.map((name) => {
      try {
        return SQL_MODULES[name]!.sql;
      } catch {
        return "";
      }
    });

    await primeSchemaTexts(texts);

    const writes = texts.map((text) => computedWrites([text]));

    const strays = names.flatMap((name) => {
      const tables = SQL_MODULES[name]!.names?.tables ?? {};
      const ctx = moduleContext(name, {});

      const own = Object.keys(tables)
        .filter((logical) => ctx.hasTable(logical))
        .map((logical) => {
          const { schema, name: table } = ctx.tableName(logical);

          return `${schema}.${table}`;
        });

      const writers = new Set(defaultWritersOf(name));

      return names.flatMap((other, index) =>
        !writers.has(other) && own.some((table) => writes[index]!.has(table))
          ? [`${other} writes into ${name}`]
          : [],
      );
    });

    expect(strays).toEqual([]);
    expect(defaultWritersOf("memberships")).toContain("sso");
    expect(defaultWritersOf("attachments")).toContain("inbox");
  }, 30_000);
});
