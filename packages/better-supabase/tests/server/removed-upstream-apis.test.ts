import { globSync, readFileSync } from "node:fs";
import { relative, resolve } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";

import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const ROOT = resolve(import.meta.dirname, "../../../..");

// `@supabase/server` deprecated its Hono, H3, Elysia and NestJS adapters on
// 2026-10-05 and removes them on 2026-12-01. Request handling runs on
// `@supabase/middleware` entries and the framework bridges in `src/bridges`
// (ADR 0008); a re-import would break the build the day the adapters go.
const REMOVED =
  /@supabase\/server\/adapters(?:\/|["'`])|from\s+["']@supabase\/server\/(?:hono|h3|elysia|nestjs)["']/;

const SOURCES = [
  "packages/better-supabase/src/**/*.{ts,tsx,mts}",
  "packages/better-supabase/package.json",
  "apps/*/src/**/*.{ts,tsx,mts}",
  "apps/examples/**/src/**/*.{ts,tsx,mts}",
  "apps/*/package.json",
  "apps/examples/**/package.json",
  "tests/*/src/**/*.{ts,tsx,mts}",
  "scripts/**/*.ts",
];

const files = SOURCES.flatMap((pattern) =>
  globSync(pattern, {
    cwd: ROOT,
    exclude: (name) => name === "node_modules" || name === ".next",
  }),
).filter((file) => !file.endsWith("removed-upstream-apis.test.ts"));

describe("removed @supabase/server adapters", () => {
  it("scans the library, the apps and the scripts", () => {
    expect(files.length).toBeGreaterThan(100);
  });

  it("no source or manifest imports one", () => {
    const hits = files.filter((file) =>
      REMOVED.test(readFileSync(resolve(ROOT, file), "utf-8")),
    );

    expect(hits.map((file) => relative(".", file))).toEqual([]);
  });

  it("the pattern matches the adapters it guards against", () => {
    for (const spec of [
      'import { withSupabase } from "@supabase/server/adapters/hono";',
      "import('@supabase/server/adapters/h3')",
      '"@supabase/server/adapters/nestjs": "x"',
    ]) {
      expect(REMOVED.test(spec)).toBe(true);
    }

    expect(
      REMOVED.test('import { x } from "@supabase/server/middleware/postgres";'),
    ).toBe(false);
  });
});

/** Supabase owns these schemas and grants its API roles itself. */
const SUPABASE_SCHEMAS = ["storage.", "realtime."];

/** Policies for `anon` or `authenticated` with no grant to that role. */
function ungranted(text: string): string[] {
  const missing = new Set<string>();

  for (const match of text.matchAll(
    /create policy\s+(?:"[^"]+"|\w+)\s+on\s+([\w."]+)([^;]*?);/gis,
  )) {
    const table = match[1]!.replaceAll('"', "");

    if (SUPABASE_SCHEMAS.some((schema) => table.startsWith(schema))) {
      continue;
    }

    const bare = table.split(".").pop()!;

    const roles =
      /\bto\s+([\w, ]+?)(?:\s+using|\s+with\s+check|$)/is
        .exec(match[2]!)?.[1]
        ?.split(",")
        .map((role) => role.trim().toLowerCase()) ?? [];

    for (const role of roles.filter(
      (name) => name === "anon" || name === "authenticated",
    )) {
      const granted = new RegExp(
        String.raw`grant [^;]*? on (?:table )?(?:"?\w+"?\.)?"?${bare}"? to [^;]*\b${role}\b`,
        "i",
      );

      if (!granted.test(text)) {
        missing.add(`${table} to ${role}`);
      }
    }
  }

  return [...missing];
}

describe("generated SQL grants every table a policy opens to the API", () => {
  let text = "";

  // Rendering every module takes a few seconds; the hook pays for it once.
  beforeAll(() => {
    const names = Object.keys(SQL_MODULES).filter((name) => name !== "pgtap");

    text = renderBlocks(names, {
      modules: { usage: { options: { history: true } } },
    })
      .filter((file) => file.kind === "schema")
      .map((file) => file.contents.replaceAll(/--[^\n]*/g, ""))
      .join("\n");
  }, 120_000);

  it("renders policies to check", () => {
    expect(text.match(/create policy/gi)?.length).toBeGreaterThan(1000);
  });

  it("each anon or authenticated policy has a grant on its table", () => {
    expect(ungranted(text)).toEqual([]);
  });

  it("reports a policy whose table has no grant", () => {
    expect(
      ungranted(
        'create policy "p" on public.notes for select to authenticated using (true);',
      ),
    ).toEqual(["public.notes to authenticated"]);

    expect(
      ungranted(
        'create policy "p" on public.notes for select to authenticated using (true);\ngrant select on public.notes to authenticated;',
      ),
    ).toEqual([]);
  });
});
