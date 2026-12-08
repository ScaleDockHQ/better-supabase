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

const FENCE =
  /^([ \t]*)```(?:ts|tsx|typescript|js)([^\n]*)\n([\s\S]*?)^\1```/gmu;

/**
 * A `blocks:` key followed by `{` at the top level of a config: indented two
 * spaces inside `defineConfig({`, or at the start of a fragment the page titles
 * `better-supabase.config.ts`.
 */
const OBJECT_FORM = /^(?: {2})?blocks: \{/mu;

describe("config snippets in the docs and skills", () => {
  it("are rejected by the loader in the object form", () => {
    expect(configIssues({ blocks: { trash: {} } })).toEqual([
      expect.stringContaining("blocks is a list"),
    ]);
  });

  it("write blocks as a list, the only form the loader accepts", () => {
    const found = ROOTS.flatMap(pages).flatMap((file) =>
      [...readFileSync(file, "utf-8").matchAll(FENCE)].flatMap(
        ([, , meta = "", body = ""]) =>
          (body.includes("defineConfig(") ||
            meta.includes("better-supabase.config")) &&
          OBJECT_FORM.test(body)
            ? [file]
            : [],
      ),
    );

    expect(found).toEqual([]);
  });
});
