import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { builtinModules } from "node:module";
import { dirname, resolve } from "node:path";
import { describe, expect, it } from "vitest";

const PACKAGE = resolve(import.meta.dirname, "../..");

/**
 * What a `"use workflow"` function may import from this package: the workflow
 * sandbox has no Node.js modules, and `next build` fails with
 * `node-js-module-in-workflow` on any it finds in the closure.
 */
const ALLOWED = new Set(["workflow", "workflow/errors"]);

// Value imports and re-exports; `import type` and `export type` are erased.
const SPECIFIER =
  /(?:^|\n)\s*(?:import|export)\s+(?!type\b)(?:[^"';]*?\sfrom\s*)?["']([^"']+)["']|\bimport\(\s*["']([^"']+)["']\s*\)/g;

/** The bare specifiers in the import closure of `entry`. */
async function closure(entry: string): Promise<Set<string>> {
  const seen = new Set<string>();
  const external = new Set<string>();
  const queue = [entry];

  while (queue.length > 0) {
    const file = queue.pop()!;

    if (seen.has(file)) {
      continue;
    }

    seen.add(file);
    const text = await readFile(file, "utf-8");

    for (const match of text.matchAll(SPECIFIER)) {
      const specifier = match[1] ?? match[2]!;

      if (specifier.startsWith(".")) {
        queue.push(resolve(dirname(file), specifier));
      } else {
        external.add(specifier);
      }
    }
  }

  return external;
}

const isNodeOnly = (specifier: string): boolean =>
  specifier.startsWith("node:") || builtinModules.includes(specifier);

describe("better-supabase/workflow-sdk/workflow", () => {
  it("imports only workflow and workflow/errors from source", async () => {
    const external = await closure(
      resolve(PACKAGE, "src/workflow-sdk/workflow/index.ts"),
    );

    expect([...external].filter(isNodeOnly)).toEqual([]);
    expect([...external].filter((name) => !ALLOWED.has(name))).toEqual([]);
    expect(external).toContain("workflow");
  });

  it("exports create and wait but not wake", async () => {
    const entry = await import("../../src/workflow-sdk/workflow/index.ts");

    expect(Object.keys(entry)).toEqual(["approvalWaiter"]);
    expect(Object.keys(entry.approvalWaiter).toSorted()).toEqual([
      "create",
      "wait",
    ]);
  });

  const DIST = resolve(PACKAGE, "dist/workflow-sdk/workflow/index.js");

  it.skipIf(!existsSync(DIST))(
    "imports only workflow and workflow/errors once built",
    async () => {
      const external = await closure(DIST);

      expect([...external].filter((name) => !ALLOWED.has(name))).toEqual([]);
    },
  );
});
