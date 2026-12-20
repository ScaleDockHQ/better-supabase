import { mkdtemp, mkdir, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { createTier, openSymbolTier } from "../../src/cli/typescript-symbols";

/** The only workspace that installs TypeScript 7.1 (ADR 1187). */
const ts71 = join(import.meta.dirname, "../../../../tests/types/ts-7.1");

describe("openSymbolTier", () => {
  it("returns a reason when typescript is not installed", async () => {
    const root = await mkdtemp(join(tmpdir(), "bsb-symbols-"));
    const result = await openSymbolTier(root);

    expect(result.ok).toBe(false);
    expect(!result.ok && result.reason).toContain("not installed");
  });

  it("returns a reason below 7.1", async () => {
    const root = await mkdtemp(join(tmpdir(), "bsb-symbols-"));
    const dir = join(root, "node_modules/typescript");

    await mkdir(dir, { recursive: true });
    await writeFile(
      join(dir, "package.json"),
      JSON.stringify({ name: "typescript", version: "6.0.3" }),
    );

    const result = await openSymbolTier(root);

    expect(result.ok).toBe(false);
    expect(!result.ok && result.reason).toContain("7.1");
  });

  it("follows a symbol across files with typescript 7.1", async () => {
    const project = await mkdtemp(join(tmpdir(), "bsb-symbols-"));

    await mkdir(join(project, "node_modules"), { recursive: true });
    await writeFile(
      join(project, "package.json"),
      JSON.stringify({ type: "module" }),
    );
    await writeFile(
      join(project, "tsconfig.json"),
      JSON.stringify({
        compilerOptions: { module: "esnext", target: "esnext" },
      }),
    );
    const a = join(project, "a.ts");
    const b = join(project, "b.ts");

    await writeFile(a, "export const answer = 42;\n");
    await writeFile(
      b,
      'import { answer } from "./a.ts";\nexport const twice = answer + answer;\n',
    );

    const result = await openSymbolTier(ts71);

    if (!result.ok) {
      throw new Error(result.reason);
    }

    try {
      const references = result.tier.references(a, "export const ".length + 1);
      const files = new Set(references.map((reference) => reference.file));

      expect(files.size).toBe(2);
      expect(references).toHaveLength(4);
      expect(
        references.every((reference) => reference.end - reference.start === 6),
      ).toBe(true);
      expect(
        result.tier
          .declaration(a, "export const ".length + 1)
          ?.file.toLowerCase(),
      ).toBe(a.toLowerCase());

      const importAt = "import { ".length + 1;
      const original = result.tier.declaration(b, importAt);

      expect(original?.file.toLowerCase()).toBe(a.toLowerCase());
      expect(
        result.tier
          .declaration(
            b,
            'import { answer } from "./a.ts";\nexport const twice = '.length +
              1,
          )
          ?.file.toLowerCase(),
      ).toBe(a.toLowerCase());
      expect(result.tier.typeOf(a, "export const ".length + 1)).toBe("42");
    } finally {
      result.tier.close();
    }
  });
});

/**
 * A stand-in for `typescript/sync`: one project per folder, files it holds
 * resolve to an identifier whose type is the file name. It counts the snapshots
 * that are alive, and `kill()` makes every later request throw the way a sync
 * request does once the TypeScript process has exited.
 */
function fakeApi() {
  const state = { live: 0, created: 0, dead: false, closed: false };

  const request = (): void => {
    if (state.dead) {
      throw new Error("EBADF: bad file descriptor, write");
    }
  };

  const projectFor = (folder: string) => ({
    program: {
      getSourceFile: (file: string) =>
        file.startsWith(folder) ? { text: "answer" } : undefined,
    },
    checker: {
      getSymbolAtLocation: () => undefined,
      getAliasedSymbol: (symbol: never) => symbol,
      getTypeAtLocation: () => {
        request();

        return { flags: 0 };
      },
      typeToString: () => folder,
    },
    languageService: { getReferencedSymbolsForNode: () => [] },
  });

  const snapshot = (open: readonly string[]) => {
    request();
    state.live += 1;
    state.created += 1;
    const folders = new Set(open.map((file) => file.split("/")[1] ?? ""));

    return {
      getDefaultProjectForFile(file: string) {
        request();
        const folder = file.split("/")[1] ?? "";

        return folders.has(folder) ? projectFor(`/${folder}`) : undefined;
      },
      update(params: { openFiles: readonly string[] }) {
        return snapshot([...open, ...params.openFiles]);
      },
      dispose() {
        request();
        state.live -= 1;
      },
    };
  };

  return {
    state,
    api: {
      createSnapshot: (params: { openFiles: readonly string[] }) =>
        snapshot(params.openFiles),
      close() {
        request();
        state.closed = true;
      },
    },
    ast: { getTouchingPropertyName: () => ({ pos: 0, end: 6 }) },
    kill() {
      state.dead = true;
    },
  };
}

describe("createTier", () => {
  it("keeps one snapshot alive however many lookups it answers", () => {
    const fake = fakeApi();
    const tier = createTier("7.1.2", fake.api, fake.ast);

    for (let index = 0; index < 500; index += 1) {
      expect(
        tier.typeOf(`/app${String(index % 3)}/file${String(index)}.ts`, 1),
      ).toBe(`/app${String(index % 3)}`);
      expect(fake.state.live).toBe(1);
    }

    // One snapshot per project the lookups reach, not one per lookup.
    expect(fake.state.created).toBe(3);

    tier.close();

    expect(fake.state.live).toBe(0);
    expect(fake.state.closed).toBe(true);
  });

  it("answers like an unresolved file with a reason once the process is gone", () => {
    const fake = fakeApi();
    const tier = createTier("7.1.2", fake.api, fake.ast);

    expect(tier.typeOf("/app/a.ts", 1)).toBe("/app");

    fake.kill();

    expect(tier.typeOf("/app/a.ts", 1)).toBeUndefined();
    expect(tier.declaration("/other/b.ts", 1)).toBeUndefined();
    expect(tier.references("/other/b.ts", 1)).toEqual([]);
    expect(tier.failure()).toBe(
      "typescript 7.1.2 stopped answering: EBADF: bad file descriptor, write",
    );
    expect(() => {
      tier.close();
    }).not.toThrow();
  });
});
