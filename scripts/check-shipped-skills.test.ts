import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import {
  BODY_TOKENS,
  checkSkill,
  checkSkillFile,
  checkSkillVersion,
  parseFrontmatter,
  REFERENCE_TOKENS,
  relativeLinks,
} from "./check-shipped-skills.ts";

const skill = (fields: string, body = "Body.\n"): string =>
  `---\n${fields}\n---\n\n${body}`;

describe("shipped skills", () => {
  it("reads the frontmatter fields and the body", () => {
    const parsed = parseFrontmatter(
      skill(
        'name: demo\ndescription: "Does a thing."\nmetadata:\n  version: "1"',
      ),
    );

    expect(parsed?.fields.get("name")).toBe("demo");
    expect(parsed?.fields.get("description")).toBe("Does a thing.");
    expect(parsed?.body).toBe("\nBody.\n");
  });

  it("accepts a skill inside the spec limits", () => {
    expect(
      checkSkillFile("demo", skill("name: demo\ndescription: Does a thing.")),
    ).toStrictEqual([]);
  });

  it("refuses names, descriptions and fields outside the spec", () => {
    const problems = checkSkillFile(
      "demo",
      skill(`name: Demo--x\ndescription: ${"a".repeat(1025)}\nversion: 1`),
    );

    expect(problems).toHaveLength(4);
    expect(problems.join("\n")).toMatch(/"version" is not in the spec/);
    expect(problems.join("\n")).toMatch(/differs from its folder/);
    expect(problems.join("\n")).toMatch(/1025 characters/);
  });

  it("wants the package version in metadata", () => {
    const stamped = (metadata: string): string =>
      skill(`name: demo\ndescription: Does a thing.\n${metadata}`);

    const current =
      'metadata:\n  library: better-supabase\n  library_version: "0.2.0"';

    expect(checkSkillVersion(stamped(current), "0.2.0")).toStrictEqual([]);
    expect(checkSkillVersion(stamped(current), "0.3.0").join("\n")).toMatch(
      /is 0\.2\.0, and the package is 0\.3\.0; run `node scripts\/sync-versions\.ts`/,
    );
    expect(checkSkillVersion(stamped("license: MIT"), "0.2.0")).toHaveLength(2);
    expect(
      checkSkillVersion(stamped(current.replaceAll('"', "")), "0.2.0"),
    ).toHaveLength(1);
  });

  it("refuses a body over the line and token budgets", () => {
    const long = checkSkillFile(
      "demo",
      skill("name: demo\ndescription: Does a thing.", "x\n".repeat(600)),
    );

    expect(long.join("\n")).toMatch(/body lines/);

    const heavy = checkSkillFile(
      "demo",
      skill(
        "name: demo\ndescription: Does a thing.",
        "x".repeat(BODY_TOKENS * 4 + 8),
      ),
    );

    expect(heavy.join("\n")).toMatch(/tokens; the budget is 5000/);
  });

  it("finds relative links and skips URLs, roots and anchors", () => {
    expect(
      relativeLinks(
        "[a](references/a.md) [b](https://x.test) [c](/docs) [d](#top) [e](b.md#part)",
      ),
    ).toStrictEqual(["references/a.md", "b.md"]);
  });

  it("reports broken links, unreached files and heavy references", () => {
    const root = join(mkdtempSync(join(tmpdir(), "skills-")), "demo");
    mkdirSync(join(root, "references", "nested"), { recursive: true });
    writeFileSync(
      join(root, "SKILL.md"),
      skill(
        "name: demo\ndescription: Does a thing.",
        "[Index](references/index.md) [Gone](references/gone.md)\n",
      ),
    );
    writeFileSync(
      join(root, "references", "index.md"),
      "[One](nested/one.md)\n",
    );
    writeFileSync(
      join(root, "references", "nested", "one.md"),
      "x".repeat(REFERENCE_TOKENS * 4 + 4),
    );
    writeFileSync(join(root, "references", "orphan.md"), "Alone.\n");

    const problems = checkSkill(root).join("\n");

    expect(problems).toMatch(/references\/gone\.md points at no file/);
    expect(problems).toMatch(/orphan\.md: no link from SKILL\.md reaches it/);
    expect(problems).toMatch(/one\.md: about \d+ tokens/);
    expect(problems).not.toMatch(/index\.md: no link/);
  });
});
