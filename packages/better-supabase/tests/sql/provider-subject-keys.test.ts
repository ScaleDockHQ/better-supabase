import { describe, expect, it } from "vitest";

import type { ResolvedConfig } from "../../src/config/index.ts";

import { resolveConfig } from "../../src/config/index.ts";
import { moduleLayout } from "../../src/sql/layout.ts";
import { renderBlocks } from "../../src/sql/render.ts";

function configWith(
  actionKeys: Record<string, Record<string, string>> | undefined,
  permissions: Record<string, string> = {},
): ResolvedConfig {
  // SAFETY: only the provider fields the subject keys read are set.
  const authorization = {
    apiVersion: 1,
    name: "stub",
    functions: {},
    ...(actionKeys === undefined ? {} : { actionKeys: { blocks: actionKeys } }),
  } as never;

  return resolveConfig(
    {
      blocks: {
        calendar: { permissions },
        relations: { on: ["calendar_event"] },
        subjects: {},
      },
      authorization,
    } as never,
    "/project",
  );
}

const calendarSubjects = (config: ResolvedConfig) =>
  Object.values(config.subjects).filter((entry) =>
    entry.table.endsWith(".calendar_events"),
  );

// The relations and subjects blocks check a type's keys through the registry.
const registrySql = (config: ResolvedConfig): string =>
  renderBlocks(config.blockNames, moduleLayout(config))
    .filter((file) => ["relations", "subjects"].includes(file.module))
    .map((file) => file.contents)
    .join("\n");

describe("the subjects a block registers", () => {
  it("take the provider's actionKeys for the block's actions", () => {
    const config = configWith({
      calendar: { read: "cal.view", write: "cal.edit" },
    });

    expect(calendarSubjects(config)).not.toHaveLength(0);

    for (const entry of calendarSubjects(config)) {
      expect(entry.permissions).toMatchObject({
        read: "cal.view",
        write: "cal.edit",
      });
    }

    // The checks that go through the registry use the provider's key.
    const sql = registrySql(config);

    expect(sql).toContain("'cal.view'");
    expect(sql).toContain("'cal.edit'");
    expect(sql).not.toContain("'calendar.read'");
  });

  it("keep the block's own permissions entry over the provider's", () => {
    const config = configWith(
      { calendar: { read: "cal.view" } },
      { read: "calendar.see" },
    );

    for (const entry of calendarSubjects(config)) {
      expect(entry.permissions?.["read"]).toBe("calendar.see");
    }
  });

  it("use the block's default without either", () => {
    const named = configWith({ calendar: { read: "cal.view" } });
    const plain = configWith(undefined);

    expect(registrySql(plain)).not.toContain("'cal.view'");
    expect(
      calendarSubjects(plain).map((entry) => entry.permissions?.["read"]),
    ).not.toContain("cal.view");
    expect(registrySql(named)).not.toBe(registrySql(plain));
  });
});
