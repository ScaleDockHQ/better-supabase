import { createHash } from "node:crypto";
import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { IntrospectionSource } from "../../../src/cli/introspect/source.ts";
import type { Snapshot } from "../../../src/cli/introspect/types.ts";
import type { GeneratedFile } from "../../../src/config/types/codegen.ts";

import {
  configImportsKey,
  rememberConfigImports,
} from "../../../src/cli/cache/config-imports.ts";
import {
  CACHE_DIR,
  cachedDatabaseTypes,
  cachedStorage,
  cachedIntrospect,
  cachedTypesModule,
  lastTypesModule,
  storeTypesModule,
  typesModuleKey,
  writeAtomic,
} from "../../../src/cli/introspect/cache.ts";
import { TYPEGEN_VERSION } from "../../../src/cli/introspect/typegen-version.ts";
import { VERSION } from "../../../src/cli/version.ts";
import { resolveConfig } from "../../../src/config/index.ts";

/** The installed release, which an app can raise without a new better-supabase. */
let installed: string | undefined = TYPEGEN_VERSION;
let implHash = "impl-v1";

vi.mock(
  import("../../../src/cli/introspect/typegen-version.ts"),
  async (original) => ({
    ...(await original()),
    typegenVersion: () => Promise.resolve(installed),
  }),
);

vi.mock(import("../../../src/cli/sql/generator-hash.ts"), async (original) => ({
  ...(await original()),
  generatorHash: () => Promise.resolve(implHash),
}));

const snapshot = (name: string) =>
  ({ version: 2, schemas: [name] }) as unknown as Snapshot;

function source(fingerprint: () => string | undefined): IntrospectionSource {
  return {
    describe: "postgresql://db/x",
    close: () => Promise.resolve(),
    queryable: {
      query: async (sql: string) => {
        if (!sql.includes("as fingerprint")) {
          throw new Error(`unexpected ${sql}`);
        }

        const value = fingerprint();

        return { rows: value === undefined ? [] : [{ fingerprint: value }] };
      },
    },
  };
}

/** A `read` that returns the next name each call and counts the calls. */
function reader(...names: string[]) {
  let calls = 0;

  return {
    read: () => {
      const name = names[Math.min(calls, names.length - 1)]!;
      calls += 1;

      return Promise.resolve(snapshot(name));
    },
    calls: () => calls,
  };
}

let root: string;

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-cache-"));
  installed = TYPEGEN_VERSION;
  implHash = "impl-v1";
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

describe("cachedIntrospect", () => {
  it("reuses the snapshot while the fingerprint is unchanged", async () => {
    let fingerprint = "a";
    const db = source(() => fingerprint);
    const { read, calls } = reader("first", "second");

    expect(await cachedIntrospect(root, db, ["public"], read)).toEqual(
      snapshot("first"),
    );
    expect(await cachedIntrospect(root, db, ["public"], read)).toEqual(
      snapshot("first"),
    );
    expect(calls()).toBe(1);

    fingerprint = "b";

    expect(await cachedIntrospect(root, db, ["public"], read)).toEqual(
      snapshot("second"),
    );
    expect(calls()).toBe(2);
    expect(await readdir(join(root, CACHE_DIR))).toHaveLength(1);
  });

  it("reads again for other inputs", async () => {
    const db = source(() => "a");
    const { read, calls } = reader("any");
    await cachedIntrospect(root, db, [["public"], []], read);
    await cachedIntrospect(root, db, [["public", "api"], []], read);
    await cachedIntrospect(root, db, [["public", "api"], ["hook"]], read);

    expect(calls()).toBe(3);
  });

  it("reads every time when the source has no fingerprint", async () => {
    const db = source(() => undefined);
    const { read, calls } = reader("any");
    await cachedIntrospect(root, db, [], read);
    await cachedIntrospect(root, db, [], read);

    expect(calls()).toBe(2);
  });

  it("returns the snapshot when the cache cannot be written", async () => {
    const db = source(() => "a");
    const { read } = reader("unsaved");
    await writeFile(join(root, "node_modules"), "a file, not a folder");

    expect(await cachedIntrospect(root, db, [], read)).toEqual(
      snapshot("unsaved"),
    );
  });

  it("ignores a cache file it cannot read", async () => {
    const db = source(() => "a");
    const { read, calls } = reader("fresh");
    await cachedIntrospect(root, db, [], read);
    const [file] = await readdir(join(root, CACHE_DIR));
    await writeFile(join(root, CACHE_DIR, file!), "{not json");

    expect(await cachedIntrospect(root, db, [], read)).toEqual(
      snapshot("fresh"),
    );
    expect(calls()).toBe(2);
  });

  it("keys the entry on the typegen version and leaves no temporary files", async () => {
    const db = source(() => "a");
    const { read } = reader("typed");
    await cachedIntrospect(root, db, [], read);
    const files = await readdir(join(root, CACHE_DIR));

    expect(files).toEqual([expect.stringMatching(/^snapshot-\w+\.json$/)]);

    const entry = JSON.parse(
      await readFile(join(root, CACHE_DIR, files[0]!), "utf-8"),
    ) as { key: string };

    const key = (typegen: string, impl: string = implHash) =>
      createHash("sha256")
        .update(
          JSON.stringify([
            VERSION,
            impl,
            typegen,
            configImportsKey(root),
            db.describe,
            [],
            "a",
          ]),
        )
        .digest("hex");

    expect(entry.key).toBe(key(TYPEGEN_VERSION));
    expect(entry.key).not.toBe(key("0.0.0"));
    expect(entry.key).not.toBe(key(TYPEGEN_VERSION, "impl-v2"));
  });

  it("reads again when another typegen release is installed", async () => {
    const db = source(() => "a");
    const { read, calls } = reader("old", "new");
    await cachedIntrospect(root, db, [], read);
    installed = "0.12.0";

    expect(await cachedIntrospect(root, db, [], read)).toEqual(snapshot("new"));
    expect(calls()).toBe(2);
  });

  it("invalidates snapshot cache on implementation fingerprint or config imports change", async () => {
    const db = source(() => "a");
    const { read, calls } = reader("v1", "v2", "v3");
    rememberConfigImports(root, "cfg-a");

    expect(await cachedIntrospect(root, db, [], read)).toEqual(snapshot("v1"));
    expect(await cachedIntrospect(root, db, [], read)).toEqual(snapshot("v1"));

    implHash = "impl-v2";

    expect(await cachedIntrospect(root, db, [], read)).toEqual(snapshot("v2"));

    rememberConfigImports(root, "cfg-b");

    expect(await cachedIntrospect(root, db, [], read)).toEqual(snapshot("v3"));
    expect(calls()).toBe(3);
  });
});

describe("cachedDatabaseTypes", () => {
  it("reuses the output for the same inputs and renders again for others", async () => {
    let calls = 0;

    const produce = () => {
      calls += 1;

      return Promise.resolve(`types ${calls}`);
    };

    expect(await cachedDatabaseTypes(root, ["a"], produce)).toBe("types 1");
    expect(await cachedDatabaseTypes(root, ["a"], produce)).toBe("types 1");
    expect(await cachedDatabaseTypes(root, ["b"], produce)).toBe("types 2");

    await writeFile(join(root, CACHE_DIR, "database-types.json"), "{");

    expect(await cachedDatabaseTypes(root, ["b"], produce)).toBe("types 3");
    expect(calls).toBe(3);

    installed = "0.12.0";

    expect(await cachedDatabaseTypes(root, ["b"], produce)).toBe("types 4");

    implHash = "impl-v2";

    expect(await cachedDatabaseTypes(root, ["b"], produce)).toBe("types 5");

    rememberConfigImports(root, "cfg-types-change");

    expect(await cachedDatabaseTypes(root, ["b"], produce)).toBe("types 6");
  });
});

describe("cachedTypesModule", () => {
  const config = (generate: () => readonly GeneratedFile[]) =>
    resolveConfig(
      {
        gen: {
          generators: [
            { name: "g", apiVersion: 3, version: "1.0.0", generate },
          ],
        },
      },
      "/app",
    );

  it("keys on the config, its file, the snapshot and typegen", async () => {
    const base = await typesModuleKey(
      config(() => [{ path: "a", contents: "" }]),
      "x",
      snapshot("public"),
    );

    expect(
      await typesModuleKey(
        config(() => [{ path: "a", contents: "" }]),
        "x",
        snapshot("public"),
      ),
    ).toBe(base);
    expect(
      await typesModuleKey(
        config(() => [{ path: "b", contents: "" }]),
        "x",
        snapshot("public"),
      ),
    ).not.toBe(base);
    expect(
      await typesModuleKey(
        config(() => [{ path: "a", contents: "" }]),
        "y",
        snapshot("public"),
      ),
    ).not.toBe(base);
    expect(
      await typesModuleKey(
        config(() => [{ path: "a", contents: "" }]),
        "x",
        snapshot("app"),
      ),
    ).not.toBe(base);

    installed = "0.12.0";

    expect(
      await typesModuleKey(
        config(() => [{ path: "a", contents: "" }]),
        "x",
        snapshot("public"),
      ),
    ).not.toBe(base);

    installed = TYPEGEN_VERSION;
    implHash = "impl-v2";

    expect(
      await typesModuleKey(
        config(() => [{ path: "a", contents: "" }]),
        "x",
        snapshot("public"),
      ),
    ).not.toBe(base);

    implHash = "impl-v1";
    rememberConfigImports("/app", "imported-helper-changed");

    expect(
      await typesModuleKey(
        config(() => [{ path: "a", contents: "" }]),
        "x",
        snapshot("public"),
      ),
    ).not.toBe(base);

    rememberConfigImports("/app", "");
  });

  it("reuses the module for a key and keeps the last one per output", async () => {
    let calls = 0;

    const produce = () => {
      calls += 1;

      return Promise.resolve(`module ${calls}`);
    };

    const output = "src/generated.ts";

    expect(await cachedTypesModule(root, output, "k1", produce)).toBe(
      "module 1",
    );
    expect(await cachedTypesModule(root, output, "k1", produce)).toBe(
      "module 1",
    );
    expect(await cachedTypesModule(root, output, "k2", produce)).toBe(
      "module 2",
    );
    expect(await lastTypesModule(root, output)).toBe("module 2");
    expect(await lastTypesModule(root, "other.ts")).toBeUndefined();

    await storeTypesModule(root, output, "k3", "stored");

    expect(await cachedTypesModule(root, output, "k3", produce)).toBe("stored");
    expect(calls).toBe(2);
    expect(
      (await readdir(join(root, CACHE_DIR))).filter((name) =>
        name.startsWith("types-"),
      ),
    ).toHaveLength(1);
  });

  it("serves the module when the cache folder can't be written", async () => {
    await writeFile(join(root, "node_modules"), "");

    expect(
      await cachedTypesModule(root, "src/generated.ts", "k", () =>
        Promise.resolve("module"),
      ),
    ).toBe("module");
    expect(await storeTypesModule(root, "src/generated.ts", "k", "x")).toBe(
      true,
    );
    expect(await lastTypesModule(root, "src/generated.ts")).toBeUndefined();
  });
});

describe("writeAtomic", () => {
  it("replaces the file and removes the temporary one when the rename fails", async () => {
    const file = join(root, "nested/out.json");
    await writeAtomic(file, "one");
    await writeAtomic(file, "two");

    expect(await readFile(file, "utf-8")).toBe("two");

    const folder = join(root, "folder");
    await mkdir(join(folder, "child"), { recursive: true });

    await expect(writeAtomic(folder, "x")).rejects.toMatchObject({
      code: expect.any(String),
    });
    expect(await readdir(root)).toEqual(
      expect.not.arrayContaining([expect.stringMatching(/\.tmp$/)]),
    );
  });
});

describe("cachedStorage", () => {
  it("reuses the hashes until the snapshot, the scope or the code changes", async () => {
    let calls = 0;

    const produce = () => {
      calls += 1;

      return { hash: `sha256:${calls}`, objects: { "table public.a": "1" } };
    };

    const first = await cachedStorage(root, ["a"], produce);

    expect(first.hash).toBe("sha256:1");
    expect(await cachedStorage(root, ["a"], produce)).toEqual(first);
    expect(calls).toBe(1);

    // Held in memory, so another folder reads it without a file.
    expect(await cachedStorage(join(root, "other"), ["a"], produce)).toBe(
      await cachedStorage(root, ["a"], produce),
    );
    expect((await cachedStorage(root, ["b"], produce)).hash).toBe("sha256:2");

    implHash = "impl-v2";

    expect((await cachedStorage(root, ["b"], produce)).hash).toBe("sha256:3");

    // A new process starts with the file alone.
    vi.resetModules();

    const fresh = await import("../../../src/cli/introspect/cache.ts");

    expect((await fresh.cachedStorage(root, ["b"], produce)).hash).toBe(
      "sha256:3",
    );
    expect(calls).toBe(3);
  });
});
