import {
  chmod,
  mkdir,
  mkdtemp,
  readdir,
  rm,
  symlink,
  utimes,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { pruneCache } from "../../../src/cli/cache/prune.ts";
import { cacheRoot } from "../../../src/cli/cache/store.ts";

let root = "";

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "bsb-cache-prune-"));
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

describe("pruneCache", () => {
  it("removes retired entries and all but the three newest snapshots", async () => {
    const folder = cacheRoot(root);
    await mkdir(join(folder, "parse"), { recursive: true });
    await writeFile(join(folder, "parse", "files.json"), "{}");
    await mkdir(join(folder, "parsed-ok"), { recursive: true });
    await mkdir(join(folder, "facts"), { recursive: true });
    await writeFile(join(folder, "facts", "files.json"), "{}");
    await writeFile(join(folder, "render-blocks.json"), "{}");

    for (const [at, name] of ["a1", "b2", "c3", "d4", "e5"].entries()) {
      const file = join(folder, `snapshot-${name}.json`);
      await writeFile(file, "{}");
      await utimes(file, 1000 + at, 1000 + at);
    }

    expect((await pruneCache(root)).toSorted()).toEqual([
      "parse",
      "parsed-ok",
      "snapshot-a1.json",
      "snapshot-b2.json",
    ]);
    expect((await readdir(folder)).toSorted()).toEqual([
      "facts",
      "render-blocks.json",
      "snapshot-c3.json",
      "snapshot-d4.json",
      "snapshot-e5.json",
    ]);
  });

  it("keeps going when a snapshot can't be read or removed", async () => {
    const folder = cacheRoot(root);
    await mkdir(join(folder, "parse"), { recursive: true });
    await symlink(join(root, "gone.json"), join(folder, "snapshot-0a.json"));

    for (const [at, name] of ["b1", "c2", "d3"].entries()) {
      const file = join(folder, `snapshot-${name}.json`);
      await writeFile(file, "{}");
      await utimes(file, 1000 + at, 1000 + at);
    }

    // A folder that can't be written keeps its entries; pruning never fails.
    await chmod(folder, 0o555);

    try {
      expect(await pruneCache(root)).toEqual(
        process.getuid?.() === 0 ? ["parse", "snapshot-0a.json"] : [],
      );
    } finally {
      await chmod(folder, 0o755);
    }

    expect((await pruneCache(root)).toSorted()).toEqual([
      "parse",
      "snapshot-0a.json",
    ]);
  });

  it("does nothing when there is no cache folder", async () => {
    expect(await pruneCache(root)).toEqual([]);
  });
});
