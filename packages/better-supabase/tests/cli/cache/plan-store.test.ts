import { readFileSync } from "node:fs";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { findPackageJSON } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import {
  createPlanStore,
  isStoredPlan,
  openPlanCache,
  planKey,
  planToolVersions,
} from "../../../src/cli/cache/plan-store.ts";
import { setCacheEnabled } from "../../../src/cli/cache/store.ts";

let folder = "";

beforeEach(async () => {
  folder = await mkdtemp(join(tmpdir(), "bsb-plan-store-"));
});

afterEach(async () => {
  setCacheEnabled(true);
  await rm(folder, { recursive: true, force: true });
});

const versionOf = (name: string, from: string): string => {
  const manifest = findPackageJSON(name, from);

  if (manifest === undefined) {
    throw new Error(`${name} is not installed`);
  }

  const parsed: unknown = JSON.parse(readFileSync(manifest, "utf-8"));

  return typeof parsed === "object" && parsed !== null && "version" in parsed
    ? String(parsed.version)
    : "";
};

const FILE_A = { name: "supabase/schemas/a.sql", sql: "create table a ();" };
const FILE_B = { name: "supabase/schemas/b.sql", sql: "create table b ();" };

const BASE = {
  files: [FILE_A, FILE_B],
  options: { profile: "supabase", renames: "prompt", seedAssumedSchemas: true },
  accepted: [] as string[],
  tools: "pg-delta@1:pg-topo@1",
  fingerprint: "f".repeat(64),
};

describe("planKey", () => {
  it("is stable for the same inputs", () => {
    expect(planKey(BASE)).toBe(planKey({ ...BASE }));
    expect(planKey(BASE)).toMatch(/^[0-9a-f]{64}$/u);
  });

  it.each([
    ["a file's content", { files: [FILE_A, { ...FILE_B, sql: "x" }] }],
    ["a file's path", { files: [FILE_A, { ...FILE_B, name: "c.sql" }] }],
    ["the load order", { files: [FILE_B, FILE_A] }],
    ["a dropped file", { files: [FILE_A] }],
    ["the options", { options: { ...BASE.options, renames: "auto" } }],
    ["an accepted rename", { accepted: ["table:public.a>table:public.b"] }],
    ["a pg-delta or pg-topo version", { tools: "pg-delta@2:pg-topo@1" }],
    ["the target fingerprint", { fingerprint: "e".repeat(64) }],
  ])("changes with %s", (_label, change) => {
    expect(planKey({ ...BASE, ...change })).not.toBe(planKey(BASE));
  });

  it("does not let a path and its content run together", () => {
    const one = planKey({ ...BASE, files: [{ name: "a", sql: "bc" }] });
    const two = planKey({ ...BASE, files: [{ name: "ab", sql: "c" }] });

    expect(one).not.toBe(two);
  });
});

describe("planToolVersions", () => {
  it("names the installed pg-delta and pg-topo", () => {
    const delta = versionOf("@supabase/pg-delta", import.meta.url);
    const manifest = findPackageJSON("@supabase/pg-delta", import.meta.url);
    const topo = versionOf("@supabase/pg-topo", manifest ?? "");

    expect(planToolVersions()).toBe(
      `pg-delta@${delta}:pg-topo@${topo}:node@${process.version}`,
    );
  });
});

describe("createPlanStore", () => {
  it("keeps entries in plans/plans.json, salted with the CLI build", async () => {
    const store = createPlanStore(folder, "1.0.0:abc");
    store.set("k", { plan: "{}" });
    store.flush();

    const stored: unknown = JSON.parse(
      await readFile(join(folder, "plans", "plans.json"), "utf-8"),
    );

    expect(stored).toMatchObject({ salt: "1.0.0:abc:plan-1" });
    expect(createPlanStore(folder, "1.0.0:abc").get("k")).toEqual({
      plan: "{}",
    });
    expect(createPlanStore(folder, "1.0.0:def").get("k")).toBeUndefined();
  });
});

describe("openPlanCache", () => {
  it("opens the store with the tool versions", () => {
    const cache = openPlanCache(folder);

    expect(cache?.tools).toBe(planToolVersions());
  });

  it("opens nothing under --no-cache", () => {
    setCacheEnabled(false);

    expect(openPlanCache(folder)).toBeUndefined();
  });
});

describe("isStoredPlan", () => {
  const entry = {
    plan: '{"formatVersion":1}',
    loadDiagnostics: [],
    targetDiagnostics: [{ code: "x", severity: "warning", message: "m" }],
    driftDiagnostics: [],
    skipped: [{ file: "a.sql", stmt: "select 1" }],
  };

  it("accepts an entry the store wrote", () => {
    expect(isStoredPlan(entry)).toBe(true);
  });

  it.each([
    ["a missing plan", { ...entry, plan: undefined }],
    ["diagnostics that are not a list", { ...entry, loadDiagnostics: {} }],
    [
      "a diagnostic without a code",
      { ...entry, driftDiagnostics: [{ severity: "error", message: "m" }] },
    ],
    [
      "a skipped statement without its file",
      { ...entry, skipped: [{ stmt: "x" }] },
    ],
    ["no entry", undefined],
  ])("rejects %s", (_label, value) => {
    expect(isStoredPlan(value)).toBe(false);
  });
});
