import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import {
  blockOwners,
  getBlockOwners,
} from "../../../src/cli/contract/block-owners.ts";
import { storageOf } from "../../../src/cli/contract/storage.ts";
import { render } from "../../../src/cli/gen/render.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { getFixtureSnapshot } from "../fixtures/render.ts";

const file = (marker: string, ...statements: string[]): string =>
  [`-- @bsb-block ${marker}`, ...statements].join("\n");

describe("blockOwners", () => {
  it("maps tables, views, types and functions to their block", () => {
    const owners = blockOwners([
      file(
        "invoices@8 managed",
        'create table "better_supabase"."invoices" (id uuid);',
        "create or replace view better_supabase.open_invoices as select 1;",
        "create type better_supabase.invoice_state as enum ('a');",
        'create or replace function "better_supabase"."pay" (id uuid)',
      ),
    ]);

    expect(Object.fromEntries(owners)).toEqual({
      "relation better_supabase.invoices": "invoices",
      "relation better_supabase.open_invoices": "invoices",
      "type better_supabase.invoice_state": "invoices",
      "function better_supabase.pay": "invoices",
    });
  });

  it("uses the instance name and skips the app's own files", () => {
    const table = "create table if not exists better_supabase.jobs (id uuid);";

    expect([
      ...blockOwners([file("tasks@2 managed jobs", table)]).values(),
    ]).toEqual(["jobs"]);

    expect(blockOwners([table]).size).toBe(0);
  });
});

describe("getBlockOwners", () => {
  it("knows the installed blocks before their files exist", async () => {
    const owners = await getBlockOwners(
      resolveConfig({ blocks: ["audit"] }, "/tmp/no-files-here"),
    );

    expect(owners.get("relation better_supabase.audited_tables")).toBe("audit");
  });

  it("reads the blocks once until the config changes", async () => {
    const ownersOf = async (options: Parameters<typeof resolveConfig>[0]) =>
      getBlockOwners(resolveConfig(options, "/tmp/no-files-here"));

    const first = await ownersOf({ blocks: ["audit"] });

    expect(await ownersOf({ blocks: ["audit"] })).toBe(first);
    expect((await ownersOf({ blocks: ["tags"] })).values()).toContain("tags");
  });

  it("is empty without blocks", async () => {
    expect((await getBlockOwners(resolveConfig({}, "/tmp/none"))).size).toBe(0);
  });
});

describe("gen with another block", () => {
  it("regroups the objects of an unchanged database", async () => {
    const snapshot = await getFixtureSnapshot();
    const root = await mkdtemp(join(tmpdir(), "bsb-owners-"));

    const entriesWith = async (block: string): Promise<string[]> => {
      const { files } = await render(
        resolveConfig({ blocks: [block] }, root),
        snapshot,
      );

      const objects = files.find((entry) =>
        entry.path.endsWith("contract.objects.json"),
      );

      return [...(objects?.contents ?? "").matchAll(/"(block [\w-]+)"/g)].map(
        ([, name = ""]) => name,
      );
    };

    expect(await entriesWith("audit")).toContain("block audit");

    const tags = await entriesWith("tags");

    expect(tags).toContain("block tags");
    expect(tags).not.toContain("block audit");
  });
});

describe("storageOf with owners", () => {
  it("lists one entry per block and keeps the hash", async () => {
    const snapshot = await getFixtureSnapshot();

    const first = snapshot.extras.tables.find(
      (table) => table.schema === "public",
    );

    const scope = { schemas: [], whole: ["public"] };
    const plain = storageOf(snapshot, scope);

    const owned = storageOf(snapshot, {
      ...scope,
      owners: new Map([[`relation public.${String(first?.name)}`, "notes"]]),
    });

    expect(Object.keys(plain.objects)).toEqual(["schema public"]);
    expect(Object.keys(owned.objects)).toEqual([
      "block notes",
      "schema public",
    ]);
    expect(owned.hash).toBe(plain.hash);
  });
});
