import { describe, expect, it } from "vitest";

import type { DoctorContext, TextFile } from "../../../src/cli/doctor/rules.ts";
import type {
  CatalogTable,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { BLOCK_WRITE_RULES } from "../../../src/cli/doctor/block-writes.ts";
import { runRules } from "../../../src/cli/doctor/rules.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { snapshotFixture } from "../fixtures/library.ts";

const base = await parseSnapshot(snapshotFixture);

/** The fixture with a table of the app's named `public.credentials`. */
function withAppCredentials(): Snapshot {
  const catalog = structuredClone(toCatalog(base));

  const customers = catalog.tables.find(
    (table) => table.schema === "public" && table.name === "customers",
  );

  // SAFETY: a structured clone of the catalog, which the test owns.
  const tables = catalog.tables as CatalogTable[];
  tables.push({ ...customers!, id: 999_999, name: "credentials" });

  // SAFETY: the catalog is plain data; fromCatalog reads it back.
  return fromCatalog(catalog);
}

const run = (sources: readonly TextFile[], snapshot: Snapshot = base) =>
  runRules(
    {
      config: resolveConfig({ blocks: ["credentials"] }, "/project"),
      snapshot,
      configToml: undefined,
      envFiles: [],
      gitignore: "",
      sources,
    } satisfies DoctorContext,
    BLOCK_WRITE_RULES,
  );

const tier = (
  type: string | undefined,
): NonNullable<DoctorContext["symbols"]> => ({
  root: "/app",
  tier: {
    version: "7.1.0",
    references: () => [],
    declaration: () => undefined,
    typeOf: () => type,
    failure: () => undefined,
    close: () => {},
  },
});

const WRITES: TextFile = {
  path: "src/app/settings/actions.ts",
  text: [
    'import { createClient } from "@/lib/supabase/server";',
    "",
    "export async function save(supabase) {",
    '  await supabase.schema("better_supabase").from("credentials").insert({});',
    "  await supabase",
    '    .from("credentials")',
    '    .update({ name: "x" })',
    '    .eq("id", 1);',
    '  await supabase.from("credentials").select("*");',
    '  await supabase.schema("public").from("credentials").delete();',
    "}",
  ].join("\n"),
};

describe("BS351", () => {
  it("reports writes to a block's table, with and without .schema()", async () => {
    const findings = await run([WRITES]);

    expect(findings).toEqual([
      expect.objectContaining({
        code: "BS351",
        severity: "warning",
        target: "src/app/settings/actions.ts:4",
        location: { file: "src/app/settings/actions.ts", line: 4 },
        message: expect.stringContaining(
          "calls .insert() on better_supabase.credentials, the secrets table of blocks.credentials",
        ),
      }),
      expect.objectContaining({
        target: "src/app/settings/actions.ts:6",
        message: expect.stringContaining("calls .update()"),
      }),
    ]);
  });

  it("reports writes through the app's view over a block's table", async () => {
    const findings = await runRules(
      {
        config: resolveConfig({ blocks: ["credentials"] }, "/project"),
        snapshot: base,
        configToml: undefined,
        envFiles: [],
        gitignore: "",
        sqlFiles: [
          {
            path: "supabase/schemas/030_projections.sql",
            text: "create view public.safe_credentials with (security_invoker = true) as select id, name from better_supabase.credentials;",
          },
        ],
        sources: [
          {
            path: "src/app/actions.ts",
            text: [
              "export async function save(db, supabase) {",
              '  await db.safeCredentials.update("1", { name: "x" });',
              '  await supabase.from("safe_credentials").delete();',
              "  await db.safeCredentials.list();",
              "}",
            ].join("\n"),
          },
        ],
      },
      BLOCK_WRITE_RULES,
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "src/app/actions.ts:2",
      "src/app/actions.ts:3",
    ]);

    expect(findings[0]?.message).toContain(
      "calls .update() on public.safe_credentials, the app's view over better_supabase.credentials",
    );
  });

  it("ignores writes in comments and strings", async () => {
    const findings = await run([
      {
        path: "src/app/notes.ts",
        text: [
          '// await supabase.from("credentials").insert({});',
          'const doc = `supabase.from("credentials").delete()`;',
          "export const ok = doc;",
        ].join("\n"),
      },
    ]);

    expect(findings).toEqual([]);
  });

  it("drops a typed write on a receiver TypeScript types as a collection", async () => {
    const sources = [
      {
        path: "src/app/keep.ts",
        text: "export const save = (cache) => cache.webhookEndpoints.create({});",
      },
    ];

    const findings = async (type: string | undefined) =>
      runRules(
        {
          config: resolveConfig({ blocks: ["webhooks"] }, "/project"),
          snapshot: base,
          configToml: undefined,
          envFiles: [],
          gitignore: "",
          sources,
          symbols: tier(type),
        } satisfies DoctorContext,
        BLOCK_WRITE_RULES,
      );

    expect(await findings("Map<string, string>")).toEqual([]);
    expect(await findings(undefined)).toHaveLength(1);
  });

  it("leaves a table of the app's with the same name alone", async () => {
    const findings = await run([WRITES], withAppCredentials());

    expect(findings.map((finding) => finding.target)).toEqual([
      "src/app/settings/actions.ts:4",
    ]);
  });

  it("stays quiet without blocks", async () => {
    expect(
      await runRules(
        {
          config: resolveConfig({}, "/project"),
          snapshot: base,
          configToml: undefined,
          envFiles: [],
          gitignore: "",
          sources: [WRITES],
        },
        BLOCK_WRITE_RULES,
      ),
    ).toEqual([]);
  });

  it("stays quiet when the blocks create no tables", async () => {
    expect(
      await runRules(
        {
          config: resolveConfig({ blocks: ["mfa"] }, "/project"),
          snapshot: base,
          configToml: undefined,
          envFiles: [],
          gitignore: "",
          sources: [WRITES],
        },
        BLOCK_WRITE_RULES,
      ),
    ).toEqual([]);
  });

  it("reports typed client writes to a block's table, not the block client", async () => {
    const findings = await runRules(
      {
        config: resolveConfig({ blocks: ["webhooks"] }, "/project"),
        snapshot: base,
        configToml: undefined,
        envFiles: [],
        gitignore: "",
        sources: [
          {
            path: "src/app/hooks/actions.ts",
            text: [
              "export async function save(db) {",
              '  await db.webhookEndpoints.create({ url: "https://x.test" });',
              "  await db.webhookEndpoints.list();",
              '  await db.webhooks.createEndpoint({ url: "https://x.test" });',
              '  await db.webhooks.delete("id");',
              '  await db.notes.update("id", {});',
              "}",
            ].join("\n"),
          },
        ],
      },
      BLOCK_WRITE_RULES,
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "src/app/hooks/actions.ts:2",
    ]);
    expect(findings[0]?.message).toContain(".create() on");
  });
});
