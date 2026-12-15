import { describe, expect, it } from "vitest";

import { resolveConfig } from "../../src/config/resolve.ts";
import { moduleLayout } from "../../src/sql/layout.ts";
import { moduleBody, renderBlocks } from "../../src/sql/render.ts";

const sqlOf = (postgresMajor?: number): string =>
  renderBlocks(
    ["organizations", "queue"],
    postgresMajor === undefined ? {} : { postgresMajor },
  )
    .filter((file) => file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");

const PRIMARY = /primary key default (\w+)\(\)/g;

const defaults = (sql: string): string[] => [
  ...new Set([...sql.matchAll(PRIMARY)].map((match) => match[1]!)),
];

describe("the id default of block tables", () => {
  it.each([
    [undefined, "gen_random_uuid"],
    [17, "gen_random_uuid"],
    [18, "uuidv7"],
    [19, "uuidv7"],
  ])("on Postgres %s is %s", (major, expected) => {
    expect(defaults(sqlOf(major))).toEqual([expected]);
  });

  it("leaves claims and tokens random", () => {
    const body = moduleBody("sync", { postgresMajor: 18 })!;

    expect(body).toContain("= gen_random_uuid()");
    expect(defaults(body)).toEqual(["uuidv7"]);
  });

  it("follows sql.postgresMajor in the config", () => {
    const layoutOf = (sql: object) =>
      moduleLayout(resolveConfig({ database: { sql } }, "/app"));

    expect(layoutOf({ postgresMajor: 18 }).postgresMajor).toBe(18);
    expect(layoutOf({})).not.toHaveProperty("postgresMajor");
  });
});
