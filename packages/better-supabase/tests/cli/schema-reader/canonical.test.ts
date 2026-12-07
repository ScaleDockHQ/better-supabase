import { describe, expect, it } from "vitest";

import {
  canonicalKey,
  canonicalSql,
} from "../../../src/cli/schema-reader/index.ts";

describe("canonicalSql", () => {
  it("gives one text for spacing, comments, keyword case and quoting", async () => {
    const a = await canonicalSql(
      '-- note\nCREATE  TABLE "public"."t" (\n  id INT  PRIMARY KEY\n);',
    );

    const b = await canonicalSql("create table public.t (id int primary key)");

    expect(a).toBeDefined();
    expect(a).toBe(b);
  });

  it("keeps a difference in meaning", async () => {
    expect(await canonicalSql("select 'A';")).not.toBe(
      await canonicalSql("select 'a';"),
    );
  });

  it("reads CRLF and LF text as the same statements", async () => {
    expect(await canonicalSql("select 1;\r\nselect 2;\r\n")).toBe(
      await canonicalSql("select 1;\nselect 2;\n"),
    );
  });

  it("returns an empty text for a comment-only file and undefined for a syntax error", async () => {
    expect(await canonicalSql("-- nothing\n")).toBe("");
    expect(await canonicalSql("selec 1;")).toBeUndefined();
  });
});

describe("canonicalKey", () => {
  it("falls back to collapsed text for a statement that does not parse", async () => {
    expect(await canonicalKey("selec   1 ;")).toBe("selec 1");
  });
});

describe("canonicalKey and the deparser", () => {
  it("compares the deparse when it reads back to the same tree", async () => {
    expect(await canonicalKey("CREATE   TABLE public.t (id INT);")).toBe(
      await canonicalKey("create table public.t (id int)"),
    );
  });

  it("falls back to collapsed text when the deparse does not parse", async () => {
    const statement =
      "create function f(\"limit\" int) returns int language sql as 'select 1'";

    expect(await canonicalSql(statement)).toMatch(/f\(limit int\)/);
    expect(await canonicalKey(statement)).toBe(statement);
  });

  it("falls back to collapsed text when the deparse changes the statement", async () => {
    const statement =
      "create function f(\"Foo\" int) returns int language sql as 'select 1'";

    expect(await canonicalKey(statement)).toBe(statement);
    expect(await canonicalKey(statement)).not.toBe(
      await canonicalKey(
        "create function f(foo int) returns int language sql as 'select 1'",
      ),
    );
  });
});
