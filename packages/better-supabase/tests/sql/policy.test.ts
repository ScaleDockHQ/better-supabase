import { describe, expect, it } from "vitest";

import {
  maskSql,
  policy,
  getGrants,
  getPolicies,
  readPolicy,
  renderPolicy,
} from "../../src/sql/policy.ts";

describe("policy", () => {
  it("defaults to a permissive policy for all commands to public", () => {
    const built = policy({ table: "notes", name: "notes_all" });

    expect(built.command).toBe("all");
    expect(built.roles).toEqual(["public"]);
    expect(built.permissive).toBe(true);
    expect(built.table).toBe("public.notes");
  });

  it("renders and reads back the same policy", () => {
    const built = policy({
      table: "app.notes",
      name: "notes_read",
      command: "select",
      roles: ["authenticated"],
      using: "owner_id = auth.uid()",
    });

    const sql = renderPolicy(built);

    expect(sql.startsWith("create policy notes_read on")).toBe(true);
    expect(readPolicy(sql)).toEqual(built);
  });

  it("quotes keyword names and roles and keeps a quoted table's case", () => {
    const built = policy({
      table: 'app."Notes"',
      name: '"select"',
      roles: ["user", "Admin", "current_user"],
      using: "true",
    });

    const sql = renderPolicy(built);

    expect(sql.split("\n")).toEqual([
      'create policy "select" on app."Notes"',
      '  for all to "user", "Admin", current_user',
      "  using (true);",
    ]);
    expect(readPolicy(sql)).toEqual(built);
  });

  it("renders restrictive policies with a check clause", () => {
    const sql = renderPolicy(
      policy({
        table: "app.notes",
        name: "scope",
        permissive: false,
        roles: ["authenticated"],
        using: "true",
        check: "true",
      }),
    );

    expect(sql).toContain("as restrictive");
    expect(sql).toContain("with check (true)");
  });
});

describe("getPolicies", () => {
  it("ignores policies in comments and strings", () => {
    const sql = [
      "-- create policy a on t for select using (true);",
      "select 'create policy b on t for select using (true);';",
      "create policy c on t for select to public using (true);",
    ].join("\n");

    expect(getPolicies(sql).map((read) => read.policy.name)).toEqual(["c"]);
  });

  it("finds policies inside do blocks", () => {
    const sql = `do $$ begin
  create policy "in do" on "s"."t" for select to authenticated using (x = 'a)');
end $$;`;

    const [read] = getPolicies(sql);

    expect(read?.policy.name).toBe("in do");
    expect(read?.policy.using).toBe("x = 'a)'");
  });

  it("keeps quoted names apart when they mask alike", () => {
    const sql = [
      'create policy a on "s"."first" for select using (true);',
      'create policy b on "s"."second" for select using (true);',
    ].join("\n");

    expect(getPolicies(sql).map((read) => read.policy.table)).toEqual([
      "s.first",
      "s.second",
    ]);
  });

  it("skips a policy with unbalanced clauses", () => {
    expect(
      readPolicy("create policy a on t for select using (true;"),
    ).toBeUndefined();
  });
});

describe("getGrants", () => {
  it("reads table grants with quoted and qualified names", () => {
    const sql = [
      'grant select on "s"."a" to authenticated;',
      "grant insert, update on table s.b to anon, authenticated;",
      "-- grant all on s.c to anon;",
    ].join("\n");

    expect(getGrants(sql)).toEqual([
      { table: "s.a", roles: ["authenticated"] },
      { table: "s.b", roles: ["anon", "authenticated"] },
    ]);
  });
});

describe("maskSql", () => {
  it("blanks comments, strings and dollar bodies but keeps length", () => {
    const sql = "select 'a;b', $$x;y$$ -- z;\n;";

    const masked = maskSql(sql, { dollarBodies: "mask" });

    expect(masked).toHaveLength(sql.length);
    expect(masked).not.toContain("a;b");
    expect(masked).not.toContain("x;y");
  });
});

describe("scanner edge cases", () => {
  it("handles doubled quotes in names and nested block comments", () => {
    const sql = `/* a /* nested */ create policy x on t */
create policy "we""ird" on "s"."t""q" for select using (true);`;

    const [read] = getPolicies(sql);

    expect(read?.policy.name).toBe('we"ird');
    expect(read?.policy.table).toBe('s.t"q');
  });

  it("skips escaped quotes in E strings and doubled quotes in strings", () => {
    const sql = `select E'it\\'s; create policy z on t', 'a''b; create policy y on t';
create policy ok on t for select using (true);`;

    expect(getPolicies(sql).map((read) => read.policy.name)).toEqual(["ok"]);
  });

  it("closes an unterminated comment and dollar quote", () => {
    expect(getPolicies("select 1 -- create policy a on t")).toEqual([]);
    expect(getPolicies("select 1 /* create policy a on t")).toEqual([]);
  });
});
