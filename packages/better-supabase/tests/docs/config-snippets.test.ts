import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { configIssues } from "../../src/cli/config-schema.ts";

const ROOTS = [
  "../../../../apps/docs/content/docs",
  "../../skills",
  "../../README.md",
].map((path) => fileURLToPath(new URL(path, import.meta.url)));

function pages(path: string): string[] {
  if (statSync(path).isFile()) {
    return [path];
  }

  return readdirSync(path).flatMap((name) => {
    const child = join(path, name);

    return statSync(child).isDirectory()
      ? pages(child)
      : /\.mdx?$/u.test(name)
        ? [child]
        : [];
  });
}

/** A fenced code block in any language: its indent, info string and body. */
const FENCE = /^([ \t]*)```([^\n]*)\n([\s\S]*?)^\1```/gmu;

/** A `blocks:` key followed by `{` at the start of a line of a fragment. */
const FRAGMENT_OBJECT_FORM = /^"?blocks"?: ?\{/mu;

/**
 * A `blocks:` key followed by `{` at the top level of a whole config: indented
 * two spaces inside `defineConfig({`, or at the start of a line.
 */
const CONFIG_OBJECT_FORM = /^(?: {2})?"?blocks"?: ?\{/mu;

/**
 * Whether a code block writes `blocks` in the object form. Every code block
 * that contains `blocks:` counts, whatever its language or title: a `blocks:`
 * at the start of a line is a fragment of a config, since the client and API
 * options of the same name sit inside a call. Inside `defineConfig(` or under a
 * `better-supabase.config` title, the config's own key is two spaces in.
 */
function objectForm(indent: string, meta: string, body: string): boolean {
  if (!/\bblocks"?:/u.test(body)) {
    return false;
  }

  const lines = body
    .split("\n")
    .map((line) => (line.startsWith(indent) ? line.slice(indent.length) : line))
    .join("\n");

  const config =
    lines.includes("defineConfig(") || meta.includes("better-supabase.config");

  return (config ? CONFIG_OBJECT_FORM : FRAGMENT_OBJECT_FORM).test(lines);
}

describe("config snippets in the docs and skills", () => {
  it("are rejected by the loader in the object form", () => {
    expect(configIssues({ blocks: { trash: {} } })).toEqual([
      expect.stringContaining("blocks is a list"),
    ]);
  });

  it("count a fragment in any code block, and leave options of the same name", () => {
    expect(objectForm("", "ts", "blocks: {\n  trash: {},\n}")).toBe(true);
    expect(objectForm("  ", "", "  blocks: { trash: {} },")).toBe(true);
    expect(
      objectForm(
        "",
        "ts",
        "defineConfig({\n  blocks: {\n    trash: {},\n  },\n});",
      ),
    ).toBe(true);
    expect(
      objectForm(
        "",
        'jsonc title="better-supabase.config.jsonc"',
        '{\n  "blocks": {}\n}',
      ),
    ).toBe(true);
    expect(objectForm("", "ts", 'blocks: ["trash"],')).toBe(false);
    expect(
      objectForm("", "ts", "createClient(app, {\n  blocks: { comments },\n});"),
    ).toBe(false);
  });

  it("write blocks as a list, the only form the loader accepts", () => {
    const found = ROOTS.flatMap(pages).flatMap((file) =>
      [...readFileSync(file, "utf-8").matchAll(FENCE)].flatMap(
        ([, indent = "", meta = "", body = ""]) =>
          objectForm(indent, meta, body) ? [file] : [],
      ),
    );

    expect(found).toEqual([]);
  });
});
