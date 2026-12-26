import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { describe, expect, it } from "vitest";

import { stampSkill, syncVersions, versionedFiles } from "./sync-versions.ts";

const SKILL = "packages/better-supabase/skills/demo/SKILL.md";

const skill = (version: string): string =>
  `---\nname: demo\nmetadata:\n  library: better-supabase\n  library_version: "${version}"\n---\n\nKeeps \`  library_version: "0.0.1"\` in the body.\n`;

describe("stampSkill", () => {
  it("changes the version in the frontmatter only", () => {
    expect(stampSkill(skill("0.1.0"), "0.2.0")).toBe(skill("0.2.0"));
  });

  it("refuses a skill without the field", () => {
    expect(() =>
      stampSkill('---\nname: demo\n---\n\n  library_version: "1"\n', "0.2.0"),
    ).toThrow(/no metadata\.library_version/);
  });
});

describe("syncVersions", () => {
  it("stamps every versioned file once", () => {
    const root = mkdtempSync(join(tmpdir(), "sync-versions-"));

    const write = (path: string, text: string): void => {
      mkdirSync(dirname(join(root, path)), { recursive: true });
      writeFileSync(join(root, path), text);
    };

    write(SKILL, skill("0.1.0"));

    for (const path of Object.keys(versionedFiles(root, "0.1.0"))) {
      if (path !== SKILL) {
        write(path, '{ "version": "0.1.0", "x": "better-supabase@^0.1.0" }');
      }
    }

    expect(syncVersions(root, "0.2.0")).toContain(SKILL);
    expect(readFileSync(join(root, SKILL), "utf-8")).toBe(skill("0.2.0"));
    expect(readFileSync(join(root, "server.json"), "utf-8")).toContain(
      '"version": "0.2.0"',
    );
    expect(
      readFileSync(join(root, "packages/registry/registry.json"), "utf-8"),
    ).toContain("better-supabase@^0.2.0");
    expect(syncVersions(root, "0.2.0")).toEqual([]);
  });

  it("names the skill it can't stamp", () => {
    const root = mkdtempSync(join(tmpdir(), "sync-versions-"));
    mkdirSync(dirname(join(root, SKILL)), { recursive: true });
    writeFileSync(join(root, SKILL), "---\nname: demo\n---\n");

    expect(() => {
      versionedFiles(root, "0.2.0")[SKILL]?.(
        readFileSync(join(root, SKILL), "utf-8"),
      );
    }).toThrow(/library_version/);
  });
});
