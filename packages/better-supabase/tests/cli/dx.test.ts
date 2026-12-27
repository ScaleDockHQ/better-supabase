/* oxlint-disable eslint/no-bitwise -- file permissions are the low 9 bits of `mode`. */

import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import {
  chmod,
  mkdir,
  mkdtemp,
  readFile,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { TemplateContext } from "../../src/cli/templates.ts";

import { mergeEnv } from "../../src/cli/commands/env.ts";
import { run } from "../../src/cli/core/run.ts";
import { getSkills } from "../../src/cli/skills/shipped.ts";
import {
  baseFiles,
  INTEGRATIONS,
  resolveIntegrations,
  TEMPLATES,
} from "../../src/cli/templates.ts";
import { libraryFixture } from "./fixtures/library.ts";

/**
 * Better-supabase, whose source the generated code and templates compile
 * against.
 */
const packageRoot = fileURLToPath(libraryFixture("../../"));
const src = join(packageRoot, "src");

let dir: string;

beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "better-supabase-dx-"));
});

afterEach(async () => {
  await rm(dir, { recursive: true, force: true });
});

async function project(
  dependencies: Record<string, string>,
  extra: Record<string, string> = {},
): Promise<void> {
  await writeFile(
    join(dir, "package.json"),
    JSON.stringify({ name: "app", dependencies }),
  );
  await writeFile(join(dir, "pnpm-lock.yaml"), "");

  for (const [path, contents] of Object.entries(extra)) {
    await mkdir(dirname(join(dir, path)), { recursive: true });
    await writeFile(join(dir, path), contents);
  }
}

describe("init and add", () => {
  it("detects the framework, writes glue and keeps existing files", async () => {
    await project(
      { next: "16.0.0", "@tanstack/react-query": "5.0.0", pg: "8" },
      { "src/lib/supabase/generated.ts": "// generated\n" },
    );
    const init = await run(["init", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(init.stdout).toContain("Found next, tanstack-query.");

    for (const path of [
      "better-supabase.config.ts",
      "src/lib/supabase/index.ts",
      "src/lib/supabase/client.ts",
      "src/lib/supabase/server.ts",
      "src/proxy.ts",
      "src/app/providers.tsx",
      "src/lib/hooks.ts",
    ]) {
      expect({ path, exists: existsSync(join(dir, path)) }).toEqual({
        path,
        exists: true,
      });
    }

    expect(
      await readFile(join(dir, "src/lib/supabase/index.ts"), "utf-8"),
    ).toContain("from './generated'");
    expect(
      await readFile(join(dir, "src/lib/supabase/client.ts"), "utf-8"),
    ).toContain("process.env.NEXT_PUBLIC_SUPABASE_URL!");
    expect(init.stderr).toContain(
      "pnpm add better-supabase @supabase/supabase-js @supabase/ssr",
    );
    expect(init.stderr).not.toContain("pnpm add -D pg");
    expect(
      await readFile(join(dir, "src/lib/supabase/generated.ts"), "utf-8"),
    ).toBe("// generated\n");

    await writeFile(join(dir, "src/proxy.ts"), "// mine\n");
    await rm(join(dir, "better-supabase.config.ts"));
    await writeFile(
      join(dir, "better-supabase.config.json"),
      '{"gen": {"file": "src/db/generated.ts"}}',
    );
    const again = await run(["init", "--cwd", dir]);

    expect(again.stderr).not.toMatch(/^! /m);
    expect(again.stdout).toContain(
      "Skipped src/proxy.ts (exists; pass --force to overwrite)",
    );
    expect(await readFile(join(dir, "src/proxy.ts"), "utf-8")).toBe(
      "// mine\n",
    );
  });

  it("points --lite at Supabase Lite's CLI and the lite backend", async () => {
    await project({});
    const init = await run(["init", "--lite", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(init.stderr).toContain("pnpm add -D @supabase/lite@0.11");
    expect(init.stderr).not.toContain("pnpm add -D pg");
    expect(init.stderr).toContain("npx lite init");
    expect(init.stdout).toContain("npx lite dev");
    expect(init.stdout).toContain("SUPABASE_JWT_SECRET");
    expect(init.stdout).toContain("Pass backend: 'lite'");
    expect(init.stdout).not.toContain("supabase start");
  });

  it("turns the content mapper on with --content-mapper", async () => {
    await project(
      {},
      {
        "package.json": JSON.stringify(
          { name: "app", scripts: { typecheck: "tsc --noEmit" } },
          null,
          2,
        ),
        "tsconfig.json": '{\n  "compilerOptions": { "strict": true }\n}\n',
      },
    );
    const init = await run(["init", "--content-mapper", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(
      await readFile(join(dir, "better-supabase.config.ts"), "utf-8"),
    ).toContain("contentMapper: true");
    expect(
      JSON.parse(await readFile(join(dir, "tsconfig.json"), "utf-8")),
    ).toEqual({
      compilerOptions: { strict: true },
      contentMappers: [{ package: "better-supabase", extensions: [".bsb"] }],
    });
    expect(
      JSON.parse(await readFile(join(dir, "package.json"), "utf-8")).scripts,
    ).toEqual({ typecheck: "tsc --runExternalCode --noEmit" });

    await writeFile(
      join(dir, "tsconfig.json"),
      '{\n  // mine\n  "compilerOptions": {}\n}\n',
    );

    const again = await run([
      "init",
      "--content-mapper",
      "--force",
      "--cwd",
      dir,
    ]);

    expect(again.stdout).toContain(
      'Add "contentMappers": [{"package":"better-supabase","extensions":[".bsb"]}] to tsconfig.json',
    );
    expect(await readFile(join(dir, "tsconfig.json"), "utf-8")).toContain(
      "// mine",
    );
  });

  it("writes into the workspace package passed with --package", async () => {
    await project(
      {},
      {
        "pnpm-workspace.yaml": "packages:\n  - apps/*\n  - packages/*\n",
        "apps/web/package.json": JSON.stringify({
          name: "@acme/web",
          dependencies: { next: "16.0.0" },
        }),
        "apps/web/src/app/page.tsx": "export default function Page() {}\n",
        "packages/runtime/package.json": JSON.stringify({
          name: "@acme/runtime",
        }),
        "supabase/config.toml": "",
      },
    );
    const refused = await run(["init", "--cwd", dir]);

    expect(refused.code).toBe(2);
    expect(refused.stderr).toContain(
      "pnpm-workspace.yaml makes this a workspace root. Pass --package with the package that owns the runtime (apps/web, packages/runtime)",
    );
    expect(
      (await run(["init", "--package", "apps/nope", "--cwd", dir])).code,
    ).toBe(2);

    const init = await run(["init", "--package", "apps/web/", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(init.stdout).toContain("Found next in apps/web.");
    expect(init.stdout).toContain("Created apps/web/better-supabase.config.ts");
    expect(existsSync(join(dir, "apps/web/src/lib/supabase/index.ts"))).toBe(
      true,
    );
    expect(existsSync(join(dir, "better-supabase.config.ts"))).toBe(false);
    expect(init.stderr).toContain(
      "pnpm --filter @acme/web add better-supabase @supabase/supabase-js @supabase/ssr",
    );
    expect(init.stderr).toContain("pnpm --filter @acme/web add -D pg");
    expect(init.stderr).not.toContain("supabase init");
    expect(init.stderr).toContain("better-supabase gen --cwd apps/web");

    await writeFile(
      join(dir, "apps/web/better-supabase.config.json"),
      '{"gen": {"file": "src/db/generated.ts"}}',
    );
    await rm(join(dir, "apps/web/better-supabase.config.ts"));

    const again = await run([
      "init",
      "--package",
      "apps/web",
      "--force",
      "--cwd",
      dir,
    ]);

    expect(again.code).toBe(0);
    expect(
      await readFile(join(dir, "apps/web/src/lib/supabase/index.ts"), "utf-8"),
    ).toContain("from '../../db/generated'");

    const here = await run([
      "init",
      "--package",
      ".",
      "--dry-run",
      "--cwd",
      dir,
    ]);

    expect(here.code).toBe(0);
    expect(here.stdout).toContain("Would create better-supabase.config.ts");
  });

  it("turns pg-delta on in supabase/config.toml", async () => {
    await project({}, { "supabase/config.toml": "[api]\nport = 54321\n" });
    const dry = await run(["init", "--dry-run", "--cwd", dir]);

    expect(dry.stdout).toContain(
      "Would enable pg-delta in supabase/config.toml",
    );
    expect(await readFile(join(dir, "supabase/config.toml"), "utf-8")).toBe(
      "[api]\nport = 54321\n",
    );

    const init = await run(["init", "--cwd", dir]);

    expect(init.stdout).toContain("Enabled pg-delta in supabase/config.toml");
    expect(await readFile(join(dir, "supabase/config.toml"), "utf-8")).toBe(
      "[api]\nport = 54321\n\n[experimental.pgdelta]\nenabled = true\n",
    );

    const again = await run(["init", "--cwd", dir]);

    expect(again.stdout).not.toContain("pg-delta");
  });

  it("writes sql.workflow and leaves config.toml alone for --workflow", async () => {
    const toml = "[api]\nport = 54321\n";
    await project({}, { "supabase/config.toml": toml });

    expect((await run(["init", "--workflow", "nope", "--cwd", dir])).code).toBe(
      2,
    );

    const init = await run(["init", "--workflow", "migrations", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(init.stdout).not.toContain("pg-delta");
    expect(await readFile(join(dir, "supabase/config.toml"), "utf-8")).toBe(
      toml,
    );
    expect(
      await readFile(join(dir, "better-supabase.config.ts"), "utf-8"),
    ).toContain("database: { sql: { workflow: 'migrations' } },");
  });

  it("keeps pg-delta off when config.toml turns it off", async () => {
    const off = "[experimental.pgdelta]\nenabled = false\n";
    await project({}, { "supabase/config.toml": off });
    const init = await run(["init", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(init.stdout).toContain(
      "Skipped supabase/config.toml (pg-delta is off;",
    );
    expect(await readFile(join(dir, "supabase/config.toml"), "utf-8")).toBe(
      off,
    );
  });

  it("adds integrations with their dependencies", async () => {
    await project({ hono: "4" });

    const add = await run([
      "add",
      "--integration",
      "mcp,orpc",
      "--cwd",
      dir,
      "--dry-run",
    ]);

    expect(add.code).toBe(0);
    expect(add.stdout).toContain(
      "Would create supabase/functions/mcp/index.ts",
    );
    expect(add.stdout).toContain("Would create router.ts");
    expect(add.stdout).toContain("pnpm add @orpc/server @supabase/server");
    expect(existsSync(join(dir, "router.ts"))).toBe(false);
    expect(
      (await run(["add", "--integration", "nope", "--cwd", dir])).code,
    ).toBe(2);
    expect(resolveIntegrations(["react"])).toEqual(["client", "react"]);
  });

  it("skips the app definition for Edge Function projects", async () => {
    await project({});
    const init = await run(["init", "--integration", "mcp", "--cwd", dir]);

    expect(init.code).toBe(0);
    expect(
      existsSync(join(dir, "supabase/functions/_shared/supabase.ts")),
    ).toBe(true);
    expect(existsSync(join(dir, "supabase/functions/mcp/server.ts"))).toBe(
      true,
    );
    expect(existsSync(join(dir, "lib/supabase/index.ts"))).toBe(false);
  });

  it("prints command help", async () => {
    const help = await run(["add", "--help"]);

    expect(help.stdout).toContain("Usage: better-supabase add [options]");

    for (const name of INTEGRATIONS) {
      expect(help.stdout).toContain(name);
    }
  });
});

describe("templates", () => {
  it("typecheck against the library", async () => {
    const root = join(packageRoot, "tmp", `templates-${process.pid}`);
    await rm(root, { recursive: true, force: true });

    const context: TemplateContext = {
      srcDir: "src",
      generated: "src/lib/supabase/generated.ts",
      tsExtensions: false,
      frameworks: ["next", "tanstack-query", "hono", "orpc"],
      version: "0.0.0",
    };

    const files = [
      ...baseFiles(context, "camel").filter(
        (file) =>
          file.path.endsWith(".ts") && !file.path.startsWith("better-supabase"),
      ),
      ...INTEGRATIONS.flatMap((name) => TEMPLATES[name].files(context)),
    ];

    const generated = (
      await readFile(
        join(packageRoot, "tests/fixtures/generated-camel.ts"),
        "utf-8",
      )
    )
      .replaceAll('"../../src/index.ts"', '"better-supabase"')
      .replace("./generated-camel.contract.js", "./contract.js");

    const contractModules = await Promise.all(
      ["json", "js", "d.ts"].map(async (extension) => ({
        path: `src/lib/supabase/contract.${extension}`,
        contents: (
          await readFile(
            join(
              packageRoot,
              `tests/fixtures/generated-camel.contract.${extension}`,
            ),
            "utf-8",
          )
        )
          .replaceAll('"../../src/index.ts"', '"better-supabase"')
          .replace("./generated-camel.contract.json", "./contract.json"),
      })),
    );

    const databaseTypes = await readFile(
      join(packageRoot, "tests/fixtures/database.types.ts"),
      "utf-8",
    );

    try {
      for (const file of [
        ...files,
        { path: context.generated, contents: generated },
        {
          // The fixture is one module; the templates import `schema` from the
          // default layout's schema module.
          path: context.generated.replace(/\.ts$/, "-schema.ts"),
          contents: 'export { schema } from "./generated.ts";\n',
        },
        ...contractModules,
        {
          path: context.generated.replace(/[^/]+$/, "database.types.ts"),
          contents: databaseTypes,
        },
        {
          path: "deno.d.ts",
          contents:
            "declare const Deno: { serve(handler: (request: Request) => Response | Promise<Response>): unknown };\n",
        },
        {
          path: "server-only.d.ts",
          contents: "declare module 'server-only';\n",
        },
        {
          path: "expo-secure-store.d.ts",
          contents:
            "declare module 'expo-secure-store' {\n  export function getItemAsync(key: string): Promise<string | null>;\n  export function setItemAsync(key: string, value: string): Promise<void>;\n  export function deleteItemAsync(key: string): Promise<void>;\n}\n",
        },
        {
          path: "react-native.d.ts",
          contents:
            "declare module 'react-native' {\n  export const AppState: {\n    currentState: 'active' | 'background' | 'inactive';\n    addEventListener(type: 'change', listener: (state: 'active' | 'background' | 'inactive') => void): { remove(): void };\n  };\n}\n",
        },
        {
          path: "tsconfig.json",
          contents: JSON.stringify({
            extends: join(packageRoot, "tsconfig.json"),
            compilerOptions: {
              noEmit: true,
              module: "esnext",
              moduleResolution: "bundler",
              declaration: false,
              isolatedDeclarations: false,
              // Templates read NEXT_PUBLIC_* as `process.env.NAME` so Next
              // can inline them; consumers' ProcessEnv has no such keys.
              noPropertyAccessFromIndexSignature: false,
              rootDir: packageRoot,
              paths: {
                "better-supabase": [join(src, "index.ts")],
                "better-supabase/*": [join(src, "*", "index.ts")],
                "@supabase/supabase-js": [
                  join(packageRoot, "node_modules/@supabase/supabase-js"),
                ],
              },
            },
            include: ["**/*.ts", "**/*.tsx"],
          }),
        },
      ]) {
        await mkdir(dirname(join(root, file.path)), { recursive: true });
        await writeFile(join(root, file.path), file.contents);
      }

      const tsc = join(packageRoot, "node_modules/.bin/tsc");

      const result = await promisify(execFile)(
        tsc,
        ["--noEmit", "-p", join(root, "tsconfig.json")],
        { cwd: root },
      ).then(
        () => ({ code: 0, output: "" }),
        (error: unknown) => {
          const failure = error as { code?: number; stdout?: string };

          return { code: failure.code ?? 1, output: failure.stdout ?? "" };
        },
      );

      expect(result.output).toBe("");
      expect(result.code).toBe(0);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  }, 120_000);
});

describe("env", () => {
  const status = {
    API_URL: "http://127.0.0.1:54321",
    DB_URL: "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
    PUBLISHABLE_KEY: "sb_publishable_test",
    SECRET_KEY: "sb_secret_test",
    JWT_SECRET: "jwt-secret-test",
  };

  it("merges the stack into .env.local without printing values", async () => {
    await project(
      { next: "16" },
      {
        "status.json": JSON.stringify(status),
        ".env.local": "OTHER=1\nNEXT_PUBLIC_SUPABASE_URL=old\n",
        ".gitignore": ".env*.local\n",
      },
    );

    const result = await run([
      "dev",
      "env",
      "--status-file",
      "status.json",
      "--cwd",
      dir,
    ]);

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY");
    expect(result.stdout).not.toContain("sb_secret_test");
    expect(result.stdout).not.toContain("Warning");

    const written = await readFile(join(dir, ".env.local"), "utf-8");

    expect(written).toMatch(
      /^OTHER=1\nNEXT_PUBLIC_SUPABASE_URL=http:\/\/127\.0\.0\.1:54321\n/,
    );
    expect(written).toContain("SUPABASE_SECRET_KEY=sb_secret_test");
    expect(written).toContain("SUPABASE_JWT_SECRET=jwt-secret-test");
    expect((await stat(join(dir, ".env.local"))).mode & 0o777).toBe(0o600);

    await chmod(join(dir, ".env.local"), 0o644);

    expect(
      (await run(["dev", "env", "--status-file", "status.json", "--cwd", dir]))
        .stdout,
    ).toContain("Unchanged");
    expect((await stat(join(dir, ".env.local"))).mode & 0o777).toBe(0o600);
  });

  it("runs supabase status through $SUPABASE_BIN", async () => {
    await project({});
    const bin = join(dir, "fake-supabase");
    await writeFile(
      bin,
      `#!/bin/sh\necho 'Starting...'\necho '${JSON.stringify({ ...status, PUBLISHABLE_KEY: undefined, ANON_KEY: "eyJlegacy" })}'\n`,
    );
    await chmod(bin, 0o755);

    const result = await run(
      ["dev", "env", "--out", "-", "--prefix", "VITE_", "--cwd", dir],
      {
        env: { SUPABASE_BIN: bin },
        io: { stdout: () => {}, stderr: () => {} },
      },
    );

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("VITE_SUPABASE_PUBLISHABLE_KEY=eyJlegacy");
  });

  it("reads status --env for the native stack", async () => {
    await project({});
    const bin = join(dir, "fake-supabase");
    await writeFile(
      bin,
      `#!/bin/sh\nif [ "$2" = "-o" ]; then echo 'The legacy -o/--output flag is not supported here' >&2; exit 1; fi\necho '${JSON.stringify(status)}'\n`,
    );
    await chmod(bin, 0o755);

    const result = await run(["dev", "env", "--out", "-", "--cwd", dir], {
      env: { SUPABASE_BIN: bin },
      io: { stdout: () => {}, stderr: () => {} },
    });

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("SUPABASE_URL=http://127.0.0.1:54321");
  });

  it("rejects a --from file without status JSON", async () => {
    await project({}, { "status.txt": "Stopped\n" });

    const result = await run(
      ["dev", "env", "--status-file", "status.txt", "--cwd", dir],
      { io: { stdout: () => {}, stderr: () => {} } },
    );

    expect(result.code).toBe(1);
    expect(result.stderr).toContain(
      "status.txt holds no supabase status JSON.",
    );
  });

  it("exits 1 when the status JSON has no API URL or key", async () => {
    await project({}, { "status.json": JSON.stringify({ DB_URL: "x" }) });

    const result = await run(
      ["dev", "env", "--status-file", "status.json", "--cwd", dir],
      { io: { stdout: () => {}, stderr: () => {} } },
    );

    expect(result.code).toBe(1);
    expect(result.stderr).toContain("has no API_URL or publishable key");
  });

  it("writes plain and prefixed variables with --out and --prefix next", async () => {
    await project({}, { "status.json": JSON.stringify(status) });

    const result = await run(
      [
        "dev",
        "env",
        "--status-file",
        "status.json",
        "--out",
        ".env.supabase.local",
        "--prefix",
        "next",
        "--cwd",
        dir,
      ],
      { io: { stdout: () => {}, stderr: () => {} } },
    );

    expect(result.code).toBe(0);

    const written = await readFile(join(dir, ".env.supabase.local"), "utf-8");

    for (const line of [
      "SUPABASE_URL=http://127.0.0.1:54321",
      "NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:54321",
      "SUPABASE_PUBLISHABLE_KEY=sb_publishable_test",
      "NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=sb_publishable_test",
      "SUPABASE_SECRET_KEY=sb_secret_test",
      "SUPABASE_JWKS_URL=http://127.0.0.1:54321/auth/v1/.well-known/jwks.json",
    ]) {
      expect(written.split("\n")).toContain(line);
    }

    expect(written).not.toContain("NEXT_PUBLIC_SUPABASE_SECRET_KEY");
  });

  it.each([
    ["--out", "../.env.local"],
    ["--out", "/tmp/better-supabase-escape.env"],
    ["--status-file", "../status.json"],
  ])("refuses %s %s outside the project root", async (flag, path) => {
    await project({}, { "status.json": JSON.stringify(status) });

    const args =
      flag === "--status-file"
        ? ["dev", "env", "--status-file", path, "--cwd", dir]
        : [
            "dev",
            "env",
            "--status-file",
            "status.json",
            "--out",
            path,
            "--cwd",
            dir,
          ];

    const result = await run(args, {
      io: { stdout: () => {}, stderr: () => {} },
    });

    expect(result.code).toBe(2);
    expect(result.stderr).toContain(
      `${flag} ${path} is outside the project root`,
    );
    expect(existsSync(join(dir, "..", ".env.local"))).toBe(false);
    expect(existsSync("/tmp/better-supabase-escape.env")).toBe(false);
  });

  it("names the exit code when supabase status fails", async () => {
    await project({});
    const bin = join(dir, "fake-supabase");
    await writeFile(bin, "#!/bin/sh\nexit 2\n");
    await chmod(bin, 0o755);

    const result = await run(["dev", "env", "--out", "-", "--cwd", dir], {
      env: { SUPABASE_BIN: bin },
      io: { stdout: () => {}, stderr: () => {} },
    });

    expect(result.code).toBe(1);
    expect(result.stderr).toContain("supabase status failed (2)");
  });

  it("keeps comments and export lines when merging", () => {
    expect(mergeEnv("# mine\nexport A=1\n", { A: "2", B: "3" })).toBe(
      "# mine\nA=2\n\n# Local Supabase stack (better-supabase dev env)\nB=3\n",
    );
  });
});

describe("keys", () => {
  it("writes a private ES256 key that signs, and rotates", async () => {
    await project({}, { "supabase/config.toml": "[auth]\n" });
    const first = await run(["dev", "keys", "--cwd", dir]);

    expect(first.code).toBe(0);
    expect(first.stdout).toContain('signing_keys_path = "./signing_keys.json"');

    const path = join(dir, "supabase/signing_keys.json");

    expect((await stat(path)).mode & 0o777).toBe(0o600);

    const [key] = JSON.parse(await readFile(path, "utf-8")) as JsonWebKey[];

    expect(first.stdout).not.toContain(key!.d!);

    const imported = await crypto.subtle.importKey(
      "jwk",
      key!,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["sign"],
    );

    const signature = await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      imported,
      new Uint8Array([1]),
    );

    expect(signature.byteLength).toBe(64);

    expect((await run(["dev", "keys", "--cwd", dir])).code).toBe(1);

    const rotated = await run(["dev", "keys", "--rotate", "--cwd", dir]);

    expect(rotated.stdout).toContain("1 older key kept");

    const keys = JSON.parse(await readFile(path, "utf-8")) as { kid: string }[];

    expect(keys).toHaveLength(2);
    expect(keys[1]!.kid).toBe((key as { kid: string }).kid);
  });
});

describe("keys in a monorepo package", () => {
  it("writes the key next to the config.toml found above --cwd", async () => {
    await project(
      {},
      { "supabase/config.toml": "[auth]\n", "apps/web/package.json": "{}" },
    );
    const result = await run(["dev", "keys", "--cwd", join(dir, "apps/web")]);

    expect(result.code).toBe(0);
    expect(result.stdout).toContain("Add it to ../../supabase/config.toml");
    expect(result.stdout).toContain(
      'signing_keys_path = "./signing_keys.json"',
    );
    expect(existsSync(join(dir, "supabase/signing_keys.json"))).toBe(true);
    expect(existsSync(join(dir, "apps/web/supabase"))).toBe(false);
  });
});

describe("read sets", () => {
  const readSetModule = `import { createSupabase } from ${JSON.stringify(join(src, "core/define.ts"))};
import { defineReadSet } from ${JSON.stringify(join(src, "core/read-set.ts"))};
import { schema } from ${JSON.stringify(join(packageRoot, "tests/fixtures/generated-camel.ts"))};

const betterSupabase = createSupabase(schema);

export const chrome = defineReadSet(betterSupabase, 'chrome', { params: { organizationId: 'uuid' } }, (s, p) => ({
  customers: s.customers.count({ where: { organizationId: p.organizationId, status: 'active' } }),
}));
`;

  it("compiles config.readSets into the read-sets module and checks drift", async () => {
    await project(
      {},
      {
        "better-supabase.config.ts": `export default { gen: { readSets: ['src/read-sets.ts'] }, blocks: ['read-sets'] };\n`,
        "src/read-sets.ts": readSetModule,
      },
    );
    const added = await run(["add", "read-sets", "--cwd", dir]);

    expect(added.stderr).not.toMatch(/^! /m);

    const path = join(
      dir,
      "supabase/schemas/900_better_supabase_014_read_sets.sql",
    );

    const sql = await readFile(path, "utf-8");

    expect(sql).toMatch(
      /create or replace function public\.rs_chrome\s*\(\s*p jsonb\s*\)/,
    );
    expect(sql).toContain("((p->>'organizationId')::uuid)");
    expect((await run(["add", "--adopt", "--cwd", dir])).code).toBe(0);
    expect((await run(["upgrade", "--check", "--cwd", dir])).code).toBe(0);

    await writeFile(path, sql.replace("'active'", "'lead'"));
    const stale = await run(["upgrade", "--check", "--cwd", dir]);

    expect(stale.code).toBe(1);
    expect(stale.stderr).toContain("read_sets");
  });
});

describe("seed", () => {
  it("renders the seed module, refuses foreign files and checks drift", async () => {
    await project(
      {},
      {
        "supabase/config.toml": '[db.seed]\nsql_paths = ["./seed.sql"]\n',
        "supabase/seed.ts": `import { createSupabase } from ${JSON.stringify(join(src, "core/define.ts"))};
import { schema } from ${JSON.stringify(join(packageRoot, "tests/fixtures/generated-camel.ts"))};
import { defineSeed } from ${JSON.stringify(join(src, "testing/seed.ts"))};

export const seed = defineSeed(createSupabase(schema), {
  customers: { acme: { id: 'c1', organizationId: 'o1', name: "Acme's" } },
  organizations: { one: { id: 'o1', name: 'One', slug: 'one' } },
});
`,
      },
    );
    const result = await run(["db", "seed", "--cwd", dir]);

    expect(result.stderr).toBe("");
    expect(result.stdout).toContain(
      "Created supabase/seeds/000_better_supabase.sql (2 tables)",
    );
    expect(result.stdout).toContain(
      'sql_paths = ["./seed.sql", "./seeds/000_better_supabase.sql"]',
    );

    const sql = await readFile(
      join(dir, "supabase/seeds/000_better_supabase.sql"),
      "utf-8",
    );

    expect(sql.indexOf('"organizations"')).toBeLessThan(
      sql.indexOf('"customers"'),
    );
    expect(sql).toContain("'Acme''s'");
    expect((await run(["db", "seed", "--check", "--cwd", dir])).code).toBe(0);

    await writeFile(
      join(dir, "supabase/seeds/000_better_supabase.sql"),
      "-- hand written\n",
    );
    const drift = await run(["db", "seed", "--check", "--cwd", dir]);

    expect(drift.code).toBe(1);
    expect(drift.stdout).toContain(
      "--- supabase/seeds/000_better_supabase.sql",
    );
    expect(drift.stdout).toContain("--- hand written");

    const refused = await run(["db", "seed", "--cwd", dir]);

    expect(refused.code).toBe(1);
    expect(refused.stderr).toContain("not generated by better-supabase");
  });
});

describe("spec emit openapi", () => {
  it("writes a createOpenApi() document and detects drift", async () => {
    await project(
      {},
      {
        "openapi.mjs":
          "export const openapi = () => ({ openapi: '3.1.0', info: { title: 'x', version: '1' }, paths: {} });\n",
        "bad.mjs": "export default { nope: true };\n",
      },
    );

    const emit = await run([
      "spec",
      "emit",
      "openapi",
      "--entry",
      "openapi.mjs",
      "--cwd",
      dir,
    ]);

    expect(emit.stdout).toContain("Created openapi.json");
    expect(
      JSON.parse(await readFile(join(dir, "openapi.json"), "utf-8")),
    ).toMatchObject({ openapi: "3.1.0" });
    expect(
      (
        await run([
          "spec",
          "emit",
          "openapi",
          "--check",
          "--entry",
          "openapi.mjs",
          "--cwd",
          dir,
        ])
      ).code,
    ).toBe(0);

    await writeFile(join(dir, "openapi.json"), "{}\n");

    const drift = await run([
      "spec",
      "emit",
      "openapi",
      "--check",
      "--entry",
      "openapi.mjs",
      "--cwd",
      dir,
    ]);

    expect(drift.code).toBe(1);
    expect(drift.stdout).toContain("-{}");
    expect(drift.stdout).toContain('+  "openapi": "3.1.0",');
    expect(
      (
        await run([
          "spec",
          "emit",
          "openapi",
          "--entry",
          "bad.mjs",
          "--cwd",
          dir,
        ])
      ).code,
    ).not.toBe(0);
    expect((await run(["openapi", "emit", "--cwd", dir])).code).toBe(2);
  });
});

describe("skills", () => {
  it("ships skills with names that match their folders", async () => {
    const skills = await getSkills();

    expect(skills.map((skill) => skill.name)).toEqual([
      "better-supabase",
      "better-supabase-api",
      "better-supabase-auth",
      "better-supabase-testing",
    ]);

    for (const skill of skills) {
      expect(skill.contents).toMatch(
        new RegExp(
          `^---\\nname: ${skill.name}\\ndescription: .{20,1024}\\nmetadata:\\n  library: better-supabase\\n  library_version: "[^"]+"\\n---\\n`,
        ),
      );
    }
  });

  it("installs into detected agent folders and checks them", async () => {
    await project({}, { ".cursor/rules/.keep": "", ".claude/.keep": "" });
    const install = await run(["skills", "install", "--cwd", dir]);

    expect(install.stdout).toContain(
      "Created .cursor/skills/better-supabase/SKILL.md",
    );
    expect(install.stdout).toContain(
      "Created .claude/skills/better-supabase-testing/SKILL.md",
    );
    expect(install.stdout).toContain(
      "Created .cursor/skills/better-supabase/references/troubleshooting.md",
    );
    expect(install.stdout).not.toContain(".agents");
    expect(
      (await run(["skills", "install", "--check", "--cwd", dir])).code,
    ).toBe(0);

    await writeFile(
      join(dir, ".cursor/skills/better-supabase/SKILL.md"),
      "old",
    );
    const drift = await run(["skills", "install", "--check", "--cwd", dir]);

    expect(drift.code).toBe(1);
    expect(drift.stdout).toContain(
      "--- .cursor/skills/better-supabase/SKILL.md\ton disk",
    );
    expect(drift.stdout).toContain("-old");

    const agents = await run([
      "skills",
      "install",
      "--for",
      "agents",
      "--cwd",
      dir,
    ]);

    expect(agents.stdout).toContain(
      ".agents/skills/better-supabase-api/SKILL.md",
    );
    expect(
      (await run(["skills", "install", "--for", "vim", "--cwd", dir])).code,
    ).toBe(2);
  });
});

describe("flags from the config", () => {
  const configure = (config: object) =>
    writeFile(join(dir, "better-supabase.config.json"), JSON.stringify(config));

  it("writes env to env.output with env.prefix, and a flag wins", async () => {
    await project(
      { next: "16" },
      {
        "status.json": JSON.stringify({
          API_URL: "http://127.0.0.1:54321",
          PUBLISHABLE_KEY: "sb_publishable_test",
        }),
      },
    );
    await configure({
      tooling: { env: { file: ".env.development.local", prefix: "VITE_" } },
    });

    expect(
      (await run(["dev", "env", "--status-file", "status.json", "--cwd", dir]))
        .code,
    ).toBe(0);
    expect(
      await readFile(join(dir, ".env.development.local"), "utf-8"),
    ).toContain("VITE_SUPABASE_URL=http://127.0.0.1:54321");
    expect(existsSync(join(dir, ".env.local"))).toBe(false);

    await run([
      "dev",
      "env",
      "--status-file",
      "status.json",
      "--prefix",
      "none",
      "--cwd",
      dir,
    ]);

    expect(
      await readFile(join(dir, ".env.development.local"), "utf-8"),
    ).toMatch(/^SUPABASE_URL=/m);
  });

  it("writes the signing key to keys.output", async () => {
    await project({}, { "supabase/config.toml": "[auth]\n" });
    await configure({
      tooling: { keys: { file: "supabase/keys/local.json" } },
    });

    expect((await run(["dev", "keys", "--cwd", dir])).code).toBe(0);
    expect(existsSync(join(dir, "supabase/keys/local.json"))).toBe(true);
  });

  it("installs skills for skills.agents", async () => {
    await project({}, { ".cursor/rules/.keep": "" });
    await configure({ tooling: { skills: { agents: ["claude"] } } });
    const install = await run(["skills", "install", "--cwd", dir]);

    expect(install.stdout).toContain(".claude/skills/better-supabase/SKILL.md");
    expect(install.stdout).not.toContain(".cursor/skills");
  });

  it("init lists the integrations; add sets up the configured ones", async () => {
    await project({ hono: "4" });

    expect(
      (await run(["init", "--integration", "mcp", "--cwd", dir])).code,
    ).toBe(0);
    expect(
      await readFile(join(dir, "better-supabase.config.ts"), "utf-8"),
    ).toContain("adapters: ['hono', 'mcp'],");

    await rm(join(dir, "better-supabase.config.ts"));
    await rm(join(dir, "supabase/functions/mcp"), { recursive: true });
    await configure({ adapters: ["mcp"] });
    const add = await run(["add", "--cwd", dir]);

    expect(add.code).toBe(0);
    expect(add.stdout).toContain("supabase/functions/mcp/index.ts");
    expect(add.stdout).not.toContain("adapters: [");
    expect((await run(["add", "--cwd", dir])).stdout).toBe(
      "Every integration in the config is set up: mcp.\n",
    );

    const orpc = await run([
      "add",
      "--integration",
      "orpc",
      "--dry-run",
      "--cwd",
      dir,
    ]);

    expect(orpc.stdout).toContain("  adapters: ['mcp', 'orpc']");
  });
});
