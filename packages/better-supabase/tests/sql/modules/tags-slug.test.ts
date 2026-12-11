import { describe, expect, it } from "vitest";

import { tagSlug } from "../../../src/core/slug.ts";
import { sqlString } from "../../../src/core/template.ts";
import { tagSlugSql } from "../../../src/sql/modules/tags.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const NAMES = [
  "Café Noir",
  "Café noir",
  "Ｎｏｉｒ ﬁle",
  "Straße",
  "Øresund Łódź",
  "Ærø Œuvre",
  "  --Hello,   World!--  ",
  "Ünïcödé ① ²",
  "日本",
];

describe("tag slugs", () => {
  it("folds compatibility forms and accents in SQL", () => {
    const sql = tagSlugSql("name");

    expect(sql).toContain("normalize(name, nfkd)");
    expect(sql).toContain("[\\u0300-\\u036f");
    expect(sql).toContain("replace(");
  });

  it(
    "derives the same slug in SQL as tagSlug",
    { timeout: 60_000 },
    async () => {
      const checks = NAMES.map(
        (name) => `
  if ${tagSlugSql(sqlString(name))} is distinct from ${sqlString(tagSlug(name))} then
    raise exception 'slug of % is %, expected %', ${sqlString(name)}, ${tagSlugSql(sqlString(name))}, ${sqlString(tagSlug(name))};
  end if;`,
      ).join("");

      await using stack = await liteStack({
        driver: "pglite",
        seed: [`do $$\nbegin${checks}\nend;\n$$;`],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
