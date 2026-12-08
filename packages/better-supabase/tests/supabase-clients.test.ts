import { readdir, readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const SRC = new URL("../src/", import.meta.url);

/**
 * Supabase-js clients that hold a user session in the browser, where the timer
 * that refreshes the token is wanted.
 */
const SESSION_CLIENTS = new Set(["client/index.ts"]);

async function sources(dir: URL, prefix = ""): Promise<string[]> {
  const entries = await readdir(dir, { withFileTypes: true });
  const files: string[] = [];

  for (const entry of entries) {
    const path = `${prefix}${entry.name}`;

    if (entry.isDirectory()) {
      files.push(
        ...(await sources(new URL(`${entry.name}/`, dir), `${path}/`)),
      );
    } else if (path.endsWith(".ts") && !path.startsWith("cli/")) {
      files.push(path);
    }
  }

  return files;
}

/** The text from `(` to its matching `)`. */
function argumentsAt(source: string, open: number): string {
  let depth = 0;

  for (let index = open; index < source.length; index += 1) {
    const char = source[index];

    if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;

      if (depth === 0) {
        return source.slice(open, index + 1);
      }
    }
  }

  return source.slice(open);
}

/**
 * The client factories src imports. `forced` ones turn the refresh timer off
 * themselves, after the caller's `auth` options, which the second test checks
 * in the installed package.
 */
const FACTORIES = [
  { from: "@supabase/supabase-js", name: "createClient", forced: false },
  { from: "@supabase/ssr", name: "createBrowserClient", forced: false },
  { from: "@supabase/ssr", name: "createServerClient", forced: true },
  { from: "@supabase/server/core", name: "createContextClient", forced: true },
  { from: "@supabase/server/core", name: "createAdminClient", forced: true },
] as const;

/** The local name `source` imports `name` from `from` under, if it does. */
function importedAs(
  source: string,
  from: string,
  name: string,
): string | undefined {
  const escaped = from.replaceAll(/[/.]/g, String.raw`\$&`);

  const imported = new RegExp(
    String.raw`import\s*\{([^}]*)\}\s*from\s*"${escaped}"`,
  ).exec(source);

  const local = imported?.[1]
    ?.split(",")
    .map((entry) => entry.trim())
    .find((entry) =>
      new RegExp(String.raw`^${name}(\s+as\s+\w+)?$`).test(entry),
    );

  return local?.split(/\s+as\s+/).at(-1);
}

describe("supabase-js clients in src", () => {
  it("turn off the token refresh timer outside the browser session client", async () => {
    const missing: string[] = [];
    const counted = new Map<string, number>();

    for (const file of await sources(SRC)) {
      const source = await readFile(new URL(file, SRC), "utf-8");

      for (const factory of FACTORIES) {
        const name = importedAs(source, factory.from, factory.name);

        if (name === undefined || SESSION_CLIENTS.has(file)) {
          continue;
        }

        for (const match of source.matchAll(new RegExp(`\\b${name}\\(`, "g"))) {
          const call = argumentsAt(source, match.index + name.length);

          counted.set(factory.name, (counted.get(factory.name) ?? 0) + 1);

          // A client built with `accessToken` has no Auth client at all.
          if (
            !factory.forced &&
            !/autoRefreshToken:\s*false/.test(call) &&
            !/\baccessToken:/.test(call) &&
            !/\bstateless\b/.test(call)
          ) {
            missing.push(`${file} ${factory.name}`);
          }
        }
      }
    }

    expect(counted.get("createClient")).toBeGreaterThan(3);
    expect(counted.get("createServerClient")).toBeGreaterThan(0);
    expect(counted.get("createContextClient")).toBeGreaterThan(0);
    expect(missing).toEqual([]);
  });

  it.each([
    ["@supabase/ssr", /createServerClient\.js$/],
    ["@supabase/server/core", /^create-(context|admin)-client-.*\.mjs$/],
  ] as const)(
    "%s forces autoRefreshToken false after the caller's auth options",
    async (from, pattern) => {
      const entry = fileURLToPath(import.meta.resolve(from));

      const dir =
        from === "@supabase/ssr" ? dirname(entry) : dirname(dirname(entry));

      const files = (await readdir(dir)).filter((name) => pattern.test(name));

      expect(files.length).toBeGreaterThan(0);

      for (const name of files) {
        const text = await readFile(join(dir, name), "utf-8");
        const spread = text.indexOf("auth,", text.indexOf("auth: {"));
        const forced = text.indexOf("autoRefreshToken: false", spread);

        expect(spread).toBeGreaterThan(-1);
        expect(forced).toBeGreaterThan(spread);
      }
    },
  );
});
