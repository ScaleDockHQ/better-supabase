import { readdir, readFile } from "node:fs/promises";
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

describe("supabase-js clients in src", () => {
  it("turn off the token refresh timer outside the browser session client", async () => {
    const missing: string[] = [];
    let checked = 0;

    for (const file of await sources(SRC)) {
      const source = await readFile(new URL(file, SRC), "utf-8");

      const imported =
        /import\s*\{([^}]*)\}\s*from\s*"@supabase\/supabase-js"/.exec(source);

      const local = imported?.[1]
        ?.split(",")
        .map((name) => name.trim())
        .find((name) => /^createClient(\s+as\s+\w+)?$/.test(name));

      if (local === undefined || SESSION_CLIENTS.has(file)) {
        continue;
      }

      const name = local.split(/\s+as\s+/).at(-1) ?? "createClient";

      for (const match of source.matchAll(new RegExp(`\\b${name}\\(`, "g"))) {
        const call = argumentsAt(source, match.index + name.length);
        checked += 1;

        // A client built with `accessToken` has no Auth client at all.
        if (
          !/autoRefreshToken:\s*false/.test(call) &&
          !/\baccessToken:/.test(call) &&
          !/\bstateless\b/.test(call)
        ) {
          missing.push(file);
        }
      }
    }

    expect(checked).toBeGreaterThan(3);
    expect(missing).toEqual([]);
  });
});
