import { describe, expect, it } from "vitest";

import { getSkills, skillMetadata } from "../../../src/cli/skills/shipped.ts";
import { VERSION } from "../../../src/cli/version.ts";

describe("skillMetadata", () => {
  it("reads the library and its version from metadata only", () => {
    expect(
      skillMetadata(
        '---\nname: a\nmetadata:\n  library: better-supabase\n  library_version: "0.1.0"\n---\n',
      ),
    ).toEqual({ library: "better-supabase", version: "0.1.0" });
    expect(
      skillMetadata(
        "---\r\nmetadata:\r\n  library: other\r\n  library_version: 2.0.0\r\nname: a\r\n---\r\n",
      ),
    ).toEqual({ library: "other", version: "2.0.0" });
    expect(
      skillMetadata("---\nname: a\n---\n\nmetadata:\n  library: body\n"),
    ).toEqual({});
  });

  it("finds the package version on every shipped skill", async () => {
    for (const skill of await getSkills()) {
      expect(skillMetadata(skill.contents)).toEqual({
        library: "better-supabase",
        version: VERSION,
      });
    }
  });
});
