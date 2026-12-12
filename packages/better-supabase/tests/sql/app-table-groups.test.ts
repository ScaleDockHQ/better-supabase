import { describe, expect, it } from "vitest";

import type { AppTablesConfig } from "../../src/config/types/app-tables.ts";

import { APP_TABLES_MODULE } from "../../src/sql/modules/app-tables.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { moduleProvider } from "../fixtures/authorization-provider.ts";

const BLOCKS = ["memberships", "organizations", "updated-at"];

const files = (appTables: AppTablesConfig) =>
  renderBlocks(BLOCKS, { appTables }).filter(
    (file) => file.module === APP_TABLES_MODULE,
  );

const PROJECTS: AppTablesConfig = {
  projects: {
    columns: {
      name: { type: "text" },
      budget: { type: "bigint" },
      rate: { type: "bigint" },
    },
    columnGroups: {
      money: { columns: ["budget", "rate"], update: "projects.budget" },
    },
  },
};

describe("appTables columnGroups", () => {
  it("renders a before update trigger that raises 42501", () => {
    const sql = files(PROJECTS)
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("projects_column_groups");
    expect(sql).toContain("current_user not in ('authenticated', 'anon')");
    expect(sql).toContain('new."budget" is distinct from old."budget"');
    expect(sql).toContain("projects.budget");
    expect(sql).toContain("errcode = '42501'");
    expect(sql).toContain("before update on");
  });

  it("renders nothing without groups", () => {
    const sql = files({ projects: { columns: { name: { type: "text" } } } })
      .map((file) => file.contents)
      .join("\n");

    expect(sql).not.toContain("column_groups");
  });

  it("checks the trigger in the pgTAP file", () => {
    const tests = files(PROJECTS).find((file) => file.kind === "test");

    expect(tests?.contents).toContain("column_groups");
  });

  it("needs a table scoped per tenant", () => {
    expect(() =>
      files({ projects: { ...PROJECTS["projects"]!, scope: "user" } }),
    ).toThrow("columnGroups needs a table scoped per tenant");
  });
});

describe("appTables columnGroups under an authorization provider", () => {
  const provided = (columns: readonly string[] | undefined) =>
    renderBlocks(BLOCKS, {
      appTables: PROJECTS,
      accessProvider: {
        ...moduleProvider,
        fieldWrites: { projects: columns === undefined ? {} : { columns } },
      },
    }).filter((file) => file.module === APP_TABLES_MODULE);

  const text = (columns: readonly string[] | undefined): string =>
    provided(columns)
      .map((file) => file.contents)
      .join("\n");

  it("leaves the trigger and its check to a provider that guards every column", () => {
    expect(text(undefined)).not.toContain("projects_column_groups");
    expect(text(["budget", "rate"])).not.toContain("projects_column_groups");
    expect(
      provided(undefined).find((file) => file.kind === "test")?.contents,
    ).not.toContain("column_groups");
  });

  it("keeps the trigger when the provider guards only some of the columns", () => {
    expect(text(["budget"])).toContain("projects_column_groups");
  });
});
