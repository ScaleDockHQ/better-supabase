import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { run } from "../../../src/cli/core/run.ts";
import { VERSION } from "../../../src/cli/version.ts";

let dir: string;
let source: string;

const files = async (
  root: string,
  entries: Readonly<Record<string, string>>,
): Promise<void> => {
  for (const [path, contents] of Object.entries(entries)) {
    await mkdir(dirname(join(root, path)), { recursive: true });
    await writeFile(join(root, path), contents);
  }
};

const skill = (name: string, version?: string, body = "Body.\n"): string =>
  `---\nname: ${name}\ndescription: Does ${name}.\n${version === undefined ? "" : `metadata:\n  library: better-supabase\n  library_version: "${version}"\n`}---\n\n${body}`;

const step = (from: string, to: string, id: string): string =>
  `---\nfrom: "${from}"\nto: "${to}"\nbreaking:\n  ${id}: "Says ${id}."\ncodemods:\n  - "better-supabase codemod read-many"\n---\n\n# ${from} to ${to}\n\n## ${id}\n`;

/** `skills <args> --json` in the project, as its exit code and `data`. */
async function skills(...args: string[]) {
  const result = await run([
    "skills",
    ...args,
    "--source",
    source,
    "--json",
    "--cwd",
    dir,
  ]);

  // SAFETY: `--json` prints one envelope on stdout, or an error on stderr.
  const envelope = JSON.parse(
    result.stdout === "" ? result.stderr : result.stdout,
  ) as {
    readonly data: Record<string, unknown>;
    readonly warnings?: readonly string[];
    readonly next?: readonly { readonly command: string }[];
  };

  return { code: result.code, ...envelope };
}

const release = (version: string, extra: Record<string, string> = {}) =>
  files(source, {
    "better-supabase/SKILL.md": skill("better-supabase", version),
    ...extra,
  });

beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "better-supabase-skills-"));
  source = await mkdtemp(join(tmpdir(), "better-supabase-skills-source-"));
  await files(dir, { "package.json": '{ "name": "app" }' });
});

afterEach(async () => {
  await rm(dir, { recursive: true, force: true });
  await rm(source, { recursive: true, force: true });
});

describe("skills install", () => {
  it("reports the versions it moves a copy between", async () => {
    await release("0.101.0");
    const first = await skills("install", "--for", "claude");

    expect(first.data["skills"]).toEqual([
      {
        name: "better-supabase",
        agent: "claude",
        path: ".claude/skills/better-supabase",
        status: "added",
        from: null,
        to: "0.101.0",
      },
    ]);

    await release("0.102.0");
    const check = await skills("install", "--check");

    expect(check.code).toBe(1);
    expect(
      (await run(["skills", "install", "--source", source, "--cwd", dir]))
        .stdout,
    ).toContain(
      ".claude/skills: updated from 0.101.0 to 0.102.0 (better-supabase)",
    );
    expect((await skills("install", "--check")).data["skills"]).toEqual([
      expect.objectContaining({ status: "unchanged", from: "0.102.0" }),
    ]);
  });

  it("removes files it wrote that the release dropped, and only those", async () => {
    await release("0.101.0", {
      "better-supabase/references/old/gone.md": "gone\n",
      "better-supabase/references/edited.md": "ours\n",
      "better-supabase-old/SKILL.md": skill("better-supabase-old", "0.101.0"),
    });
    await skills("install", "--for", "claude");
    await files(dir, {
      ".claude/skills/better-supabase/references/edited.md": "mine\n",
      ".claude/skills/better-supabase/references/notes.md": "mine\n",
      ".claude/skills/other/SKILL.md": skill("other"),
    });

    await rm(join(source, "better-supabase/references"), { recursive: true });
    await rm(join(source, "better-supabase-old"), { recursive: true });
    await release("0.102.0");

    const dry = await skills("install", "--dry-run");
    const sync = await skills("install");

    expect(sync.data["files"]).toEqual(dry.data["files"]);
    expect(sync.data["files"]).toEqual([
      { file: ".claude/skills/better-supabase/SKILL.md", outcome: "update" },
      {
        file: ".claude/skills/better-supabase/references/edited.md",
        outcome: "skip",
        reason: expect.stringContaining("changed since better-supabase wrote"),
      },
      {
        file: ".claude/skills/better-supabase/references/old/gone.md",
        outcome: "remove",
      },
      {
        file: ".claude/skills/better-supabase-old/SKILL.md",
        outcome: "remove",
      },
      {
        file: ".claude/skills/better-supabase-old/.better-supabase.json",
        outcome: "remove",
      },
    ]);
    expect(sync.data["skills"]).toEqual([
      expect.objectContaining({ name: "better-supabase", status: "updated" }),
      expect.objectContaining({
        name: "better-supabase-old",
        status: "removed",
        from: "0.101.0",
        to: null,
      }),
    ]);

    const root = join(dir, ".claude/skills");

    expect((await readdir(root)).toSorted()).toEqual([
      "better-supabase",
      "other",
    ]);
    expect(
      (await readdir(join(root, "better-supabase/references"))).toSorted(),
    ).toEqual(["edited.md", "notes.md"]);
  });

  it("keeps an edited skill the package no longer ships", async () => {
    await release("0.101.0", {
      "better-supabase-old/SKILL.md": skill("better-supabase-old", "0.101.0"),
    });
    await skills("install", "--for", "claude");
    await files(dir, {
      ".claude/skills/better-supabase-old/SKILL.md": "mine\n",
    });
    await rm(join(source, "better-supabase-old"), { recursive: true });

    expect((await skills("install")).data["skills"]).toContainEqual(
      expect.objectContaining({ name: "better-supabase-old", status: "kept" }),
    );
    expect(
      await readFile(
        join(dir, ".claude/skills/better-supabase-old/SKILL.md"),
        "utf-8",
      ),
    ).toBe("mine\n");
  });

  it("names the files it can't vouch for in a copy without a record", async () => {
    await release("0.102.0");
    await files(dir, {
      ".agents/skills/better-supabase/SKILL.md": skill("better-supabase"),
      ".agents/skills/better-supabase/references/who.md": "?\n",
    });

    const sync = await skills("install");

    expect(sync.warnings).toEqual([
      expect.stringContaining(
        ".agents/skills/better-supabase/references/who.md",
      ),
    ]);
    expect(sync.data["skills"]).toEqual([
      expect.objectContaining({ status: "updated", from: null }),
    ]);
    // The copy now has a record, so the file is the app's own from here on.
    expect((await skills("install")).warnings).toBeUndefined();
  });

  it("ignores a manifest entry that points outside the skill", async () => {
    await release("0.102.0");
    await skills("install", "--for", "claude");
    await files(dir, {
      "victim.md": "",
      ".claude/skills/better-supabase/.better-supabase.json": JSON.stringify({
        library: "better-supabase",
        files: {
          "../../../victim.md":
            "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        },
      }),
    });

    expect((await skills("install")).code).toBe(0);
    expect(await readFile(join(dir, "victim.md"), "utf-8")).toBe("");
  });

  it("syncs the folders that hold a copy and the configured ones", async () => {
    await release("0.101.0");
    await files(dir, { ".cursor/rules/.keep": "" });
    await skills("install", "--for", "claude");

    expect((await skills("install")).data["agents"]).toEqual(["claude"]);

    await files(dir, {
      "better-supabase.config.json": JSON.stringify({
        tooling: { skills: { agents: ["agents"] } },
      }),
    });

    expect((await skills("install")).data["agents"]).toEqual([
      "claude",
      "agents",
    ]);
    expect((await skills("install", "--for", "cursor")).data["agents"]).toEqual(
      ["cursor"],
    );
  });

  it("points at the upgrade steps a copy moved past", async () => {
    await release("0.101.0", {
      "better-supabase/upgrades/0.101-to-0.102/instructions.md": step(
        "0.101",
        "0.102",
        "renamed",
      ),
    });
    await skills("install", "--for", "claude");
    await release(VERSION);

    expect((await skills("install")).next).toEqual([
      expect.objectContaining({
        command: "better-supabase skills steps --from 0.101.0",
      }),
    ]);
  });
});

describe("skills list", () => {
  it("shows the shipped version beside each installed copy", async () => {
    await release("0.102.0");
    await files(dir, {
      ".claude/skills/better-supabase/SKILL.md": skill(
        "better-supabase",
        "0.101.0",
      ),
      ".agents/skills/better-supabase/SKILL.md": skill("better-supabase"),
      ".cursor/skills/better-supabase/SKILL.md": skill(
        "better-supabase",
        "0.102.0",
      ),
    });

    const listed = await skills("list");

    expect(listed.data["skills"]).toEqual([
      {
        name: "better-supabase",
        description: "Does better-supabase.",
        version: "0.102.0",
        installed: [
          {
            agent: "cursor",
            path: ".cursor/skills/better-supabase",
            version: "0.102.0",
            current: true,
          },
          {
            agent: "claude",
            path: ".claude/skills/better-supabase",
            version: "0.101.0",
            current: false,
          },
          {
            agent: "agents",
            path: ".agents/skills/better-supabase",
            version: null,
            current: false,
          },
        ],
      },
    ]);
    expect(listed.next).toEqual([
      expect.objectContaining({ command: "better-supabase skills install" }),
    ]);
  });
});

describe("skills steps", () => {
  beforeEach(async () => {
    await release("0.103.0", {
      "better-supabase/upgrades/0.99-to-0.100/instructions.md": step(
        "0.99",
        "0.100",
        "first",
      ),
      "better-supabase/upgrades/0.101-to-0.102/instructions.md": step(
        "0.101",
        "0.102",
        "second",
      ),
    });
  });

  it("lists the steps after --from up to --to, oldest first", async () => {
    const all = await skills("steps", "--from", "0.99.4");

    expect(all.data).toMatchObject({
      from: "0.99.4",
      to: VERSION,
      steps: [
        {
          from: "0.99",
          to: "0.100",
          breaking: { first: "Says first." },
          codemods: ["better-supabase codemod read-many"],
          file: join(
            source,
            "better-supabase/upgrades/0.99-to-0.100/instructions.md",
          ),
        },
        { to: "0.102" },
      ],
    });
    expect(
      (await skills("steps", "--from", "0.100.0", "--to", "0.101.9")).data[
        "steps"
      ],
    ).toEqual([]);
  });

  it("starts at the oldest installed copy without --from", async () => {
    expect((await skills("steps")).code).toBe(2);

    await files(dir, {
      ".claude/skills/better-supabase/SKILL.md": skill(
        "better-supabase",
        "0.101.0",
      ),
    });

    expect((await skills("steps")).data).toMatchObject({
      from: "0.101.0",
      steps: [{ to: "0.102" }],
    });

    await files(dir, {
      ".claude/skills/better-supabase/SKILL.md": skill(
        "better-supabase",
        VERSION,
      ),
    });

    expect((await skills("steps")).code).toBe(2);
  });

  it("sends an app below the upgrade floor to 0.95 first", async () => {
    expect((await skills("steps", "--from", "0.80.0")).warnings).toEqual([
      expect.stringContaining("npx better-supabase@0.95 upgrade"),
    ]);
  });

  it.each([
    ["steps", "--from", "next"],
    ["steps", "--from", "0.101.0", "--to", "99.0.0"],
    ["steps", "--from", "0.102.0", "--to", "0.101.0"],
  ])("refuses %s %s %s", async (...args) => {
    expect((await skills(...args)).code).toBe(2);
  });

  it("names the step file it can't read", async () => {
    await files(source, {
      "better-supabase/upgrades/0.99-to-0.100/instructions.md": "# No fields\n",
    });

    const result = await run([
      "skills",
      "steps",
      "--from",
      "0.99.0",
      "--source",
      source,
      "--cwd",
      dir,
    ]);

    expect(result.code).toBe(1);
    expect(result.stderr).toContain("0.99-to-0.100/instructions.md");
  });
});

describe("a skills folder shared through a symlink", () => {
  it("syncs through the link", async () => {
    await release("0.101.0");
    await skills("install", "--for", "agents");
    await mkdir(join(dir, ".claude"));
    await symlink("../.agents/skills", join(dir, ".claude/skills"));
    await release("0.102.0");

    expect((await skills("install")).data["agents"]).toEqual([
      "claude",
      "agents",
    ]);
    expect((await skills("install", "--check")).code).toBe(0);
  });
});

describe("skills in the home directory", () => {
  it("installs and lists copies there with --global", async () => {
    await release("0.102.0");
    const home = join(dir, "home");

    const at = (...args: string[]) =>
      run(["skills", ...args, "--global", "--source", source, "--cwd", dir], {
        env: { HOME: home },
      });

    const installed = await at("install", "--for", "claude,claude");

    expect(installed.code).toBe(0);
    expect(installed.stdout).toContain(`Installed under ${home}.`);
    expect(
      await readFile(
        join(home, ".claude/skills/better-supabase/SKILL.md"),
        "utf-8",
      ),
    ).toContain("0.102.0");

    await release("0.103.0");
    const listed = await at("list");

    expect(listed.stdout).toContain(
      ".claude/skills/better-supabase: 0.102.0, stale",
    );
    expect(listed.stdout + listed.stderr).toContain(
      "better-supabase skills install --global",
    );
  });
});

describe("skills without a version", () => {
  it("installs, lists and retires them", async () => {
    await files(source, {
      "better-supabase/SKILL.md": skill("better-supabase"),
      "better-supabase-old/SKILL.md": skill("better-supabase-old"),
    });

    const text = (...args: string[]) =>
      run(["skills", ...args, "--source", source, "--cwd", dir]);

    expect((await text("install", "--for", "claude")).stdout).toContain(
      "added at an unknown version (better-supabase, better-supabase-old)",
    );

    const listed = await text("list");

    expect(listed.stdout).toContain("better-supabase (no version)");
    expect(listed.stdout).toContain(
      ".claude/skills/better-supabase: unknown version\n",
    );

    await rm(join(source, "better-supabase-old"), { recursive: true });

    expect((await skills("install")).data["skills"]).toContainEqual(
      expect.objectContaining({
        name: "better-supabase-old",
        status: "removed",
        from: null,
      }),
    );
  });
});

describe("what skills refuses", () => {
  it("names an agent it does not know", async () => {
    await release("0.102.0");

    const result = await run([
      "skills",
      "install",
      "--for",
      "claude,emacs",
      "--source",
      source,
      "--cwd",
      dir,
    ]);

    expect(result.code).toBe(2);
    expect(result.stderr).toContain("Unknown agent emacs");
  });

  it("treats a manifest that is not its own as no record", async () => {
    await release("0.102.0");
    await files(dir, {
      ".claude/skills/better-supabase/SKILL.md": skill("better-supabase"),
      ".claude/skills/better-supabase/.better-supabase.json": "{",
      ".agents/skills/better-supabase/SKILL.md": skill("better-supabase"),
      ".agents/skills/better-supabase/.better-supabase.json":
        '{ "library": "other", "files": {} }',
    });

    expect((await skills("list")).data["skills"]).toEqual([
      expect.objectContaining({
        installed: [
          expect.objectContaining({ agent: "claude", version: null }),
          expect.objectContaining({ agent: "agents", version: null }),
        ],
      }),
    ]);
  });
});
