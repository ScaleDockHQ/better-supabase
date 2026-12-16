import { expect, test } from "vitest";

import { readTree, ROOT } from "./fixture.ts";

const FUNCTION =
  /\bcreate\s+(?:or\s+replace\s+)?function\s+([\w".]+)\s*\(([^)]*(?:\([^)]*\)[^)]*)*)\)\s*(?:returns|language)\b.*?\bas\s+(\$\w*\$)(.*?)\3/gis;

/** Each function's last body in `files`, by its name and argument count. */
function bodies(files: readonly string[]): ReadonlyMap<string, string> {
  return new Map(
    files.flatMap((text) =>
      [...text.matchAll(FUNCTION)].map((match) => {
        const list = match[2]!.replaceAll(/\([^)]*\)/g, "").trim();
        const count = list === "" ? 0 : list.split(",").length;
        const name = match[1]!.replaceAll('"', "").toLowerCase();

        return [
          `${name}/${String(count)}`,
          match[4]!.replaceAll(/\s+/g, " ").trim(),
        ] as const;
      }),
    ),
  );
}

// The nightly sync needs Docker and minutes. Doctor compares tables, so a module
// file that changed only a function body passed every pull request check.
test("migrates the function bodies of the schema files", async () => {
  const tree = [...(await readTree(ROOT))].toSorted(([a], [b]) =>
    a.localeCompare(b, "en"),
  );

  const under = (folder: string): string[] =>
    tree
      .filter(([path]) => path.startsWith(folder) && path.endsWith(".sql"))
      .map(([, text]) => text);

  const declared = bodies(under("supabase/schemas/"));
  const migrated = bodies(under("supabase/migrations/"));

  const stale = [...declared]
    .filter(([name, body]) => migrated.get(name) !== body)
    .map(([name]) => name);

  expect(declared.size).toBeGreaterThan(50);
  expect(
    stale,
    "Add a migration: these functions differ from the schema files",
  ).toStrictEqual([]);
});
