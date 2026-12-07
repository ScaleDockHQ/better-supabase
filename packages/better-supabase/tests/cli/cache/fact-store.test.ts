import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { createFactStore } from "../../../src/cli/cache/fact-store.ts";

let folder = "";

beforeEach(async () => {
  folder = await mkdtemp(join(tmpdir(), "bsb-fact-store-"));
});

afterEach(async () => {
  await rm(folder, { recursive: true, force: true });
});

describe("createFactStore", () => {
  it("keeps entries in facts/files.json for the next run with the same salt", async () => {
    const first = createFactStore(folder, "1.0.0:abc");
    first.set("17:key", { facts: "x" });
    first.flush();

    const stored: unknown = JSON.parse(
      await readFile(join(folder, "facts", "files.json"), "utf-8"),
    );

    expect(stored).toMatchObject({
      salt: expect.stringMatching(/^1\.0\.0:abc:pg-parser-/),
    });
    expect(createFactStore(folder, "1.0.0:abc").get("17:key")).toEqual({
      facts: "x",
    });
  });

  it("reads nothing a different CLI build wrote", () => {
    const first = createFactStore(folder, "1.0.0:abc");
    first.set("17:key", { facts: "x" });
    first.flush();

    expect(createFactStore(folder, "1.0.0:def").get("17:key")).toBeUndefined();
  });
});
