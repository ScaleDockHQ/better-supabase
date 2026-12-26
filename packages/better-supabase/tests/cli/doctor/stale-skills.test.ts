import {
  mkdir,
  mkdtemp,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { runRules } from "../../../src/cli/doctor/rules.ts";
import { STALE_SKILLS_RULE } from "../../../src/cli/doctor/stale-skills.ts";
import { VERSION } from "../../../src/cli/version.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { snapshotFixture } from "../fixtures/library.ts";

const snapshot = await parseSnapshot(snapshotFixture);

const fixture = (name: string): Promise<string> =>
  readFile(join(import.meta.dirname, "fixtures/regressions", name), "utf-8");

const mustFire = await fixture("bs653-must-fire.md");
const mustNotFire = await fixture("bs653-must-not-fire.md");

describe("BS653", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-bs653-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  async function install(path: string, contents: string): Promise<void> {
    const file = join(root, path, "SKILL.md");
    await mkdir(dirname(file), { recursive: true });
    await writeFile(file, contents);
  }

  const findings = () => {
    const context: DoctorContext = {
      config: resolveConfig({}, root),
      snapshot,
      configToml: undefined,
      envFiles: [],
      gitignore: "",
      sources: [],
    };

    return runRules(context, [STALE_SKILLS_RULE]);
  };

  it("reports a copy from an older release with the command that fixes it", async () => {
    await install(".claude/skills/better-supabase", mustFire);

    const [finding, ...rest] = await findings();

    expect(rest).toEqual([]);
    expect(finding).toMatchObject({
      code: "BS653",
      severity: "warning",
      target: ".claude/skills",
      location: { file: ".claude/skills/better-supabase/SKILL.md", line: 1 },
    });
    expect(finding?.message).toContain(
      `for better-supabase 0.100.0, but better-supabase@${VERSION} is installed`,
    );
    expect(finding?.message).toContain("Run `better-supabase skills install`.");
    expect(finding?.message).toContain(
      "`better-supabase skills steps --from 0.100.0`",
    );
  });

  it("stays quiet without a better-supabase skill", async () => {
    expect(await findings()).toEqual([]);

    await install(".claude/skills/better-supabase", mustNotFire);
    await install(".claude/skills/another-library", mustNotFire);
    await install(
      ".claude/skills/our-own",
      mustFire.replace("name: better-supabase", "name: our-own"),
    );

    expect(await findings()).toEqual([]);
  });

  it("stays quiet when the copy is at the installed release", async () => {
    await install(
      ".agents/skills/better-supabase",
      mustFire.replace("0.100.0", VERSION),
    );

    expect(await findings()).toEqual([]);
  });

  it("reports copies without a version or from a newer release", async () => {
    await install(
      ".agents/skills/better-supabase-api",
      "---\nname: better-supabase-api\ndescription: Old.\n---\n",
    );
    await install(
      ".cursor/skills/better-supabase",
      mustFire.replace("0.100.0", "99.0.0"),
    );

    const messages = (await findings()).map(({ message }) => message);

    expect(messages).toEqual([
      expect.stringContaining("for better-supabase 99.0.0"),
      expect.stringContaining("from a release that wrote no version"),
    ]);
    expect(messages.join("\n")).not.toContain("skills steps");
  });

  it("counts a folder that agents share through a link once", async () => {
    await install(".agents/skills/better-supabase", mustFire);
    await mkdir(join(root, ".claude"));
    await symlink("../.agents/skills", join(root, ".claude/skills"));

    expect(await findings()).toHaveLength(1);
  });
});
