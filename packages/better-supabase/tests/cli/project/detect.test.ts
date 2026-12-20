import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type {
  PackageManager,
  Project,
} from "../../../src/cli/project/detect.ts";

import {
  detectProject,
  installCommand,
  publicPrefix,
} from "../../../src/cli/project/detect.ts";
import { defineFramework } from "../../../src/plugins/index.ts";

describe("detectProject", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-project-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const write = (path: string, contents = "") =>
    writeFile(join(root, path), contents);

  it("detects the hooks framework, including a registered binding", async () => {
    await write(
      "package.json",
      JSON.stringify({ dependencies: { vue: "^3", "@acme/qwik": "1" } }),
    );

    expect((await detectProject(root)).hooksFramework).toBe("vue");

    const qwik = defineFramework({
      name: "qwik",
      tier: "community",
      detect: ["@acme/qwik"],
    });

    // The built-in bindings come first, so a project with both keeps `vue`.
    expect((await detectProject(root, [qwik])).hooksFramework).toBe("vue");

    await write(
      "package.json",
      JSON.stringify({ dependencies: { "@acme/qwik": "1" } }),
    );

    expect((await detectProject(root, [qwik])).hooksFramework).toBe("qwik");
    expect((await detectProject(root)).hooksFramework).toBeUndefined();
  });

  it("ignores a package.json that is not an object", async () => {
    await write("package.json", "[]");

    expect((await detectProject(root)).dependencies).toEqual({});
  });

  it("reads an empty directory with defaults", async () => {
    expect(await detectProject(root)).toEqual({
      root,
      name: undefined,
      frameworks: [],
      hooksFramework: undefined,
      packageManager: "pnpm",
      dependencies: {},
      srcDir: ".",
      tsExtensions: false,
      hasSupabase: false,
    });
  });

  it("reads package.json, a commented tsconfig, src and supabase", async () => {
    await write(
      "package.json",
      JSON.stringify({
        name: "app",
        packageManager: "yarn@4.0.0",
        dependencies: { next: "16.0.0", vite: "7" },
        devDependencies: { "@tanstack/react-query": "5" },
        peerDependencies: { expo: "54", hono: "4" },
      }),
    );
    await write(
      "tsconfig.json",
      '{\n  // comment\n  "compilerOptions": { "rewriteRelativeImportExtensions": true, },\n}\n',
    );
    await mkdir(join(root, "src"));
    await mkdir(join(root, "supabase"));
    await write("supabase/config.toml");
    const project = await detectProject(root);

    expect(project).toMatchObject({
      name: "app",
      frameworks: ["next", "hono", "vite", "expo", "tanstack-query"],
      packageManager: "yarn",
      srcDir: "src",
      tsExtensions: true,
      hasSupabase: true,
    });
    expect(project.dependencies["@tanstack/react-query"]).toBe("5");
  });

  it("treats unreadable JSON as missing", async () => {
    await write("package.json", "{ nope");
    await write("tsconfig.json", "[");

    expect(await detectProject(root)).toMatchObject({
      name: undefined,
      tsExtensions: false,
    });
  });

  it.each([
    ["pnpm-lock.yaml", "pnpm"],
    ["bun.lock", "bun"],
    ["bun.lockb", "bun"],
    ["yarn.lock", "yarn"],
    ["package-lock.json", "npm"],
  ] as const)("detects the package manager from %s", async (lock, manager) => {
    await write(lock);

    expect((await detectProject(root)).packageManager).toBe(manager);
  });

  it("falls back to lock files for an unknown packageManager and reads allowImportingTsExtensions", async () => {
    await write(
      "package.json",
      JSON.stringify({ packageManager: "deno@2", name: 1 }),
    );
    await write(
      "tsconfig.json",
      JSON.stringify({ compilerOptions: { allowImportingTsExtensions: true } }),
    );
    await write("package-lock.json");

    expect(await detectProject(root)).toMatchObject({
      name: undefined,
      packageManager: "npm",
      tsExtensions: true,
    });
  });
});

describe("installCommand", () => {
  it.each([
    ["pnpm", "pnpm add -D a b", "pnpm add a b"],
    ["bun", "bun add -d a b", "bun add a b"],
    ["yarn", "yarn add -D a b", "yarn add a b"],
    ["npm", "npm install -D a b", "npm install a b"],
  ] as const)("%s", (manager, dev, prod) => {
    expect(installCommand(manager, ["a", "b"], true)).toBe(dev);
    expect(installCommand(manager, ["a", "b"])).toBe(prod);
  });

  it.each([
    [
      "pnpm",
      "pnpm --filter @acme/runtime add -D a",
      "pnpm --filter ./packages/runtime add a",
    ],
    [
      "bun",
      "bun add -d a --cwd packages/runtime",
      "bun add a --cwd packages/runtime",
    ],
    [
      "yarn",
      "yarn workspace @acme/runtime add -D a",
      "cd packages/runtime && yarn add a",
    ],
    [
      "npm",
      "npm install -D a -w packages/runtime",
      "npm install a -w packages/runtime",
    ],
  ] as const)("%s in a workspace package", (manager, named, unnamed) => {
    const dir = "packages/runtime";

    expect(
      installCommand(manager, ["a"], true, { dir, name: "@acme/runtime" }),
    ).toBe(named);
    expect(
      installCommand(manager, ["a"], false, { dir, name: undefined }),
    ).toBe(unnamed);
  });

  it("quotes a version range or a directory the shell would expand", () => {
    expect(installCommand("pnpm", ["pg@^8 || ^9"], true)).toBe(
      "pnpm add -D 'pg@^8 || ^9'",
    );
    expect(
      installCommand("npm", ["a"], false, {
        dir: "apps/my app",
        name: undefined,
      }),
    ).toBe("npm install a -w 'apps/my app'");
    expect(
      installCommand("pnpm", ["a"], false, { dir: "it's", name: undefined }),
    ).toBe(`pnpm --filter './it'\\''s' add a`);
  });

  it("returns the value for a manager it does not know", () => {
    // SAFETY: simulates a manager value outside the union.
    const deno = "deno" as PackageManager;

    expect(installCommand(deno, ["a"])).toBe("deno");
  });
});

describe("publicPrefix", () => {
  const project = (frameworks: Project["frameworks"]): Project => ({
    root: "/",
    name: undefined,
    frameworks,
    hooksFramework: undefined,
    packageManager: "pnpm",
    dependencies: {},
    srcDir: ".",
    tsExtensions: false,
    hasSupabase: false,
  });

  it("follows the framework", () => {
    expect(publicPrefix(project(["next", "vite"]))).toBe("NEXT_PUBLIC_");
    expect(publicPrefix(project(["expo"]))).toBe("EXPO_PUBLIC_");
    expect(publicPrefix(project(["vite"]))).toBe("VITE_");
    expect(publicPrefix(project(["hono"]))).toBe("");
  });
});
