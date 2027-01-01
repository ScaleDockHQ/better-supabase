import { parseArgs } from "citty";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { AuditSqlOptions } from "../../../src/blocks/audit/options.ts";
import type { AdvisorSource, Lint } from "../../../src/cli/doctor/advisors.ts";
import type { DoctorContext, TextFile } from "../../../src/cli/doctor/rules.ts";
import type {
  Catalog,
  CatalogTable,
  Snapshot,
} from "../../../src/cli/introspect/types.ts";
import type { BetterSupabaseConfig } from "../../../src/config/index.ts";

import { parseSnapshot } from "../../../src/cli/commands/snapshot.ts";
import { runSql } from "../../../src/cli/commands/sql.ts";
import { RULES, runRules } from "../../../src/cli/doctor/rules.ts";
import { recordMappingTags } from "../../../src/cli/doctor/tagged-blocks.ts";
import { renderFiles } from "../../../src/cli/gen/render.ts";
import { toCatalog } from "../../../src/cli/introspect/catalog.ts";
import { fromCatalog } from "../../../src/cli/introspect/from-catalog.ts";
import { SQL_ARGS } from "../../../src/cli/sql/args.ts";
import { renderBlocksCached } from "../../../src/cli/sql/render-cache.ts";
import { supabaseConfigFromText } from "../../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import {
  renderBlocks,
  moduleLayout,
  SQL_MODULES,
} from "../../../src/sql/index.ts";
import {
  stubProvider,
  withProvider,
} from "../../fixtures/authorization-provider.ts";
import { snapshotFixture as fixture } from "../fixtures/library.ts";

const base = await parseSnapshot(fixture);

type Mutable<T> = { -readonly [K in keyof T]: T[K] };

function snapshot(
  change: (tables: Mutable<CatalogTable>[], catalog: Mutable<Catalog>) => void,
): Snapshot {
  const copy = structuredClone(toCatalog(base)) as Mutable<Catalog>;
  change(copy.tables as Mutable<CatalogTable>[], copy);

  return fromCatalog(copy);
}

const table = (tables: Mutable<CatalogTable>[], name: string) =>
  tables.find((entry) => entry.schema === "public" && entry.name === name) ??
  tables.find((entry) => entry.name === name)!;

const toml = (text: string): DoctorContext["configToml"] =>
  supabaseConfigFromText(text);

function context(
  snap: Snapshot = base,
  extra: Partial<DoctorContext> = {},
  config: BetterSupabaseConfig = {},
): DoctorContext {
  return {
    config: resolveConfig(config, "/project"),
    snapshot: snap,
    configToml: undefined,
    envFiles: [],
    gitignore: "",
    sources: [],
    ...extra,
  };
}

const run = (code: string, ctx: DoctorContext) =>
  runRules(
    ctx,
    RULES.filter((rule) => rule.code === code),
  );

const lint = (overrides: Partial<Lint>): Lint => ({
  name: "function_search_path_mutable",
  title: "Function Search Path Mutable",
  level: "WARN",
  facing: "EXTERNAL",
  categories: ["SECURITY"],
  description: "",
  detail: "Function \\`public.f\\` has a mutable search_path",
  remediation: "https://supabase.com/docs/lint",
  metadata: { schema: "public", name: "f", type: "function" },
  cache_key: "key_f",
  ...overrides,
});

const advisors = (lints: Lint[]): AdvisorSource => ({
  describe: "test",
  lints: () => Promise.resolve(lints),
});

describe("advisor findings (BS100, BS200)", () => {
  it("maps lint objects and levels", async () => {
    const findings = await run(
      "BS100",
      context(base, {
        advisors: advisors([
          lint({}),
          lint({
            name: "security_definer_view",
            level: "ERROR",
            metadata: { schema: "public", name: "v", type: "view" },
            cache_key: "key_v",
          }),
          lint({
            name: "extension_in_public",
            // SAFETY: splinter can report a level the map does not know.
            level: "FATAL" as Lint["level"],
            metadata: { schema: "public", name: "vector", type: "extension" },
            cache_key: "key_ext",
          }),
          lint({ metadata: { name: 1 }, cache_key: "key_odd" }),
        ]),
      }),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        message:
          "Function `public.f` has a mutable search_path [function_search_path_mutable]",
        target: "public.f",
        object: { kind: "function", schema: "public", name: "f" },
      }),
      expect.objectContaining({
        severity: "error",
        object: { kind: "table", schema: "public", name: "v" },
      }),
      expect.objectContaining({ severity: "warning", target: "key_ext" }),
      expect.objectContaining({ target: "key_odd" }),
    ]);
    expect(findings[2]).not.toHaveProperty("object");
  });

  it("reports a non-Error failure", async () => {
    const failing: AdvisorSource = {
      describe: "splinter",
      lints: () => Promise.reject("offline"),
    };

    expect(
      await run("BS200", context(base, { advisors: failing })),
    ).toMatchObject([
      { message: "The performance advisor could not run (splinter): offline" },
    ]);
    expect(await run("BS200", context(base))).toEqual([]);
  });

  it("reports every splinter overlap lint next to BS207", async () => {
    const overlap = (metadata: Lint["metadata"]) =>
      lint({
        name: "multiple_permissive_policies",
        categories: ["PERFORMANCE"],
        metadata,
      });

    const findings = await runRules(
      context(base, {
        advisors: advisors([
          overlap(null),
          overlap({ schema: "public", name: "nowhere", type: "table" }),
          overlap({ schema: "public", name: "notes", type: "table" }),
          overlap({ schema: "public", name: "organizations", type: "table" }),
        ]),
      }),
      RULES.filter((rule) => ["BS200", "BS207"].includes(rule.code)),
    );

    expect(findings.map((finding) => finding.code)).toEqual([
      "BS200",
      "BS200",
      "BS200",
      "BS200",
    ]);
  });
});

describe("BS103", () => {
  it("names public when a policy lists no roles", async () => {
    const snap = snapshot((tables) => {
      table(tables, "tags").policies = [
        {
          name: "open",
          command: "delete",
          roles: [],
          permissive: true,
          using: "(true)",
          check: null,
        },
      ];
    });

    expect(await run("BS103", context(snap))).toMatchObject([
      {
        message:
          'Policy "open" on public.tags allows delete for public with `true`.',
      },
    ]);
  });
});

describe("BS107 without the tenant plugin", () => {
  const policy = (
    name: string,
    command: "select" | "insert",
    using: string | null,
    extra: { check?: string; functions?: string[]; roles?: string[] } = {},
  ) => ({
    name,
    command,
    roles: extra.roles ?? ["authenticated"],
    permissive: true,
    using,
    check: extra.check ?? null,
    ...(extra.functions ? { functions: extra.functions } : {}),
  });

  it("finds tenant tables by their policies and skips tenant roots", async () => {
    const snap = snapshot((tables) => {
      table(tables, "tags").policies = [
        policy("tags_read", "select", null, { check: "org_id = 1" }),
      ];
      table(tables, "notes").policies = [
        policy("notes_read", "select", "true", {
          functions: ["private.is_member"],
        }),
      ];
      table(tables, "contacts").policies = [
        policy("contacts_read", "select", "true"),
      ];
      table(tables, "locations").policies = [
        policy("locations_read", "select", "is_member(organization)", {
          roles: ["anon"],
        }),
      ];
      table(tables, "customers").rls = false;
      table(tables, "organizations").policies = [
        policy("organizations_read", "select", "is_member(id)"),
      ];
    });

    const findings = await run("BS107", context(snap));

    expect(findings.map((finding) => finding.target)).toEqual([
      "public.notes",
      "public.tags",
    ]);
    expect(findings[1]!.message).toContain("no insert, update, delete policy");

    const excluded = await run(
      "BS107",
      context(snap, {}, { gen: { tables: { tags: { exclude: true } } } }),
    );

    expect(excluded.map((finding) => finding.target)).toEqual(["public.notes"]);
  });

  it("skips commands the API roles hold no privilege for", async () => {
    const snap = snapshot((tables) => {
      const tags = table(tables, "tags");
      tags.policies = [
        policy("tags_read", "select", null, { check: "org_id = 1" }),
      ];
      tags.grants = [
        { role: "authenticated", privileges: ["SELECT", "INSERT"] },
      ];
      tags.columnGrants = [
        { column: "name", role: "authenticated", privileges: ["UPDATE"] },
      ];
    });

    const [finding] = await run("BS107", context(snap));

    expect(finding?.message).toContain("no insert, update policy");
  });

  it("counts a policy that calls one of the provider's functions as tenant-scoped", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy("notes_read", "select", "true", {
          functions: ["authz.can_read"],
        }),
      ];
    });

    const config = {
      auth: {
        authorization: withProvider({
          requires: [
            { function: "authz.can_read", args: "uuid", role: "authenticated" },
          ],
        }),
      },
    };

    expect(
      (await run("BS107", context(snap, {}, config))).map(
        (finding) => finding.target,
      ),
    ).toEqual(["public.notes"]);
    expect(await run("BS107", context(snap))).toEqual([]);
  });

  it("counts a restrictive with check (false) policy as covering insert", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy("notes_read", "select", "is_member(organization_id)"),
        {
          name: "notes_no_insert",
          command: "insert",
          roles: ["authenticated"],
          permissive: false,
          using: null,
          check: "false",
        },
        ...(["update", "delete"] as const).map((command) => ({
          name: `notes_no_${command}`,
          command,
          roles: ["authenticated"],
          permissive: false,
          using: "false",
          check: null,
        })),
      ];
    });

    expect(await run("BS107", context(snap))).toEqual([]);
  });

  it("counts a restrictive using (false) policy as covering the command", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        policy("notes_read", "select", "is_member(organization_id)"),
        {
          name: "notes_no_write",
          command: "all",
          roles: ["authenticated"],
          permissive: false,
          using: "false",
          check: null,
        },
      ];
    });

    expect(await run("BS107", context(snap))).toEqual([]);
  });
});

describe("BS204, BS210, BS301", () => {
  it("skips the tenant index check without the tenant plugin", async () => {
    expect(await run("BS204", context())).toEqual([]);
  });

  it("checks a private schema, a per-table column and a user-scoped table", async () => {
    const snap = snapshot((tables) => {
      const notes = structuredClone(table(tables, "notes"));
      notes.schema = "billing";
      notes.name = "invoices";
      notes.indexes = notes.indexes.filter(
        (index) => index.columns[0] !== "organization_id",
      );
      tables.push(notes);

      const customers = table(tables, "customers");
      customers.columns = [
        ...customers.columns,
        { ...customers.columns[0]!, name: "workspace_id" },
      ];

      const profiles = structuredClone(notes);
      profiles.schema = "public";
      profiles.name = "profiles";
      profiles.columns = [
        ...profiles.columns,
        { ...profiles.columns[0]!, name: "user_id" },
      ];
      profiles.indexes = [];
      tables.push(profiles);
    });

    const findings = await run(
      "BS204",
      context(
        snap,
        {},
        // SAFETY: appTables is a resolve input, not a grouped config key, and
        // the audit columns entry is the per-table tenant override the rule
        // reads by table name.
        {
          database: { schemas: ["public", "billing"] },
          blocks: {
            memberships: {},
            audit: { columns: { customers: { tenant: "workspace_id" } } },
          },
          appTables: { profiles: { scope: "user" } },
        } as BetterSupabaseConfig,
      ),
    );

    const targets = findings.map((finding) => finding.target);

    expect(targets).toContain("billing.invoices.organization_id");
    expect(targets).toContain("public.customers.workspace_id");
    expect(targets).toContain("public.profiles.user_id");
    expect(targets).not.toContain("public.customers.organization_id");
  });

  it("names a partial index and a column that is not first", async () => {
    const snap = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.indexes = [
        {
          name: "notes_live",
          columns: ["organization_id"],
          unique: false,
          primary: false,
          partial: true,
          method: "btree",
          predicate: "(archived_at IS NULL)",
        },
      ];
      const customers = table(tables, "customers");
      customers.indexes = [
        {
          name: "customers_name_tenant",
          columns: ["name", "organization_id"],
          unique: false,
          primary: false,
          partial: false,
          method: "btree",
          predicate: null,
        },
      ];
    });

    const findings = await run(
      "BS204",
      context(snap, {}, { blocks: { memberships: {} } }),
    );

    const notes = findings.find(
      (finding) => finding.target === "public.notes.organization_id",
    );

    const customers = findings.find(
      (finding) => finding.target === "public.customers.organization_id",
    );

    expect(notes?.message).toContain(
      "only has a partial index starting with it",
    );
    expect(notes?.message).toContain(
      "create index on public.notes (organization_id);",
    );
    expect(customers?.message).toContain("is in an index but not first");
    expect(customers?.message).toContain(
      "create index on public.customers (organization_id);",
    );
  });

  it("accepts aggregates enabled with on, and passes code without them", async () => {
    const withSetting = (value: string): Snapshot => ({
      ...base,
      extras: {
        ...base.extras,
        roleSettings: {
          authenticator: { "pgrst.db_aggregates_enabled": value },
        },
      },
    });

    const sources = [{ path: "a.ts", text: "db.x.aggregate({})" }];

    expect(await run("BS210", context(withSetting("on"), { sources }))).toEqual(
      [],
    );
    expect(
      await run(
        "BS210",
        context(withSetting("off"), {
          sources: [{ path: "b.ts", text: "db.x.list()" }],
        }),
      ),
    ).toEqual([]);
  });

  it("ignores policies without a using clause for soft delete", async () => {
    const snap = snapshot((tables) => {
      table(tables, "customers").policies = [
        {
          name: "insert_only",
          command: "all",
          roles: ["authenticated"],
          permissive: true,
          using: null,
          check: "true",
        },
      ];
    });

    expect(
      await run(
        "BS301",
        context(
          snap,
          {},
          { blocks: { trash: { options: { deletedAt: "archived_at" } } } },
        ),
      ),
    ).toEqual([]);
  });
});

describe("BS302 bucket drift in config.toml", () => {
  const config: BetterSupabaseConfig = {
    database: {
      buckets: {
        docs: {
          path: "{organizationId}/{file}",
          public: false,
          fileSizeLimit: "1KiB",
          allowedMimeTypes: ["application/pdf"],
        },
      },
    },
  };

  it("reads numeric sizes and missing mime lists", async () => {
    const findings = await run(
      "BS302",
      context(
        base,
        {
          configToml: toml(
            "[storage.buckets.docs]\npublic = false\nfile_size_limit = 2048\n",
          ),
        },
        config,
      ),
    );

    const inToml = findings.filter(
      (finding) => finding.target === "[storage.buckets.docs]",
    );

    expect(
      inToml.map((finding) => [finding.message, finding.location?.line]),
    ).toEqual([
      [
        "supabase/config.toml [storage.buckets.docs]: file size limit differs",
        1,
      ],
      [
        "supabase/config.toml [storage.buckets.docs]: allowed MIME types differ",
        1,
      ],
    ]);
  });

  it("ignores a bucket entry that is not a table", async () => {
    const findings = await run(
      "BS302",
      context(
        base,
        { configToml: toml("[storage.buckets]\ndocs = true\n") },
        config,
      ),
    );

    expect(
      findings.every((finding) => finding.target === "storage.buckets.docs"),
    ).toBe(true);
  });

  it("locates a bucket header that quotes the bucket name", async () => {
    const findings = await run(
      "BS302",
      context(
        base,
        {
          configToml: toml(
            '[storage.buckets."docs"]\npublic = true\nfile_size_limit = "1KiB"\nallowed_mime_types = ["application/pdf"]\n',
          ),
        },
        config,
      ),
    );

    const inToml = findings.filter(
      (finding) => finding.target === "[storage.buckets.docs]",
    );

    expect(inToml).toEqual([
      expect.objectContaining({
        message: "supabase/config.toml [storage.buckets.docs]: public is true",
      }),
    ]);
    expect(inToml[0]?.location).toEqual({
      file: "supabase/config.toml",
      line: 1,
    });
  });

  it("compares versioning and lifecycle when Storage reports them", async () => {
    const versioned: BetterSupabaseConfig = {
      database: {
        buckets: {
          docs: {
            ...config.database!.buckets!["docs"]!,
            versioning: true,
            lifecycle: {
              rules: [{ noncurrentVersionExpiration: { noncurrentDays: 30 } }],
            },
          },
        },
      },
    };

    const withBucket = (extra: Record<string, unknown>) =>
      snapshot((_tables, catalog) => {
        catalog.buckets = [
          {
            id: "docs",
            public: false,
            fileSizeLimit: 1024,
            allowedMimeTypes: ["application/pdf"],
            ...extra,
          },
        ];
      });

    const messages = async (extra: Record<string, unknown>) =>
      (await run("BS302", context(withBucket(extra), {}, versioned))).map(
        (finding) => finding.message,
      );

    expect(await messages({})).toEqual([]);
    expect(
      await messages({
        versioning: "ENABLED",
        lifecycle: {
          rules: [
            {
              id: "x",
              status: "Enabled",
              filter: {},
              noncurrentVersionExpiration: { noncurrentDays: 30 },
            },
          ],
        },
      }),
    ).toEqual([]);
    expect(await messages({ versioning: "DISABLED", lifecycle: null })).toEqual(
      [
        'Bucket docs: Bucket "docs" versioning is DISABLED',
        'Bucket docs: Bucket "docs" lifecycle policy differs',
      ],
    );
  });
});

describe("generated and module files (BS303, BS304)", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-rules-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  async function write(path: string, contents: string): Promise<void> {
    await mkdir(dirname(join(root, path)), { recursive: true });
    await writeFile(join(root, path), contents);
  }

  const rooted = (config: BetterSupabaseConfig = {}): DoctorContext => ({
    ...context(),
    config: resolveConfig(config, root),
  });

  it("reports missing and stale generated files", async () => {
    const ctx = rooted();
    const files = await renderFiles(ctx.config, ctx.snapshot);

    expect(files.length).toBeGreaterThanOrEqual(2);

    const missing = await run("BS303", ctx);

    expect(missing.map((finding) => finding.message)).toEqual(
      files.map(
        (file) => `${file.path} is missing. Run \`better-supabase gen\`.`,
      ),
    );
    expect(missing[0]).not.toHaveProperty("location");

    await write(files[0]!.path, files[0]!.contents);
    await write(files[1]!.path, "// edited\n");
    const stale = await run("BS303", ctx);

    expect(stale).toEqual([
      expect.objectContaining({
        severity: "error",
        target: files[1]!.path,
        message: `${files[1]!.path} is out of date. Run \`better-supabase gen\`.`,
        location: { file: files[1]!.path, line: 1 },
      }),
      ...stale.slice(1),
    ]);
    expect(stale.map((finding) => finding.target)).not.toContain(
      files[0]!.path,
    );
  });

  it("names an Insert type that requires a column a repository extension fills", async () => {
    const ctx = rooted({ blocks: { "updated-at": {}, "created-by": {} } });
    const files = await renderFiles(ctx.config, ctx.snapshot);

    for (const file of files) {
      await write(file.path, file.contents);
    }

    expect(await run("BS303", ctx)).toEqual([]);

    const main = files.find((file) =>
      file.contents.includes("export type Models = {"),
    )!;

    // The module an earlier release wrote for a view, or under
    // `stamp: "trigger"`: the extension's columns are required on Insert.
    const lines = main.contents.split("\n");

    const insert = lines.indexOf(
      "    Insert: {",
      lines.indexOf("  customers: {"),
    );

    const created = lines.indexOf("      created_at?: string;", insert);

    const updatedBy = lines.indexOf(
      "      updated_by?: string | null;",
      insert,
    );

    lines[created] = "      created_at: string;";
    lines[updatedBy] = "      updated_by: string | null;";
    await write(main.path, lines.join("\n"));

    const findings = await run("BS303", ctx);

    expect(findings.map(({ target, location }) => [target, location])).toEqual([
      [main.path, { file: main.path, line: 1 }],
      ["customers.created_at", { file: main.path, line: created + 1 }],
      ["customers.updated_by", { file: main.path, line: updatedBy + 1 }],
    ]);
    expect(findings[1]?.message).toBe(
      `${main.path}: the Insert type of customers requires created_at, which the timestamps() extension fills. A create or upsert that passes it fails with invalid_request unless it passes { override: true }. Run \`better-supabase gen\`, then drop the value from those calls or pass { override: true } where it is meant.`,
    );
  });

  it("renders api-keys scopes from the provider's permissions, and skips without them", async () => {
    const config: BetterSupabaseConfig = {
      blocks: { "api-keys": { options: { scopes: "catalog" } } },
    };

    const missing = await run(
      "BS304",
      rooted({ ...config, auth: { authorization: stubProvider } }),
    );

    expect(missing.map((finding) => finding.target)).toContain(
      "supabase/schemas/900_better_supabase_028_api_keys.sql",
    );
    expect(await run("BS304", rooted(config))).toEqual([]);
  });

  it("renders the same layout as sql sync for schema-derived modules", async () => {
    await write(
      "supabase/schemas/010_notes.sql",
      "create table public.notes (id int);\ncreate table public.jobs (id int);\nalter table public.jobs enable row level security;\ncreate policy notes_read on public.notes for select to authenticated using (true);\n",
    );

    const config: BetterSupabaseConfig = {
      blocks: {
        grants: { options: { fromPolicies: true } },
        sessions: { options: { policies: true } },
      },
    };

    const ctx = rooted(config);
    const missing = await run("BS304", ctx);

    expect(missing.length).toBeGreaterThanOrEqual(2);

    const synced = await runSql(ctx.config, parseArgs(["sync"], SQL_ARGS));

    expect(synced.code).toBe(0);
    expect(await run("BS304", ctx)).toEqual([]);

    const grants = await readFile(
      join(root, "supabase/schemas/900_better_supabase_013_grants.sql"),
      "utf-8",
    );

    expect(grants).toContain('"public"."jobs"');
  });

  it("checks the SQL modules in blocks", async () => {
    expect(await run("BS304", rooted())).toEqual([]);

    const ctx = rooted({ blocks: ["updated-at", "audit"] });

    const files = await renderBlocksCached(
      ctx.config,
      ctx.config.blockNames,
      moduleLayout(ctx.config),
    );

    const missing = await run("BS304", ctx);

    expect(missing.map((finding) => finding.target)).toEqual(
      files.map((file) => file.path),
    );
    expect(missing[0]!.message).toMatch(/\(prelude\) is missing\./);
    expect(missing[1]!.message).toMatch(/\(updated-at\) is missing\./);
    expect(missing[0]!.message).toContain(
      "then `supabase db schema declarative sync`.",
    );

    const migra = await run("BS304", {
      ...ctx,
      configToml: toml("[experimental.pgdelta]\nenabled = false\n"),
    });

    expect(migra[0]!.message).toContain("then `supabase db diff`.");

    const migrations = await run("BS304", {
      ...ctx,
      config: {
        ...ctx.config,
        sql: { ...ctx.config.sql, workflow: "migrations" },
      },
    });

    expect(migrations[0]!.message).toContain("then `supabase migration up`.");

    const data = files.find((file) => file.kind === "data")!;

    expect(
      missing.find((finding) => finding.target === data.path)!.message,
    ).toContain("which also writes the rows into a migration");

    const audit = files.find(
      (file) => file.module === "audit" && file.kind === "schema",
    );

    for (const file of files) {
      await write(file.path, file.contents);
    }

    await write(
      audit!.path,
      audit!.contents.replace("create table", "-- changed\ncreate table"),
    );

    expect(await run("BS304", ctx)).toEqual([
      expect.objectContaining({
        target: audit!.path,
        message: `${audit!.path} (audit) was edited by hand. Move the change to an override file or a SQL hook, or run \`better-supabase upgrade --force\`.`,
        location: { file: audit!.path, line: 1 },
      }),
    ]);

    await write(
      audit!.path,
      audit!.contents
        .replace(/^-- @bsb-hash .*\n/m, "")
        .replace("create schema", "-- older\ncreate schema"),
    );

    expect(await run("BS304", ctx)).toEqual([
      expect.objectContaining({
        target: audit!.path,
        message: expect.stringContaining("(audit) is out of date"),
      }),
    ]);
  });

  it("reports a module file whose hash marker is gone (BS714)", async () => {
    const ctx = {
      ...rooted({ blocks: ["audit"] }),
      configToml: toml("[db]\n"),
    };

    const files = renderBlocks(["audit"], moduleLayout(ctx.config));

    for (const file of files) {
      await write(file.path, file.contents);
    }

    expect(await run("BS714", ctx)).toEqual([]);

    const audit = files.find(
      (file) => file.module === "audit" && file.kind === "schema",
    )!;

    await write(audit.path, audit.contents.replace(/^-- @bsb-hash .*\n/m, ""));

    expect(await run("BS714", ctx)).toEqual([
      expect.objectContaining({
        target: audit.path,
        message: expect.stringContaining("better-supabase gen sql"),
      }),
    ]);
  });

  it("reports block files no installed block renders, apart from edited ones", async () => {
    const ctx = rooted({ blocks: ["audit"] });

    const files = await renderBlocksCached(
      ctx.config,
      ["audit"],
      moduleLayout(ctx.config),
    );

    for (const file of files) {
      await write(file.path, file.contents);
    }

    const tags = renderBlocks(["tags"], moduleLayout(ctx.config)).find(
      (file) => file.module === "tags" && file.kind === "schema",
    )!;

    await write(tags.path, tags.contents);
    await write(
      "supabase/schemas/010_app.sql",
      "create table public.notes ();\n",
    );

    expect(await run("BS304", ctx)).toEqual([
      expect.objectContaining({
        target: tags.path,
        message: `${tags.path} is left from a block that is no longer installed. Run \`better-supabase upgrade\` to remove it.`,
      }),
    ]);

    await write(tags.path, `${tags.contents}\n-- mine\n`);

    expect((await run("BS304", ctx))[0]!.message).toContain(
      "is left from a block that is no longer installed, and it was edited by hand",
    );
  });

  it("checks the newest module migration under the migrations workflow", async () => {
    const ctx = rooted({
      database: { sql: { workflow: "migrations" } },
      blocks: ["memberships", "mfa"],
    });

    const missing = await run("BS304", ctx);

    expect(missing.map((finding) => finding.message)).toEqual(
      ["prelude", "updated-at", "memberships", "mfa"].map(
        (module) =>
          `${module} in supabase/migrations/<stamp>_better_supabase_modules.sql is missing. Run \`better-supabase upgrade\`, then \`supabase migration up\`.`,
      ),
    );

    const files = await renderBlocksCached(ctx.config, ["memberships", "mfa"], {
      ...moduleLayout(ctx.config),
      rerunnable: true,
    });

    const name =
      "supabase/migrations/20200101000000_better_supabase_modules.sql";

    await write(
      name,
      files
        .filter((file) => file.kind !== "test")
        .map((file) => file.contents)
        .join("\n")
        .replace(
          /^-- @bsb-block memberships@3/m,
          "-- @bsb-block memberships@1",
        ),
    );

    expect(await run("BS304", ctx)).toEqual([]);
    expect(await run("BS311", ctx)).toEqual([
      expect.objectContaining({
        target: name,
        message: expect.stringContaining("has memberships version 1"),
      }),
    ]);
  });

  it("still checks the pgTAP files under the migrations workflow", async () => {
    const ctx = rooted({
      database: { sql: { workflow: "migrations" } },
      blocks: ["pgtap"],
    });

    const files = renderBlocks(["pgtap"], moduleLayout(ctx.config));
    const test = files.find((file) => file.kind === "test");

    expect(test).toBeDefined();

    await write(
      "supabase/migrations/20200101000000_better_supabase_modules.sql",
      files
        .filter((file) => file.kind !== "test")
        .map((file) => file.contents)
        .join("\n"),
    );

    expect((await run("BS304", ctx)).map((finding) => finding.target)).toEqual([
      test!.path,
    ]);

    await write(test!.path, test!.contents);

    expect(await run("BS304", ctx)).toEqual([]);
  });

  it("reports a module behind its version in BS311, not BS304", async () => {
    const ctx = rooted({ blocks: ["memberships"] });

    const files = await renderBlocksCached(
      ctx.config,
      ["memberships"],
      moduleLayout(ctx.config),
    );

    for (const module of files) {
      await write(module.path, module.contents);
    }

    const file = files.find(
      (module) => module.module === "memberships" && module.kind === "schema",
    );

    await write(file!.path, file!.contents.replace(/^-- @bsb-block .*\n/m, ""));

    expect(await run("BS304", ctx)).toEqual([]);
    expect(await run("BS311", ctx)).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: file!.path,
        message: expect.stringContaining(
          "has memberships version 1; this release ships version 3. Upgrades start at better-supabase 0.95: run `npx better-supabase@0.95 upgrade` and apply its migrations first. Then run `better-supabase upgrade`",
        ),
      }),
    ]);

    await write(file!.path, file!.contents);

    expect(await run("BS311", ctx)).toEqual([]);
  });

  it("reads modules on a live database in BS311", async () => {
    const ctx = rooted({ blocks: ["memberships", "mfa"] });

    const live = (rows: Record<string, unknown>[] | Error) => ({
      ...ctx,
      database: {
        describe: "test",
        session: true,
        query: <R>() =>
          rows instanceof Error
            ? Promise.reject(rows)
            : Promise.resolve(rows as R[]),
      },
    });

    expect(
      await run(
        "BS311",
        live([
          { name: "memberships", version: 1 },
          { name: "mfa", version: 1 },
          { name: "audit", version: 0 },
        ]),
      ),
    ).toEqual([
      expect.objectContaining({
        target: "better_supabase.blocks.memberships",
        message: expect.stringContaining(
          "The database has memberships version 1; this release ships version 3. Upgrades start at better-supabase 0.95",
        ),
      }),
    ]);
    expect(await run("BS311", live(new Error("no table")))).toEqual([]);
  });

  it("skips the read-sets module when the read sets could not be loaded", async () => {
    const ctx = rooted({ blocks: ["read-sets"] });

    expect(
      (await run("BS304", { ...ctx, readSets: { skipped: "no config" } })).map(
        (finding) => finding.message,
      ),
    ).toEqual([]);
    expect(
      (await run("BS304", { ...ctx, readSets: [] })).map(
        (finding) => finding.target,
      ),
    ).toEqual(
      renderBlocks(["read-sets"], moduleLayout(ctx.config)).map(
        (file) => file.path,
      ),
    );
  });
});

describe("module upgrades (BS309, BS310)", () => {
  it("reports deprecated module symbols in schema files and policies", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        {
          name: "organization members",
          command: "select",
          roles: ["authenticated"],
          permissive: true,
          using: "(org_id = (auth.jwt() ->> 'org_id')::uuid)",
          check: null,
        },
      ];
    });

    const findings = await run(
      "BS309",
      context(
        snap,
        {
          sqlFiles: [
            {
              path: "supabase/schemas/100_notes.sql",
              text: "create view v as\nselect better_supabase.current_org_id();\n",
            },
            {
              path: "supabase/migrations/1_old.sql",
              text: "select better_supabase.current_org_id();",
            },
            {
              path: "../../supabase/migrations/2_old.sql",
              text: "select better_supabase.current_org_id();",
            },
            {
              path: "supabase/schemas/900_better_supabase_004_memberships.sql",
              text: "-- @bsb-block memberships@2 managed\nselect better_supabase.current_org_id();",
            },
          ],
        },
        { blocks: ["memberships"] },
      ),
    );

    expect(
      findings.map((finding) => [finding.target, finding.location]),
    ).toEqual([
      [
        "supabase/schemas/100_notes.sql:better_supabase.current_org_id",
        { file: "supabase/schemas/100_notes.sql", line: 2 },
      ],
      ["public.notes.organization members:org_id", undefined],
    ]);
    expect(findings[0]!.message).toContain(
      "removed in 0.2.0. Use better_supabase.current_tenant_id().",
    );
    expect(
      await run(
        "BS309",
        context(
          snap,
          {},
          { blocks: ["memberships"], auth: { tenant: { claim: "org_id" } } },
        ),
      ),
    ).toEqual([]);
    expect(await run("BS309", context(snap))).toEqual([]);
  });

  it("reports a renamed module column used unqualified next to its table", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").policies = [
        {
          name: "own rows",
          command: "select",
          roles: ["authenticated"],
          permissive: true,
          using:
            "(exists (select 1 from better_supabase.memberships m where m.org_id = notes.tenant))",
          check: null,
        },
      ];
    });

    const sqlFiles = [
      {
        path: "supabase/schemas/100_notes.sql",
        text: "create view v as select 1;\ncreate view w as\nselect m.org_id\nfrom better_supabase.memberships m;\n",
      },
      {
        path: "supabase/schemas/110_other.sql",
        text: "select org_id from public.notes;",
      },
    ];

    const findings = await run(
      "BS309",
      context(snap, { sqlFiles }, { blocks: ["memberships"] }),
    );

    expect(
      findings.map((finding) => [finding.target, finding.location]),
    ).toEqual([
      [
        "supabase/schemas/100_notes.sql:memberships.org_id",
        { file: "supabase/schemas/100_notes.sql", line: 3 },
      ],
      ["public.notes.own rows:memberships.org_id", undefined],
    ]);
    expect(
      await run(
        "BS309",
        context(
          snap,
          { sqlFiles },
          { blocks: { memberships: { ownership: "custom" } } },
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS309",
        context(
          snap,
          { sqlFiles },
          {
            blocks: {
              memberships: { tables: { memberships: "public.notes" } },
            },
          },
        ),
      ),
    ).toEqual([]);
  });

  it("reports a table with a module trigger and an equivalent one", async () => {
    const trigger = (name: string, fn: string) => ({
      name,
      timing: "before" as const,
      events: ["update" as const],
      level: "row" as const,
      function: fn,
    });

    const snap = snapshot((tables) => {
      table(tables, "notes").triggers = [
        trigger("bsb_updated_at", "better_supabase.set_updated_at"),
        trigger("handle_updated_at", "extensions.moddatetime"),
        trigger("bsb_audit", "better_supabase.audit_trigger"),
        trigger("notify", "public.notify_change"),
      ];
      table(tables, "tags").triggers = [trigger("touch", "public.touch_row")];
    });

    const findings = await run("BS310", context(snap));

    expect(findings).toEqual([
      expect.objectContaining({
        target: "public.notes.handle_updated_at",
        message: expect.stringContaining(
          "select better_supabase.track_updated_at('public.notes', replace_trigger => true)",
        ),
      }),
    ]);
  });

  describe("audit triggers per event", () => {
    const audit = (
      name: string,
      events: ("insert" | "update" | "delete")[],
      extra: object = {},
    ) => ({
      name,
      timing: "after" as const,
      events,
      level: "row" as const,
      function: "better_supabase.audit",
      ...extra,
    });

    const findings = (triggers: ReturnType<typeof audit>[]) =>
      run(
        "BS310",
        context(
          snapshot((tables) => {
            table(tables, "notes").triggers = triggers;
          }),
        ),
      );

    it("passes one trigger per event, with update of and a when condition", async () => {
      expect(
        await findings([
          audit("bsb_audit", ["update"], {
            updateOf: ["title", "body"],
            conditional: true,
          }),
          audit("notes_audit_insert", ["insert"]),
          audit("notes_audit_delete", ["delete"]),
        ]),
      ).toEqual([]);
    });

    it("passes update of on other columns and other arguments", async () => {
      expect(
        await findings([
          audit("bsb_audit", ["update"], { updateOf: ["title"] }),
          audit("notes_audit_body", ["update"], { updateOf: ["body"] }),
        ]),
      ).toEqual([]);
      expect(
        await findings([
          audit("bsb_audit", ["insert"], { args: ["a"] }),
          audit("notes_audit_b", ["insert"], { args: ["b"] }),
        ]),
      ).toEqual([]);
    });

    it("reports two triggers of the function on the same event", async () => {
      expect(
        await findings([
          audit("bsb_audit", ["insert", "update", "delete"]),
          audit("notes_audit", ["update"]),
        ]),
      ).toEqual([
        expect.objectContaining({ target: "public.notes.notes_audit" }),
      ]);
    });
  });
});

describe("exposed module schemas (BS312)", () => {
  const api = toml('[api]\nschemas = ["public", "better_supabase", "crm"]\n');

  it("reports better_supabase and modules.*.schema in [api] schemas", async () => {
    const findings = await run(
      "BS312",
      context(
        base,
        { configToml: api },
        { blocks: { memberships: {}, audit: { schema: "crm" } } },
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "better_supabase",
      "crm",
    ]);
    expect(findings[0]!.severity).toBe("error");
  });

  it("skips projects without SQL modules or exposed module schemas", async () => {
    expect(await run("BS312", context(base, { configToml: api }))).toEqual([]);
    expect(
      await run(
        "BS312",
        context(
          base,
          { configToml: toml('[api]\nschemas = ["public"]\n') },
          {
            blocks: ["memberships"],
            database: { schemas: ["public", "better_supabase"] },
          },
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS312",
        context(
          base,
          {},
          {
            blocks: ["memberships"],
            database: { schemas: ["public", "better_supabase"] },
          },
        ),
      ),
    ).toHaveLength(1);
  });
});

describe("rate limits wired to PostgREST (BS313)", () => {
  const live = (
    module: string[],
    rows: Record<string, unknown>[] | Error,
  ): Parameters<typeof run>[1] => ({
    ...context(base, {}, { blocks: module }),
    database: {
      describe: "test",
      session: true,
      query: <R>() =>
        rows instanceof Error
          ? Promise.reject(rows)
          : Promise.resolve(rows as R[]),
    },
  });

  it("reports an unset hook and one that doesn't call check_request", async () => {
    expect(
      await run("BS313", live(["rate-limit"], [{ hook: null, calls: false }])),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "authenticator pgrst.db_pre_request",
        message: expect.stringContaining("pgrst.db_pre_request isn't set"),
      }),
    ]);
    expect(
      (
        await run(
          "BS313",
          live(["rate-limit"], [{ hook: "public.pre_request", calls: false }]),
        )
      )[0]!.message,
    ).toBe(
      "pgrst.db_pre_request is public.pre_request, which doesn't call better_supabase.check_request(), so rate limits never apply. Call it from public.pre_request.",
    );
  });

  it("passes the module hook, a chaining hook, and projects without the module or a database", async () => {
    for (const row of [
      { hook: "better_supabase.check_request", calls: false },
      { hook: "public.pre_request", calls: true },
    ]) {
      expect(await run("BS313", live(["rate-limit"], [row]))).toEqual([]);
    }

    expect(
      await run("BS313", live(["memberships"], [{ hook: null, calls: false }])),
    ).toEqual([]);
    expect(
      await run("BS313", live(["rate-limit"], new Error("denied"))),
    ).toEqual([]);
    expect(
      await run("BS313", context(base, {}, { blocks: ["rate-limit"] })),
    ).toEqual([]);
  });
});

describe("rate limits without the pre-request hook (BS313)", () => {
  it("skips the check when preRequest is false", async () => {
    const database = {
      describe: "test",
      session: true,
      query: <R>() => Promise.resolve([{ hook: null, calls: false }] as R[]),
    };

    const modules = (preRequest: boolean) =>
      context(
        base,
        { database },
        { blocks: { "rate-limit": { options: { preRequest } } } },
      );

    expect(await run("BS313", modules(false))).toEqual([]);
    expect(await run("BS313", modules(true))).toHaveLength(1);
  });
});

describe("audit registrations of dropped tables (BS322)", () => {
  const live = (
    module: string[],
    rows: Record<string, unknown>[] | Error,
  ): Parameters<typeof run>[1] => ({
    ...context(base, {}, { blocks: module }),
    database: {
      describe: "test",
      session: true,
      query: <R>() =>
        rows instanceof Error
          ? Promise.reject(rows)
          : Promise.resolve(rows as R[]),
    },
  });

  it("reports each registration whose table is gone", async () => {
    expect(
      await run("BS322", live(["audit"], [{ oid: "16384" }, { oid: "16390" }])),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "better_supabase.audited_tables 16384",
        message: expect.stringContaining("oid 16384, which no longer exists"),
      }),
      expect.objectContaining({
        target: "better_supabase.audited_tables 16390",
      }),
    ]);
  });

  it("passes a clean registry, projects without the module, a failed query and no database", async () => {
    expect(await run("BS322", live(["audit"], []))).toEqual([]);
    expect(await run("BS322", live(["memberships"], [{ oid: "1" }]))).toEqual(
      [],
    );
    expect(await run("BS322", live(["audit"], new Error("denied")))).toEqual(
      [],
    );
    expect(
      await run("BS322", context(base, {}, { blocks: ["audit"] })),
    ).toEqual([]);
  });
});

describe("flags past their expiry (BS336)", () => {
  /** The app schema file that adds `columns` to the flags table. */
  const withExpiry = (columns: Record<string, string>) => ({
    config: { blocks: ["flags"] },
    sqlFiles: [
      {
        path: "supabase/schemas/flags.sql",
        text: Object.entries(columns)
          .map(
            ([name, type]) =>
              `alter table "better_supabase"."flags" add column "${name}" ${type};\n`,
          )
          .join(""),
      },
    ],
  });

  const live = (
    app: { config: Parameters<typeof context>[2]; sqlFiles?: TextFile[] },
    rows: Record<string, unknown>[] | Error,
    queries: string[] = [],
  ): Parameters<typeof run>[1] =>
    context(
      base,
      {
        ...(app.sqlFiles === undefined ? {} : { sqlFiles: app.sqlFiles }),
        database: {
          describe: "test",
          session: true,
          query: <R>(sql: string) => {
            queries.push(sql);

            return rows instanceof Error
              ? Promise.reject(rows)
              : Promise.resolve(rows as R[]);
          },
        },
      },
      app.config,
    );

  it("reports each expired flag with its owner", async () => {
    const queries: string[] = [];

    const findings = await run(
      "BS336",
      live(
        withExpiry({ expires_at: "timestamptz", owner: "text" }),
        [
          {
            key: "new-nav",
            expires_at: "2026-01-01 00:00:00+00",
            owner: "growth",
          },
          {
            key: "dark-mode",
            expires_at: "2026-02-01 00:00:00+00",
            owner: null,
          },
        ],
        queries,
      ),
    );

    expect(queries[0]).toContain('f."owner"::text as owner');
    expect(queries[0]).toContain('not f."archived"');
    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "flags:new-nav",
        message: expect.stringContaining(
          'Flag "new-nav" expired on 2026-01-01 00:00:00+00 (owner: growth)',
        ),
      }),
      expect.objectContaining({
        target: "flags:dark-mode",
        message: expect.not.stringContaining("owner:"),
      }),
    ]);
  });

  it("skips projects without the column, the module or a database, and a failed query", async () => {
    const rows = [{ key: "a", expires_at: "2026-01-01", owner: null }];

    expect(
      await run("BS336", live(withExpiry({ owner: "text" }), rows)),
    ).toEqual([]);
    expect(
      await run("BS336", live({ config: { blocks: ["audit"] } }, rows)),
    ).toEqual([]);
    expect(
      await run(
        "BS336",
        live(withExpiry({ expires_at: "timestamptz" }), new Error("denied")),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS336",
        context(base, {}, withExpiry({ expires_at: "timestamptz" }).config),
      ),
    ).toEqual([]);
  });
});

describe("app tables without a mapped column (BS330)", () => {
  const withTables = (...names: string[]) =>
    snapshot((tables) => {
      const notes = table(tables, "notes");

      for (const qualified of names) {
        const [schema = "", name = ""] = qualified.split(".");

        tables.push({ ...notes, schema, name, foreignKeys: [], triggers: [] });
      }
    });

  const secrets = withTables("public.integration_secrets");

  const credentials = {
    blocks: {
      credentials: {
        tables: { secrets: "public.integration_secrets" },
        columns: {
          secrets: { name: "key", tenant: "organization_id", scope: null },
        },
      },
    },
  };

  const live = (rows: Record<string, unknown>[] | Error) => ({
    describe: "test",
    session: true,
    query: <R>() =>
      rows instanceof Error
        ? Promise.reject(rows)
        : Promise.resolve(rows as R[]),
  });

  const columns = (...names: string[]) =>
    names.map((column) => ({
      schema: "public",
      name: "integration_secrets",
      column,
    }));

  it("reports each mapped column the live table lacks", async () => {
    const findings = await run(
      "BS330",
      context(
        secrets,
        { database: live(columns("provider", "organization_id", "vault_id")) },
        credentials,
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "public.integration_secrets.key",
    ]);
    expect(findings[0]).toEqual(
      expect.objectContaining({
        severity: "error",
        message: expect.stringContaining(
          "blocks.credentials.columns.secrets.name",
        ),
      }),
    );
    expect(findings[0]?.message).toContain("Add it in your schema");
  });

  it.each([
    ["a map", { credentials: {} }],
    ["a list of names", ["credentials"]],
  ])(
    "reads the tables a block-table tag maps, without a tables entry, for %s",
    async (_form, blocks) => {
      const tagged = context(
        secrets,
        { database: live(columns("provider", "organization_id", "vault_id")) },
        { blocks },
      );

      recordMappingTags(tagged.config, {
        tables: { credentials: { secrets: "public.integration_secrets" } },
        columns: {
          credentials: { secrets: { name: "key", tenant: "organization_id" } },
        },
      });

      expect(
        (await run("BS330", tagged)).map((finding) => finding.target),
      ).toEqual(["public.integration_secrets.key"]);
    },
  );

  it("reads a tagged column next to a tables entry the config keeps", async () => {
    const tagged = context(
      secrets,
      { database: live(columns("provider", "organization_id", "vault_id")) },
      {
        blocks: {
          credentials: {
            tables: { secrets: "public.integration_secrets" },
            columns: { secrets: { scope: null } },
          },
        },
      },
    );

    recordMappingTags(tagged.config, {
      tables: {},
      columns: {
        credentials: { secrets: { name: "key", tenant: "organization_id" } },
      },
    });

    expect(
      (await run("BS330", tagged)).map((finding) => finding.target),
    ).toEqual(["public.integration_secrets.key"]);
  });

  it("skips an optional column the table lacks unless the config names it", async () => {
    const named = await run(
      "BS330",
      context(
        secrets,
        {
          database: live(
            columns("provider", "key", "organization_id", "vault_id"),
          ),
        },
        {
          blocks: {
            credentials: {
              ...credentials.blocks.credentials,
              columns: {
                secrets: {
                  ...credentials.blocks.credentials.columns.secrets,
                  updatedAt: "changed_at",
                },
              },
            },
          },
        },
      ),
    );

    expect(named.map((finding) => finding.target)).toEqual([
      "public.integration_secrets.changed_at",
    ]);
  });

  it("reports a missing table, and passes a complete one, the block's own tables and no database", async () => {
    expect(
      await run("BS330", context(secrets, { database: live([]) }, credentials)),
    ).toEqual([
      expect.objectContaining({
        target: "public.integration_secrets",
        message: expect.stringContaining("which the database does not have"),
      }),
    ]);
    expect(
      await run(
        "BS330",
        context(
          secrets,
          {
            database: live(
              columns(
                "provider",
                "key",
                "organization_id",
                "vault_id",
                "updated_at",
              ),
            ),
          },
          credentials,
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS330",
        context(
          secrets,
          { database: live([]) },
          { blocks: { credentials: {} } },
        ),
      ),
    ).toEqual([]);
    expect(
      await run("BS330", context(base, { database: live([]) }, credentials)),
    ).toEqual([]);
    expect(await run("BS330", context(secrets, {}, credentials))).toEqual([]);
    expect(
      await run(
        "BS330",
        context(secrets, { database: live(new Error("denied")) }, credentials),
      ),
    ).toEqual([]);
  });

  it("checks the app's tables a block uses only when mapped, once they are mapped", async () => {
    const snap = withTables(
      "better_supabase.notification_deliveries",
      "better_supabase.notification_delivery_events",
      "better_supabase.notification_suppressions",
      "public.delivery_events",
      "public.suppressed_addresses",
    );

    const targets = async (tables: Record<string, string>) =>
      (
        await run(
          "BS330",
          context(
            snap,
            { database: live([]) },
            { blocks: { notifications: { tables } } },
          ),
        )
      ).map((finding) => finding.target);

    expect(await targets({})).toEqual([]);

    expect(
      await targets({
        deliveryEvents: "public.delivery_events",
        suppressions: "public.suppressed_addresses",
      }),
    ).toEqual(
      expect.arrayContaining([
        "public.delivery_events",
        "public.suppressed_addresses",
      ]),
    );
  });
});

describe("enum columns of the app's tables the module writes as text (BS342)", () => {
  const enumSnapshot = snapshot((tables, catalog) => {
    const notes = table(tables, "notes");
    const column = notes.columns[0]!;

    catalog.enums = [
      ...catalog.enums,
      { schema: "public", name: "subject_type", values: ["invoice"] },
      { schema: "public", name: "fiscal_period", values: ["2026"] },
    ];

    const enumColumn = (name: string, udt: string) => ({
      ...column,
      name,
      udt,
      format: udt,
      typeSchema: "public",
      isEnum: true,
      isArray: false,
    });

    tables.push({
      ...notes,
      name: "number_sequences",
      columns: [
        enumColumn("entity", "subject_type"),
        enumColumn("period", "fiscal_period"),
      ],
      foreignKeys: [],
      triggers: [],
    });
  });

  const blocks = {
    blocks: { numbering: { tables: { sequences: "public.number_sequences" } } },
  };

  it("reports an enum column the module writes as text, not one it casts", async () => {
    expect(await run("BS342", context(enumSnapshot, {}, blocks))).toEqual([
      expect.objectContaining({
        severity: "error",
        target: "public.number_sequences.period",
        message: expect.stringContaining(
          "(sequences.period), which is the enum public.fiscal_period",
        ),
      }),
    ]);
  });

  it("passes the block's own tables and tables the snapshot lacks", async () => {
    expect(await run("BS342", context(enumSnapshot))).toEqual([]);
    expect(await run("BS342", context(base, {}, blocks))).toEqual([]);
  });

  it("passes an enum profiles locale, which the module casts, and reports an enum username", async () => {
    const profiles = snapshot((tables, catalog) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      catalog.enums = [
        ...catalog.enums,
        { schema: "public", name: "app_locale", values: ["en", "nl"] },
      ];

      tables.push({
        ...notes,
        name: "profiles",
        columns: ["locale", "username"].map((name) => ({
          ...column,
          name,
          udt: "app_locale",
          format: "app_locale",
          typeSchema: "public",
          isEnum: true,
          isArray: false,
        })),
        foreignKeys: [],
        triggers: [],
      });
    });

    expect(
      await run(
        "BS342",
        context(
          profiles,
          {},
          {
            blocks: {
              profiles: {
                tables: { profiles: "public.profiles" },
                columns: { profiles: { locale: "locale" } },
              },
            },
          },
        ),
      ),
    ).toEqual([
      expect.objectContaining({ target: "public.profiles.username" }),
    ]);
  });
});

describe("app table's check rejects values a block writes (BS361)", () => {
  const appTable = (
    tables: Mutable<CatalogTable>[],
    catalog: Mutable<Catalog>,
    columns: readonly string[],
    checks: readonly { readonly name: string; readonly definition: string }[],
    enumType?: string,
  ) => {
    const notes = table(tables, "notes");
    const column = notes.columns[0]!;

    const uuid = new Set(["id", "recipient_id"]);

    tables.push({
      ...notes,
      id: 0,
      name: "notification_deliveries",
      columns: columns.map((name) => ({
        ...column,
        name,
        udt:
          enumType !== undefined && name === "status"
            ? enumType
            : uuid.has(name)
              ? "uuid"
              : "text",
        format:
          enumType !== undefined && name === "status"
            ? enumType
            : uuid.has(name)
              ? "uuid"
              : "text",
        typeSchema:
          enumType !== undefined && name === "status" ? "public" : "pg_catalog",
        isEnum: enumType !== undefined && name === "status",
        isArray: false,
      })),
      checks,
      foreignKeys: [],
      triggers: [],
      policies: [],
      indexes: [],
      grants: [],
      primaryKey: [],
      uniques: [],
    });

    if (enumType !== undefined) {
      catalog.enums = [
        ...catalog.enums,
        {
          schema: "public",
          name: enumType,
          values: ["pending", "sent", "failed", "skipped"],
        },
      ];
    }
  };

  const check = (
    name: string,
    definition: string,
  ): { readonly name: string; readonly definition: string } => ({
    name,
    definition,
  });

  const columns = [
    "id",
    "recipient_id",
    "channel",
    "status",
    "attempted_at",
    "created_at",
  ];

  const config = {
    blocks: {
      notifications: {
        tables: { deliveries: "public.notification_deliveries" },
      },
    },
  };

  const narrow = snapshot((tables, catalog) => {
    appTable(tables, catalog, columns, [
      check(
        "notification_deliveries_status_check",
        "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'failed'::text, 'skipped'::text])))",
      ),
    ]);
  });

  const wide = snapshot((tables, catalog) => {
    appTable(tables, catalog, columns, [
      check(
        "notification_deliveries_status_check",
        "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'failed'::text, 'skipped'::text, 'held'::text, 'digested'::text])))",
      ),
    ]);
  });

  it("reports a check that rejects held and digested", async () => {
    expect(await run("BS361", context(narrow, {}, config))).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "public.notification_deliveries.status",
        message: expect.stringContaining('"held", "digested"'),
      }),
    ]);

    const [finding] = await run("BS361", context(narrow, {}, config));

    expect(finding?.message).toContain("notification_deliveries_status_check");
  });

  it("passes a check that accepts every value the block writes", async () => {
    expect(await run("BS361", context(wide, {}, config))).toEqual([]);
  });

  it("reports a not valid check that rejects held and digested", async () => {
    const notValid = snapshot((tables, catalog) => {
      appTable(tables, catalog, columns, [
        check(
          "notification_deliveries_status_check",
          "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'failed'::text, 'skipped'::text]))) NOT VALID",
        ),
      ]);
    });

    expect(await run("BS361", context(notValid, {}, config))).toEqual([
      expect.objectContaining({
        target: "public.notification_deliveries.status",
        message: expect.stringContaining('"held", "digested"'),
      }),
    ]);
  });

  it("notes a block it cannot render instead of passing silently", async () => {
    const build = vi
      .spyOn(SQL_MODULES["notifications"]!, "build")
      .mockImplementation(() => {
        throw new Error("render failed");
      });

    try {
      expect(await run("BS361", context(narrow, {}, config))).toEqual([
        expect.objectContaining({
          severity: "info",
          target: "blocks.notifications",
          message: expect.stringContaining("render failed"),
        }),
      ]);
    } finally {
      build.mockRestore();
    }
  });

  it("reports an enum that lacks the values the block writes", async () => {
    const enumSnapshot = snapshot((tables, catalog) => {
      appTable(tables, catalog, columns, [], "notification_delivery_status");
    });

    expect(await run("BS361", context(enumSnapshot, {}, config))).toEqual([
      expect.objectContaining({
        target: "public.notification_deliveries.status",
        message: expect.stringContaining(
          "the enum public.notification_delivery_status",
        ),
      }),
    ]);
  });

  it("passes a column without a check", async () => {
    const unchecked = snapshot((tables, catalog) => {
      appTable(tables, catalog, columns, []);
    });

    expect(await run("BS361", context(unchecked, {}, config))).toEqual([]);
  });

  it("does not report a value the config stops the block from writing", async () => {
    const withDecisions = snapshot((tables, catalog) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      tables.push({
        ...notes,
        id: 0,
        name: "approval_decisions",
        columns: [
          "id",
          "request_id",
          "organization_id",
          "step",
          "decided_by",
          "decision",
          "delegate_to",
          "comment",
          "created_at",
        ].map((name) => ({
          ...column,
          name,
          udt: name === "decision" ? "approval_decision_outcome" : "text",
          format: name === "decision" ? "approval_decision_outcome" : "text",
          typeSchema: name === "decision" ? "public" : "pg_catalog",
          isEnum: name === "decision",
          isArray: false,
        })),
        checks: [],
        foreignKeys: [],
        triggers: [],
        policies: [],
        indexes: [],
        grants: [],
        primaryKey: [],
        uniques: [],
      });

      catalog.enums = [
        ...catalog.enums,
        {
          schema: "public",
          name: "approval_decision_outcome",
          values: ["approved", "rejected"],
        },
      ];
    });

    const decisions = {
      tables: { decisions: "public.approval_decisions" },
      columns: {
        decisions: {
          approver: "decided_by",
          delegateTo: null,
          request: "request_id",
          tenant: "organization_id",
        },
      },
    };

    expect(
      await run(
        "BS361",
        context(withDecisions, {}, { blocks: { approvals: decisions } }),
      ),
    ).toEqual([]);

    expect(
      await run(
        "BS361",
        context(
          withDecisions,
          {},
          {
            blocks: {
              approvals: {
                ...decisions,
                columns: {
                  decisions: {
                    ...decisions.columns.decisions,
                    delegateTo: "delegate_to",
                  },
                },
              },
            },
          },
        ),
      ),
    ).toEqual([
      expect.objectContaining({
        target: "public.approval_decisions.decision",
        message: expect.stringContaining('"delegated"'),
      }),
    ]);
  });

  it("does not report a value the block never writes", async () => {
    const withProducts = snapshot((tables, catalog) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      tables.push({
        ...notes,
        id: 0,
        name: "products",
        columns: [
          "id",
          "organization_id",
          "slug",
          "title",
          "description",
          "kind",
          "status",
          "created_at",
          "updated_at",
        ].map((name) => ({
          ...column,
          name,
          udt: name === "kind" ? "product_type" : "text",
          format: name === "kind" ? "product_type" : "text",
          typeSchema: name === "kind" ? "public" : "pg_catalog",
          isEnum: name === "kind",
          isArray: false,
        })),
        checks: [],
        foreignKeys: [],
        triggers: [],
        policies: [],
        indexes: [],
        grants: [],
        primaryKey: [],
        uniques: [],
      });

      catalog.enums = [
        ...catalog.enums,
        {
          schema: "public",
          name: "product_type",
          values: ["physical", "digital"],
        },
      ];
    });

    const catalog = {
      blocks: {
        catalog: {
          tables: { products: "public.products" },
          columns: { products: { kind: "kind" } },
        },
      },
    };

    expect(await run("BS361", context(withProducts, {}, catalog))).toEqual([]);
  });

  it("maps a label through blocks.<name>.values before it compares", async () => {
    const attachmentColumns = [
      "id",
      "organization_id",
      "subject_type",
      "subject_id",
      "bucket",
      "object_path",
      "name",
      "mime_type",
      "size",
      "status",
      "uploaded_by",
      "created_at",
      "uploaded_at",
      "version",
    ];

    const withAttachments = (statusCheck: string) =>
      snapshot((tables) => {
        const notes = table(tables, "notes");
        const column = notes.columns[0]!;

        tables.push({
          ...notes,
          id: 0,
          name: "attachments",
          columns: attachmentColumns.map((name) => ({
            ...column,
            name,
            udt: "text",
            format: "text",
            typeSchema: "pg_catalog",
            isEnum: false,
            isArray: false,
          })),
          checks: [
            { name: "attachments_status_check", definition: statusCheck },
          ],
          foreignKeys: [],
          triggers: [],
          policies: [],
          indexes: [],
          grants: [],
          primaryKey: [],
          uniques: [],
        });
      });

    const attachments = {
      blocks: {
        attachments: {
          tables: { attachments: "public.attachments" },
          values: { attachments: { status: { infected: "quarantined" } } },
        },
      },
    };

    expect(
      await run(
        "BS361",
        context(
          withAttachments(
            "CHECK ((status = ANY (ARRAY['pending'::text, 'clean'::text, 'failed'::text])))",
          ),
          {},
          attachments,
        ),
      ),
    ).toEqual([
      expect.objectContaining({
        target: "public.attachments.status",
        message: expect.stringContaining('"quarantined"'),
      }),
    ]);

    expect(
      await run(
        "BS361",
        context(
          withAttachments(
            "CHECK ((status = ANY (ARRAY['pending'::text, 'clean'::text, 'quarantined'::text, 'failed'::text])))",
          ),
          {},
          attachments,
        ),
      ),
    ).toEqual([]);
  });

  it("maps a label through blocks.<name>.options.statuses before it compares", async () => {
    const withDeliveries = (statusCheck: string) =>
      snapshot((tables) => {
        const notes = table(tables, "notes");
        const column = notes.columns[0]!;

        tables.push({
          ...notes,
          id: 0,
          name: "notification_deliveries",
          columns: columns.map((name) => ({
            ...column,
            name,
            udt: "text",
            format: "text",
            typeSchema: "pg_catalog",
            isEnum: false,
            isArray: false,
          })),
          checks: [
            {
              name: "notification_deliveries_status_check",
              definition: statusCheck,
            },
          ],
          foreignKeys: [],
          triggers: [],
          policies: [],
          indexes: [],
          grants: [],
          primaryKey: [],
          uniques: [],
        });
      });

    const webhooks = {
      blocks: {
        webhooks: {
          tables: { deliveries: "public.notification_deliveries" },
          options: {
            statuses: {
              delivering: "processing",
              succeeded: "completed",
              retrying: "failed",
              dead: "dead_lettered",
            },
          },
        },
      },
    };

    expect(
      await run(
        "BS361",
        context(
          withDeliveries(
            "CHECK ((status = ANY (ARRAY['pending'::text, 'delivering'::text, 'succeeded'::text, 'retrying'::text, 'dead'::text, 'canceled'::text])))",
          ),
          {},
          webhooks,
        ),
      ),
    ).toEqual([
      expect.objectContaining({
        target: "public.notification_deliveries.status",
        message: expect.stringContaining(
          '"processing", "completed", "failed", "dead_lettered"',
        ),
      }),
    ]);

    expect(
      await run(
        "BS361",
        context(
          withDeliveries(
            "CHECK ((status = ANY (ARRAY['pending'::text, 'processing'::text, 'completed'::text, 'failed'::text, 'dead_lettered'::text, 'canceled'::text])))",
          ),
          {},
          webhooks,
        ),
      ),
    ).toEqual([]);
  });

  it("skips an array column", async () => {
    const array = snapshot((tables) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      tables.push({
        ...notes,
        id: 0,
        name: "notification_deliveries",
        columns: columns.map((name) => ({
          ...column,
          name,
          udt: name === "status" ? "_text" : "text",
          format: name === "status" ? "_text" : "text",
          typeSchema: "pg_catalog",
          isEnum: false,
          isArray: name === "status",
        })),
        checks: [
          check(
            "notification_deliveries_status_check",
            "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text])))",
          ),
        ],
        foreignKeys: [],
        triggers: [],
        policies: [],
        indexes: [],
        grants: [],
        primaryKey: [],
        uniques: [],
      });
    });

    expect(await run("BS361", context(array, {}, config))).toEqual([]);
  });

  it("skips an enum the catalog does not describe", async () => {
    const missing = snapshot((tables) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      tables.push({
        ...notes,
        id: 0,
        name: "notification_deliveries",
        columns: columns.map((name) => ({
          ...column,
          name,
          udt: name === "status" ? "notification_delivery_status" : "text",
          format: name === "status" ? "notification_delivery_status" : "text",
          typeSchema: name === "status" ? "public" : "pg_catalog",
          isEnum: name === "status",
          isArray: false,
        })),
        checks: [],
        foreignKeys: [],
        triggers: [],
        policies: [],
        indexes: [],
        grants: [],
        primaryKey: [],
        uniques: [],
      });
    });

    expect(await run("BS361", context(missing, {}, config))).toEqual([]);
  });

  it("skips a column that is not text", async () => {
    const numeric = snapshot((tables) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      tables.push({
        ...notes,
        id: 0,
        name: "notification_deliveries",
        columns: columns.map((name) => ({
          ...column,
          name,
          udt: name === "status" ? "int4" : "text",
          format: name === "status" ? "int4" : "text",
          typeSchema: "pg_catalog",
          isEnum: false,
          isArray: false,
        })),
        checks: [],
        foreignKeys: [],
        triggers: [],
        policies: [],
        indexes: [],
        grants: [],
        primaryKey: [],
        uniques: [],
      });
    });

    expect(await run("BS361", context(numeric, {}, config))).toEqual([]);
  });

  it("ignores checks that parse to no column and checks on other columns", async () => {
    const mixed = snapshot((tables, catalog) => {
      appTable(tables, catalog, columns, [
        check(
          "notification_deliveries_status_check",
          "CHECK ((length(status) > 0))",
        ),
        check(
          "notification_deliveries_channel_check",
          "CHECK ((channel = ANY (ARRAY['email'::text])))",
        ),
        check(
          "notification_deliveries_status_check2",
          "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'failed'::text, 'skipped'::text, 'held'::text, 'digested'::text])))",
        ),
      ]);
    });

    expect(await run("BS361", context(mixed, {}, config))).toEqual([]);
  });

  it("intersects several checks on one column and names the first", async () => {
    const two = snapshot((tables, catalog) => {
      appTable(tables, catalog, columns, [
        check(
          "notification_deliveries_status_check",
          "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'held'::text, 'digested'::text])))",
        ),
        check(
          "notification_deliveries_status_check2",
          "CHECK ((status = ANY (ARRAY['pending'::text, 'sent'::text, 'failed'::text])))",
        ),
      ]);
    });

    expect(await run("BS361", context(two, {}, config))).toEqual([
      expect.objectContaining({
        target: "public.notification_deliveries.status",
        message: expect.stringContaining(
          "notification_deliveries_status_check",
        ),
      }),
    ]);
  });

  it("skips an adopted table the catalog does not have", async () => {
    const missing = {
      blocks: {
        notifications: { tables: { deliveries: "public.missing_deliveries" } },
      },
    };

    expect(await run("BS361", context(base, {}, missing))).toEqual([]);
  });

  it("skips a logical column the app table does not have", async () => {
    const withoutStatus = snapshot((tables, catalog) => {
      appTable(
        tables,
        catalog,
        columns.filter((name) => name !== "status"),
        [
          check(
            "notification_deliveries_status_check",
            "CHECK ((status = ANY (ARRAY['pending'::text])))",
          ),
        ],
      );
    });

    expect(await run("BS361", context(withoutStatus, {}, config))).toEqual([]);
  });
});

describe("app webhook endpoints without a format (BS344)", () => {
  const withEndpoints = (columns: readonly string[]) =>
    snapshot((tables) => {
      const notes = table(tables, "notes");
      const column = notes.columns[0]!;

      tables.push({
        ...notes,
        name: "hook_endpoints",
        columns: columns.map((name) => ({ ...column, name })),
        foreignKeys: [],
        triggers: [],
      });
    });

  const overApp = (extra: Record<string, unknown> = {}) => ({
    blocks: {
      webhooks: { tables: { endpoints: "public.hook_endpoints" }, ...extra },
    },
  });

  it("reports the app's endpoints table with no format column and no defaultFormat", async () => {
    expect(
      await run("BS344", context(withEndpoints(["id", "url"]), {}, overApp())),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "blocks.webhooks.options.defaultFormat",
        message: expect.stringContaining(
          "public.hook_endpoints has no format column",
        ),
      }),
    ]);
    expect(
      await run(
        "BS344",
        context(withEndpoints(["id", "url", "format"]), {}, overApp()),
      ),
    ).toEqual([
      expect.objectContaining({
        message: expect.stringContaining(
          "has a format column the config doesn't map",
        ),
      }),
    ]);
  });

  it("passes an explicit defaultFormat, a mapped column and the block's own table", async () => {
    const snap = withEndpoints(["id", "url", "format"]);

    expect(
      await run(
        "BS344",
        context(snap, {}, overApp({ options: { defaultFormat: "standard" } })),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS344",
        context(
          snap,
          {},
          overApp({ columns: { endpoints: { format: "format" } } }),
        ),
      ),
    ).toEqual([]);
    expect(
      await run("BS344", context(snap, {}, { blocks: { webhooks: {} } })),
    ).toEqual([]);
  });
});

describe("subject registry (BS331, BS332)", () => {
  it("reports a missing table and each missing column", async () => {
    const findings = await run(
      "BS331",
      context(
        base,
        {},
        {
          recordTypes: {
            note: { table: "notes", title: "headline", url: "/n/{slug}" },
            ghost: { table: "public.ghosts" },
            other: { table: "elsewhere.things" },
          },
        },
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "public.notes.headline",
      "public.notes.slug",
      "public.ghosts",
    ]);
    expect(findings[0]).toEqual(
      expect.objectContaining({
        severity: "error",
        message: expect.stringContaining("subjects.note.title"),
      }),
    );
  });

  it("passes a complete entry", async () => {
    expect(
      await run(
        "BS331",
        context(
          base,
          {},
          {
            recordTypes: {
              note: { table: "notes", title: "body", url: "/n/{id}" },
            },
          },
        ),
      ),
    ).toEqual([]);
  });

  it("warns about a subject table without RLS", async () => {
    const config = { recordTypes: { note: { table: "notes" } } };

    expect(await run("BS332", context(base, {}, config))).toEqual([]);

    const open = snapshot((tables) => {
      table(tables, "notes").rls = false;
    });

    expect(await run("BS332", context(open, {}, config))).toEqual([
      expect.objectContaining({ severity: "warning", target: "public.notes" }),
    ]);
  });
});

describe("attachments subject on block-wide keys (BS345)", () => {
  const withPolicies = (select: string, insert: string) =>
    snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.rls = true;
      notes.policies = [
        {
          name: "notes_select",
          command: "select",
          roles: ["authenticated"],
          permissive: true,
          using: select,
          check: null,
        },
        {
          name: "notes_insert",
          command: "insert",
          roles: ["authenticated"],
          permissive: true,
          using: null,
          check: insert,
        },
      ];
    });

  const tenantOnly =
    "(organization_id = ( SELECT better_supabase.current_tenant_id() AS current_tenant_id))";

  const strict =
    "(better_supabase.can('tenant'::text, organization_id, 'notes.read'::text) AND (owner_id = ( SELECT auth.uid() AS uid)))";

  const config = (
    subjects: Readonly<Record<string, Readonly<Record<string, unknown>>>>,
    registry: Readonly<Record<string, { table: string }>> = {},
  ): BetterSupabaseConfig => ({
    recordTypes: registry,
    blocks: { attachments: { on: subjects } },
  });

  it("reports a subject whose table checks more than tenant membership for writes", async () => {
    const findings = await run(
      "BS345",
      context(
        withPolicies(tenantOnly, strict),
        {},
        config({ note: { table: "notes" } }),
      ),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "public.notes",
        message: expect.stringContaining("subjects.note.permissions.upload"),
      }),
    ]);
  });

  it("skips a record-shares grant, which only widens who may write", async () => {
    const shareGrant =
      "((id = ANY (ARRAY( SELECT better_supabase.try_column_type(r.r, NULL::uuid) AS try_column_type FROM better_supabase.shared_record_ids('note'::text, 'write'::text) r(r)))) AND ( SELECT better_supabase.actor_may_write() AS actor_may_write))";

    expect(
      await run(
        "BS345",
        context(
          withPolicies(tenantOnly, shareGrant),
          {},
          config({ note: { table: "notes" } }),
        ),
      ),
    ).toEqual([]);
  });

  it("passes a subject whose uploads follow the table's own update policies", async () => {
    expect(
      await run(
        "BS345",
        context(
          withPolicies(tenantOnly, strict),
          {},
          config({ note: { table: "notes", upload: "subject" } }),
        ),
      ),
    ).toEqual([]);
  });

  it("leaves reads to the block's policy, which checks the subject row", async () => {
    expect(
      await run(
        "BS345",
        context(
          withPolicies(strict, tenantOnly),
          {},
          config({ note: { table: "notes" } }),
        ),
      ),
    ).toEqual([]);
  });

  it("passes tenant-only policies, the block's own key and a soft-delete filter", async () => {
    const blockKey =
      "((organization_id IN ( SELECT better_supabase.tenant_ids_with('attachments.read'::text) AS tenant_ids_with)) AND (deleted_at IS NULL))";

    expect(
      await run(
        "BS345",
        context(
          withPolicies(blockKey, tenantOnly),
          {},
          config({ note: { table: "notes" } }),
        ),
      ),
    ).toEqual([]);
  });

  it.each([
    "(organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids)))",
    "(organization_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('attachments.upload'::text) AS tenant_ids_with)))",
  ])("passes the array form of a tenant-only policy: %s", async (arrayForm) => {
    expect(
      await run(
        "BS345",
        context(
          withPolicies(arrayForm, arrayForm),
          {},
          config({ note: { table: "notes" } }),
        ),
      ),
    ).toEqual([]);
  });

  it("passes a write policy that adds the support-session actor guard", async () => {
    const guarded = `(${tenantOnly} AND ( SELECT better_supabase.actor_may_write() AS actor_may_write))`;

    expect(
      await run(
        "BS345",
        context(
          withPolicies(tenantOnly, guarded),
          {},
          config({ note: { table: "notes" } }),
        ),
      ),
    ).toEqual([]);
  });

  it("reads subjects listed by name from the registry and skips unknown tables", async () => {
    const findings = await run(
      "BS345",
      context(
        withPolicies(tenantOnly, strict),
        {},
        {
          recordTypes: {
            note: { table: "public.notes" },
            ghost: { table: "missing" },
          },
          blocks: { attachments: { on: ["note", "ghost"] } },
        },
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual(["public.notes"]);

    const forAll = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.rls = true;
      notes.policies = [
        {
          name: "notes_all",
          command: "all",
          roles: ["authenticated"],
          permissive: true,
          using: tenantOnly,
          check: null,
        },
      ];
    });

    for (const subjects of [{ note: { table: "notes" }, bad: 1 }, "notes"]) {
      expect(
        await run(
          "BS345",
          context(
            forAll,
            {},
            {
              recordTypes: { note: { table: "notes" } },
              // SAFETY: malformed on values, which the rule skips.
              blocks: { attachments: { on: subjects as never } },
            },
          ),
        ),
      ).toEqual([]);
    }
  });

  it("passes provider membership helpers, a wider or branch and a table no client inserts into", async () => {
    const provider =
      "(organization_id IN ( SELECT large_app.authz_organization_member_ids() AS authz_organization_member_ids))";

    const wider = `(${provider} OR (id IN ( SELECT pm.note_id FROM project_members pm WHERE (pm.user_id = ( SELECT auth.uid() AS uid)))))`;

    const readOnly = snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.rls = true;
      notes.policies = [
        {
          name: "notes_select",
          command: "select",
          roles: ["authenticated"],
          permissive: true,
          using: wider,
          check: null,
        },
      ];
    });

    for (const snap of [withPolicies(provider, provider), readOnly]) {
      expect(
        await run(
          "BS345",
          context(snap, {}, config({ note: { table: "notes" } })),
        ),
      ).toEqual([]);
    }
  });

  it("passes a subject with its own keys, from the block or the registry", async () => {
    const snap = withPolicies(tenantOnly, strict);

    expect(
      await run(
        "BS345",
        context(
          snap,
          {},
          config({
            note: { table: "notes", permissions: { upload: "notes.edit" } },
          }),
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS345",
        context(
          snap,
          {},
          {
            recordTypes: {
              note: { table: "notes", permissions: { upload: "notes.edit" } },
            },
            blocks: { attachments: {} },
          },
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS345",
        context(
          snap,
          {},
          {
            recordTypes: { note: { table: "notes" } },
            blocks: { attachments: {} },
          },
        ),
      ),
    ).toEqual([
      expect.objectContaining({
        message: expect.stringContaining("subjects.note.permissions.upload"),
      }),
    ]);
  });
});

describe("block on names an unknown record type (BS346)", () => {
  it("reports list entries and keys that config.recordTypes lacks", async () => {
    const findings = await run(
      "BS346",
      context(
        base,
        {},
        {
          recordTypes: { deal: { table: "deals" } },
          blocks: {
            tags: { on: ["deal", "ghost"] },
            attachments: { on: { memo: {} } },
          },
        },
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "blocks.tags.on.ghost",
      "blocks.attachments.on.memo",
    ]);
  });

  it("suggests the codemod when the name differs only by - and _", async () => {
    const findings = await run(
      "BS346",
      context(
        base,
        {},
        {
          recordTypes: { time_entry: { table: "time_entries" } },
          blocks: { tags: { on: ["time-entry"] } },
        },
      ),
    );

    expect(findings[0]?.message).toContain(
      'Did you mean "time_entry"? Write that name in on',
    );
  });

  it("passes an inline on entry that carries its own table", async () => {
    expect(
      await run(
        "BS346",
        context(
          base,
          {},
          {
            blocks: {
              notifications: { on: { invoice: { table: "public.invoices" } } },
            },
          },
        ),
      ),
    ).toEqual([]);
  });

  it("passes the subjects an installed block contributes to share-links", async () => {
    const findings = await run(
      "BS346",
      context(
        base,
        {},
        {
          blocks: {
            calendar: {},
            teams: {},
            leave: { options: { feed: { teams: true } } },
            "share-links": {
              on: ["calendar", "leave_feed", "leave_team_feed", "ghost"],
            },
          },
        },
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "blocks.share-links.on.ghost",
    ]);
  });

  describe("over a calendar that maps its rules table in schema tags", () => {
    const blocks: BetterSupabaseConfig["blocks"] = {
      calendar: { options: { ruleDialect: { weekdays: "lower" } } },
      "share-links": { on: ["calendar", "ghost"] },
    };

    const project = async (tagged: boolean): Promise<DoctorContext> => {
      const root = await mkdtemp(join(tmpdir(), "better-supabase-bs346-"));

      await mkdir(join(root, "supabase/schemas"), { recursive: true });
      await writeFile(
        join(root, "supabase/schemas/app.sql"),
        tagged
          ? `create table public.event_rules (
  event_id uuid primary key,
  tenant_id uuid not null,
  frequency text not null,
  weekdays text[]
);
comment on table public.event_rules is '@bsb block-table=calendar.rules';
`
          : "",
      );

      return { ...context(base), config: resolveConfig({ blocks }, root) };
    };

    it("reads the block's types with the tags, as gen does", async () => {
      const findings = await run("BS346", await project(true));

      expect(findings.map((finding) => finding.target)).toEqual([
        "blocks.share-links.on.ghost",
      ]);
    });

    it("reports a render that fails instead of passing over it", async () => {
      const findings = await run("BS346", await project(false));

      expect(findings.map((finding) => finding.target)).toEqual([
        "blocks.share-links.on",
      ]);
      expect(findings[0]?.message).toContain("could not render the block");
      expect(findings[0]?.message).toContain("ruleDialect");
    });
  });

  it("passes registered types and an unset on", async () => {
    expect(
      await run(
        "BS346",
        context(
          base,
          {},
          {
            recordTypes: { deal: { table: "deals" } },
            blocks: { tags: { on: ["deal"] }, comments: {} },
          },
        ),
      ),
    ).toEqual([]);
  });

  it("passes a hyphenated type config.recordTypes registers", async () => {
    expect(
      await run(
        "BS346",
        context(
          base,
          {},
          {
            recordTypes: { "purchase-order": { table: "purchase_orders" } },
            blocks: {
              notifications: { on: { "purchase-order": {} } },
              attachments: { on: ["purchase-order"] },
            },
          },
        ),
      ),
    ).toEqual([]);
  });
});

describe("block policy widens an app table's access (BS347)", () => {
  const tenantRead =
    "(tenant_id IN ( SELECT better_supabase.tenant_ids_with('teams.read'::text) AS tenant_ids_with))";

  const policy = (
    name: string,
    command: "all" | "select" | "insert",
    using: string | null,
    roles: readonly string[] = ["authenticated"],
  ) => ({
    name,
    command,
    roles: [...roles],
    permissive: true,
    using,
    check: command === "insert" ? using : null,
  });

  const withPolicies = (...policies: ReturnType<typeof policy>[]) =>
    snapshot((tables) => {
      const notes = table(tables, "notes");
      notes.rls = true;
      notes.policies = [
        ...policies,
        {
          name: "bsb_tenant_scope",
          command: "all",
          roles: ["public"],
          permissive: false,
          using: tenantRead,
          check: null,
        },
      ];
    });

  const config: BetterSupabaseConfig = {
    blocks: { teams: { tables: { teams: "public.notes" } } },
  };

  it("reports a block policy whose condition no app policy repeats", async () => {
    const findings = await run(
      "BS347",
      context(
        withPolicies(
          policy("notes_owner", "select", "(owner_id = auth.uid())"),
          policy("bsb_notes_select", "select", tenantRead),
        ),
        {},
        config,
      ),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "public.notes.bsb_notes_select",
        message: expect.stringContaining("no policy of the app's for select"),
      }),
    ]);
  });

  it("leaves a command the app has no policy for to the block", async () => {
    const findings = await run(
      "BS347",
      context(
        withPolicies(
          policy("notes_read", "select", tenantRead),
          policy("bsb_notes_insert", "insert", tenantRead),
          policy("bsb_notes_select_all", "all", tenantRead),
        ),
        {},
        config,
      ),
    );

    expect(findings).toEqual([]);
  });

  it("still reports a wider block policy for a command the app also grants", async () => {
    const findings = await run(
      "BS347",
      context(
        withPolicies(
          policy("notes_owner", "insert", "(owner_id = auth.uid())"),
          policy("bsb_notes_insert", "insert", tenantRead),
        ),
        {},
        config,
      ),
    );

    expect(findings.map((finding) => finding.message)).toEqual([
      expect.stringContaining("no policy of the app's for insert"),
    ]);
  });

  it("passes a block condition that adds an and operand to the app's", async () => {
    const mayWrite =
      "( SELECT large_app.authz_actor_may_write() AS authz_actor_may_write)";

    const run347 = (block: string) =>
      run(
        "BS347",
        context(
          withPolicies(
            policy("notes_insert", "insert", tenantRead),
            policy("bsb_notes_insert", "insert", block),
          ),
          {},
          config,
        ),
      );

    expect(await run347(`(${tenantRead} AND ${mayWrite})`)).toEqual([]);
    expect(await run347(`(${tenantRead} OR ${mayWrite})`)).toHaveLength(1);
    expect(
      await run347(`((${tenantRead} AND ${mayWrite}) OR true)`),
    ).toHaveLength(1);
  });

  it("passes the same condition, an unconditional app policy and app-only tables", async () => {
    for (const app of [
      policy("notes_read", "select", tenantRead),
      policy("notes_all", "all", "true", ["public"]),
    ]) {
      expect(
        await run(
          "BS347",
          context(
            withPolicies(app, policy("bsb_notes_select", "select", tenantRead)),
            {},
            config,
          ),
        ),
      ).toEqual([]);
    }

    expect(
      await run(
        "BS347",
        context(
          withPolicies(policy("bsb_notes_select", "select", tenantRead)),
          {},
          {},
        ),
      ),
    ).toEqual([]);
  });

  it("counts the roles: an app policy for fewer roles doesn't cover the block's", async () => {
    const findings = await run(
      "BS347",
      context(
        withPolicies(
          policy("notes_read", "select", tenantRead, ["service_role"]),
          policy("bsb_notes_select", "select", tenantRead),
        ),
        {},
        config,
      ),
    );

    expect(findings).toHaveLength(1);
  });

  it("leaves an app table with only block policies out of BS107", async () => {
    const onNotes = (findings: readonly { target?: string }[]) =>
      findings.filter((finding) => finding.target === "public.notes");

    const blockOnly = withPolicies(
      policy("bsb_notes_select", "select", tenantRead),
    );

    expect(onNotes(await run("BS107", context(blockOnly, {}, config)))).toEqual(
      [],
    );
    expect(
      onNotes(await run("BS107", context(blockOnly, {}, {}))),
    ).toHaveLength(1);

    const withApp = withPolicies(
      policy("notes_read", "select", tenantRead),
      policy("bsb_notes_insert", "insert", tenantRead),
    );

    expect(
      onNotes(await run("BS107", context(withApp, {}, config))).map(
        (finding) => (finding as { message: string }).message,
      ),
    ).toEqual([expect.stringContaining("has no update, delete policy")]);
  });

  it("leaves the tables of a block with ownTablePolicies app alone", async () => {
    const configs: BetterSupabaseConfig[] = [
      {
        blocks: {
          teams: { tables: { teams: "public.notes" }, ownTablePolicies: "app" },
        },
      },
      { ...config, database: { sql: { ownTablePolicies: "app" } } },
    ];

    for (const app of configs) {
      const findings = await run(
        "BS347",
        context(
          withPolicies(
            policy("notes_owner", "select", "(owner_id = auth.uid())"),
            policy("bsb_notes_select", "select", tenantRead),
          ),
          {},
          app,
        ),
      );

      expect(findings).toEqual([]);
    }
  });

  it("leaves one app policy next to the block's to BS347, not BS207", async () => {
    for (const app of [
      policy("notes_owner", "select", "(owner_id = auth.uid())"),
      policy("notes_read", "select", tenantRead),
    ]) {
      const findings = await runRules(
        context(
          withPolicies(app, policy("bsb_notes_select", "select", tenantRead)),
          {},
          config,
        ),
        RULES.filter((rule) => ["BS207", "BS347"].includes(rule.code)),
      );

      expect(
        findings
          .filter((finding) => finding.target?.startsWith("public.notes"))
          .map((finding) => finding.code),
      ).toEqual(app.name === "notes_owner" ? ["BS347"] : []);
    }
  });

  it("still reports BS207 for two app policies or a table no block runs over", async () => {
    const onNotes = (findings: readonly { target?: string }[]) =>
      findings.filter((finding) => finding.target === "public.notes");

    const policies = [
      policy("notes_owner", "select", "(owner_id = auth.uid())"),
      policy("notes_read", "select", tenantRead),
      policy("bsb_notes_select", "select", tenantRead),
    ];

    expect(
      onNotes(
        await run("BS207", context(withPolicies(...policies), {}, config)),
      ),
    ).toHaveLength(1);

    expect(
      onNotes(
        await run(
          "BS207",
          context(withPolicies(policies[0]!, policies[2]!), {}, {}),
        ),
      ),
    ).toHaveLength(1);
  });
});

describe("app table keeps its own updated_at trigger (BS348)", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-bs348-"));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const appOrgs = (trigger: string) => `create table public.orgs (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
${trigger}`;

  const rooted = (): DoctorContext => ({
    ...context(),
    config: resolveConfig(
      {
        blocks: { organizations: { tables: { organizations: "public.orgs" } } },
      },
      root,
    ),
  });

  it("reports the app's trigger the block keeps", async () => {
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(
      join(root, "supabase/migrations/20260101000000_app.sql"),
      appOrgs(
        "create trigger orgs_touch before update on public.orgs for each row execute function extensions.moddatetime(updated_at);",
      ),
    );

    expect(await run("BS348", rooted())).toEqual([
      expect.objectContaining({
        severity: "info",
        target: "public.orgs",
        message: expect.stringContaining("its own trigger orgs_touch"),
      }),
    ]);
  });

  it("passes an app table without such a trigger", async () => {
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(
      join(root, "supabase/migrations/20260101000000_app.sql"),
      appOrgs(""),
    );

    expect(await run("BS348", rooted())).toEqual([]);
  });
});

describe("app table governs its policies but lacks one (BS350)", () => {
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-bs350-"));
    await mkdir(join(root, "supabase/migrations"), { recursive: true });
    await writeFile(
      join(root, "supabase/migrations/20260101000000_app.sql"),
      `create table public.orgs (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);`,
    );
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const withOrgs = (rls: boolean, commands: readonly string[]) =>
    snapshot((tables) => {
      const orgs = structuredClone(table(tables, "notes"));
      orgs.id = 9_000_101;
      orgs.name = "orgs";
      orgs.rls = rls;
      orgs.policies = commands.map((command) => ({
        name: `orgs_${command}`,
        command: command as "select",
        roles: ["authenticated"],
        permissive: true,
        using: "true",
        check: null,
      }));
      tables.push(orgs);
    });

  const rooted = (
    snap: Snapshot,
    ownTablePolicies: "app" | "block",
  ): DoctorContext => ({
    ...context(snap),
    config: resolveConfig(
      {
        blocks: {
          organizations: {
            tables: { organizations: "public.orgs" },
            ownTablePolicies,
          },
        },
      },
      root,
    ),
  });

  it("reports a command the app has no policy for, with RLS on or off", async () => {
    expect(await run("BS350", rooted(withOrgs(true, []), "app"))).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "public.orgs",
        message: expect.stringContaining("no permissive policy for select"),
      }),
    ]);
    expect(await run("BS350", rooted(withOrgs(false, []), "app"))).toEqual([
      expect.objectContaining({
        severity: "warning",
        message: expect.stringContaining(
          "row level security off, which the block's file turns on",
        ),
      }),
    ]);
  });

  it("passes the app's own policy and ownTablePolicies block", async () => {
    expect(await run("BS350", rooted(withOrgs(true, ["all"]), "app"))).toEqual(
      [],
    );
    expect(await run("BS350", rooted(withOrgs(true, []), "block"))).toEqual([]);
  });
});

describe("partition without RLS (BS343)", () => {
  const withPartition = (rls: boolean) =>
    snapshot((tables) => {
      const parent = table(tables, "notes");
      parent.rls = true;
      tables.push({
        ...structuredClone(parent),
        id: 9_000_001,
        name: "notes_default",
        rls,
        partitionOf: "public.notes",
        policies: [],
      });
    });

  it("reports a partition whose parent has RLS and it doesn't", async () => {
    expect(await run("BS343", context(withPartition(false)))).toEqual([
      expect.objectContaining({
        severity: "error",
        target: "public.notes_default",
      }),
    ]);
  });

  it("passes a partition with RLS and tables that aren't partitions", async () => {
    expect(await run("BS343", context(withPartition(true)))).toEqual([]);
    expect(await run("BS343", context(base))).toEqual([]);
  });
});

describe("unpartitioned audit log (BS335)", () => {
  const withLog = (primaryKey: string[]) =>
    snapshot((tables) => {
      const log = tables.find(
        (entry) =>
          entry.schema === "better_supabase" && entry.name === "audit_events",
      );

      if (log) {
        log.primaryKey = primaryKey;
      }
    });

  const partitioned = { blocks: { audit: { options: { partitioned: true } } } };

  it("reports a log whose key is id alone", async () => {
    expect(
      await run("BS335", context(withLog(["id"]), {}, partitioned)),
    ).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "better_supabase.audit_events",
      }),
    ]);
  });

  it("passes a partitioned log, the option off and a missing table", async () => {
    expect(
      await run(
        "BS335",
        context(withLog(["id", "occurred_at"]), {}, partitioned),
      ),
    ).toEqual([]);
    expect(
      await run("BS335", context(withLog(["id"]), {}, { blocks: ["audit"] })),
    ).toEqual([]);

    const missing = snapshot((tables) => {
      tables.splice(
        tables.findIndex((entry) => entry.name === "audit_events"),
        1,
      );
    });

    expect(await run("BS335", context(missing, {}, partitioned))).toEqual([]);
    expect(await run("BS335", context(withLog(["id"])))).toEqual([]);
  });
});

describe("unpartitioned block tables (BS335)", () => {
  const NAMES = [
    "outbox_events",
    "usage_history",
    "webhook_deliveries",
    "notification_delivery_events",
  ];

  const withTables = (primaryKey: string[]) =>
    snapshot((tables) => {
      const log = tables.find(
        (entry) =>
          entry.schema === "better_supabase" && entry.name === "audit_events",
      )!;

      for (const name of NAMES) {
        const existing = tables.find(
          (entry) => entry.schema === "better_supabase" && entry.name === name,
        );

        if (existing) {
          existing.primaryKey = primaryKey;
        } else {
          tables.push({ ...structuredClone(log), name, primaryKey });
        }
      }
    });

  const partitioned = {
    blocks: {
      outbox: { options: { partitioned: true } },
      usage: { options: { partitioned: true, history: true } },
      webhooks: { options: { partitioned: true } },
      notifications: { options: { partitioned: true } },
    },
  };

  it("reports each block table whose key is id alone", async () => {
    const findings = await run(
      "BS335",
      context(withTables(["id"]), {}, partitioned),
    );

    expect(
      findings
        .map((finding) => finding.target ?? "")
        .toSorted((a, b) => a.localeCompare(b)),
    ).toEqual(
      NAMES.map((name) => `better_supabase.${name}`).toSorted((a, b) =>
        a.localeCompare(b),
      ),
    );
  });

  it("passes partitioned tables, and usage without history", async () => {
    expect(
      await run(
        "BS335",
        context(withTables(["id", "created_at"]), {}, partitioned),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS335",
        context(
          withTables(["id"]),
          {},
          { blocks: { usage: { options: { partitioned: true } } } },
        ),
      ),
    ).toEqual([]);
  });
});

describe("module event triggers (BS323)", () => {
  const modules = { blocks: ["audit", "rls-guard", "memberships"] };

  const live = (rows: Record<string, unknown>[] | Error) => ({
    describe: "test",
    session: true,
    query: <R>() =>
      rows instanceof Error
        ? Promise.reject(rows)
        : Promise.resolve(rows as R[]),
  });

  it("reports the module event triggers the database lacks", async () => {
    const findings = await run(
      "BS323",
      context(base, { database: live([{ name: "bsb_ensure_rls" }]) }, modules),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "bsb_audit_forget_dropped",
        message: expect.stringContaining(
          "The database has no event trigger bsb_audit_forget_dropped, which the audit module creates.",
        ),
      }),
    ]);
    expect(findings[0]!.message).toContain("better-supabase add --adopt");
    expect(
      await run(
        "BS323",
        context(
          base,
          {
            database: live([
              { name: "bsb_ensure_rls" },
              { name: "bsb_audit_forget_dropped" },
            ]),
          },
          modules,
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS323",
        context(base, { database: live(new Error("denied")) }, modules),
      ),
    ).toEqual([]);
  });

  it("expects the policy triggers with options.enforce only", async () => {
    const targets = async (block: unknown): Promise<(string | undefined)[]> =>
      (
        await run(
          "BS323",
          // SAFETY: a block entry with or without its option.
          context(base, { database: live([]) }, {
            blocks: [block],
          } as typeof modules),
        )
      ).map((finding) => finding.target);

    expect(await targets("database-policies")).toEqual([]);
    expect(
      await targets({ block: "database-policies", options: { enforce: true } }),
    ).toEqual([
      "bsb_database_policy_begin",
      "bsb_database_policy_access",
      "bsb_database_policy_drop",
      "bsb_database_policy_rewrite",
    ]);
  });

  it("checks the migrations without a database", async () => {
    const migration = (text: string, name = "1_init.sql") => ({
      path: `supabase/migrations/${name}`,
      text,
    });

    const findings = await run(
      "BS323",
      context(
        base,
        {
          configToml: toml(""),
          sqlFiles: [
            {
              path: "supabase/schemas/audit.sql",
              text: "create event trigger bsb_audit_forget_dropped on sql_drop execute function f();",
            },
            migration(
              'create event trigger "bsb_ensure_rls" on ddl_command_end execute function g();',
            ),
          ],
        },
        modules,
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "bsb_audit_forget_dropped",
    ]);
    expect(findings[0]!.message).toContain("No migration creates");
    expect(
      await run(
        "BS323",
        context(base, { configToml: toml(""), sqlFiles: [] }, modules),
      ),
    ).toEqual([]);
    expect(await run("BS323", context(base, {}, modules))).toEqual([]);
    expect(
      await run(
        "BS323",
        context(base, { database: live([]) }, { blocks: ["memberships"] }),
      ),
    ).toEqual([]);
  });
});

describe("migration-only module options (BS314)", () => {
  it("warns about each weakening option on a module in blocks", async () => {
    const findings = await run(
      "BS314",
      context(
        base,
        {},
        {
          blocks: {
            invitations: { options: { tokenStorage: "plain" } },
            outbox: {
              options: {
                blockSource: "better-supabase/{module}",
                defaultSource: "domain",
              },
            },
          },
        },
      ),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: "blocks.invitations.options.tokenStorage",
      }),
      expect.objectContaining({
        target: "blocks.outbox.options.defaultSource",
      }),
    ]);
    expect(findings[0]!.message).toBe(
      'blocks.invitations.options.tokenStorage is "plain". It stores invitation tokens in plain text instead of their SHA-256 hash. It exists to adopt an existing schema; remove it once your data matches the managed default.',
    );
  });

  it("is quiet for managed defaults", async () => {
    expect(
      await run(
        "BS314",
        context(
          base,
          {},
          { blocks: { invitations: { options: { tokenStorage: "sha256" } } } },
        ),
      ),
    ).toEqual([]);
  });
});

describe("what a migra diff drops (BS713)", () => {
  const migra = { database: { sql: { workflow: "migra" as const } } };

  const file = (text: string) => ({ path: "supabase/schemas/tasks.sql", text });

  it("errors on a comment that holds @bsb tags", async () => {
    const findings = await run(
      "BS713",
      context(
        base,
        {
          configToml: toml("[db]\n"),
          sqlFiles: [
            file(
              "create table tasks (id int);\ncomment on table tasks is 'x @bsb owner=org';",
            ),
          ],
        },
        migra,
      ),
    );

    expect(findings).toHaveLength(1);
    expect(findings[0]).toMatchObject({
      severity: "error",
      location: { file: "supabase/schemas/tasks.sql", line: 2 },
    });
  });

  it("warns on grants and security-invoker views", async () => {
    const findings = await run(
      "BS713",
      context(
        base,
        {
          configToml: toml("[db]\n"),
          sqlFiles: [
            file(
              "grant select on tasks to anon;\ncreate view v with (security_invoker = true) as select 1;",
            ),
          ],
        },
        migra,
      ),
    );

    expect(findings.map((finding) => finding.severity)).toEqual([
      "warning",
      "warning",
    ]);
  });

  it("stays quiet under pg-delta", async () => {
    expect(
      await run(
        "BS713",
        context(base, {
          configToml: toml("[experimental.pgdelta]\nenabled = true\n"),
          sqlFiles: [file("grant select on tasks to anon;")],
        }),
      ),
    ).toEqual([]);
  });
});

describe("legacy migra engine (BS316)", () => {
  const schema = {
    path: "supabase/schemas/tasks.sql",
    text: "create table tasks (id int);",
  };

  it("flags declarative schemas without pg-delta", async () => {
    const findings = await run(
      "BS316",
      context(base, { configToml: toml("[db]\n"), sqlFiles: [schema] }),
    );

    expect(findings).toHaveLength(1);
    expect(findings[0]).toMatchObject({
      severity: "warning",
      target: "supabase/config.toml",
      location: { file: "supabase/config.toml", line: 1 },
    });
    expect(findings[0]!.message).toContain(
      "`supabase db schema declarative sync` instead of `supabase db diff`",
    );
    expect(
      await run(
        "BS316",
        context(base, { configToml: toml("[db]\n") }, { blocks: ["audit"] }),
      ),
    ).toHaveLength(1);
  });

  it("stays quiet when sql.workflow chooses migra or migrations", async () => {
    const legacy = { configToml: toml("[db]\n"), sqlFiles: [schema] };
    const [unset] = await run("BS316", context(base, legacy));

    expect(unset!.message).toContain(
      'To stay on migra, set `database.sql.workflow: "migra"` in better-supabase.config.ts.',
    );

    for (const workflow of ["migra", "migrations"] as const) {
      expect(
        await run(
          "BS316",
          context(base, legacy, { database: { sql: { workflow } } }),
        ),
      ).toEqual([]);
    }
  });

  it("passes pg-delta projects and projects without declarative schemas", async () => {
    const pgdelta = toml("[experimental.pgdelta]\nenabled = true\n");

    expect(
      await run(
        "BS316",
        context(base, { configToml: pgdelta, sqlFiles: [schema] }),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS316",
        context(base, {
          configToml: toml("[db]\n"),
          sqlFiles: [{ path: "supabase/migrations/1_init.sql", text: "" }],
        }),
      ),
    ).toEqual([]);
    expect(await run("BS316", context(base, { sqlFiles: [schema] }))).toEqual(
      [],
    );
  });
});

describe("tables without an audit trigger (BS315)", () => {
  const publicTables = toCatalog(base)
    .tables.filter(
      (entry) => entry.schema === "public" && entry.kind === "table",
    )
    .map((entry) => `public.${entry.name}`);

  it("lists tables in schemas without the bsb_audit trigger", async () => {
    const audited = snapshot((tables) => {
      table(tables, "customers").triggers = [
        {
          name: "bsb_audit",
          timing: "after",
          events: ["insert", "update", "delete"],
          level: "row",
          function: "better_supabase.audit_row_change",
        },
      ];
      table(tables, "notes").triggers = [
        {
          name: "audit_notes",
          timing: "after",
          events: ["insert", "update", "delete"],
          level: "row",
          function: "better_supabase.audit_row_change",
        },
      ];
    });

    const findings = await run(
      "BS315",
      context(audited, {}, { blocks: ["audit"] }),
    );

    expect(findings.map((finding) => finding.target)).toEqual(
      publicTables.filter(
        (name) => name !== "public.customers" && name !== "public.notes",
      ),
    );
    expect(findings[0]).toMatchObject({
      severity: "error",
      object: { kind: "table", schema: "public" },
    });
    expect(findings[0]!.message).toContain(
      "or list it in blocks.audit.options.exempt",
    );
  });

  it("skips an app table a block runs over through a block-table tag", async () => {
    const [first = "", ...rest] = publicTables;

    const exempt = {
      audit: {
        options: {
          exempt: rest.map((table) => ({ table, reason: "archive" })),
        },
      },
      memberships: {},
    };

    expect(
      (await run("BS315", context(base, {}, { blocks: exempt }))).map(
        (finding) => finding.target,
      ),
    ).toEqual([first]);

    const tagged = context(base, {}, { blocks: exempt });

    recordMappingTags(tagged.config, {
      tables: { memberships: { memberships: first } },
      columns: {},
    });

    expect(await run("BS315", tagged)).toEqual([]);
  });

  it("skips exempt globs, the app's tables a block runs over and projects without the module", async () => {
    const [first = "", ...rest] = publicTables;

    expect(
      await run(
        "BS315",
        context(
          base,
          {},
          {
            blocks: {
              audit: {
                options: {
                  exempt: rest.map((table) => ({ table, reason: "archive" })),
                },
              },
              memberships: { tables: { memberships: first } },
            },
          },
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS315",
        context(
          base,
          {},
          {
            blocks: {
              audit: {
                options: {
                  exempt: [{ table: "public.*", reason: "scratch tables" }],
                },
              },
            },
          },
        ),
      ),
    ).toEqual([]);
    expect(await run("BS315", context(base))).toEqual([]);
  });

  it("skips the tables without a tenant column when the exempt list names that class", async () => {
    const untenanted = snapshot((tables) => {
      const names = tables.filter((entry) => entry.schema === "public");

      for (const entry of names) {
        entry.columns = entry.columns.filter(
          (column) => column.name !== "organization_id",
        );
      }
    });

    const config = (exempt: NonNullable<AuditSqlOptions["exempt"]>) => ({
      blocks: { audit: { options: { exempt } } },
    });

    expect(
      await run(
        "BS315",
        context(
          untenanted,
          {},
          config([
            { class: "no-tenant-column", reason: "no tenant to audit by" },
          ]),
        ),
      ),
    ).toEqual([]);

    const unexplained = await run(
      "BS315",
      context(
        untenanted,
        {},
        config([{ class: "no-tenant-column", reason: " " }]),
      ),
    );

    expect(unexplained.map((finding) => finding.target)).toEqual([
      "blocks.audit.options.exempt:class no-tenant-column",
    ]);
    expect(
      (await run("BS315", context(untenanted, {}, { blocks: ["audit"] })))
        .length,
    ).toBeGreaterThan(0);
  });

  it("asks for a reason when an exemption is a bare glob", async () => {
    const findings = await run(
      "BS315",
      context(
        base,
        {},
        { blocks: { audit: { options: { exempt: ["public.*"] } } } },
      ),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "error",
        target: "blocks.audit.options.exempt:public.*",
      }),
    ]);
  });
});

describe("row and statement audit triggers (BS651)", () => {
  it("flags a table that has both", async () => {
    const both = snapshot((tables) => {
      table(tables, "customers").triggers = [
        {
          name: "bsb_audit",
          timing: "after",
          events: ["insert", "update", "delete"],
          level: "row",
          function: "better_supabase.audit_row_change",
        },
        {
          name: "bsb_audit_stmt_insert",
          timing: "after",
          events: ["insert"],
          level: "statement",
          function: "better_supabase.audit_statement_change",
        },
      ];
    });

    const findings = await run("BS651", context(both));

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "error",
        target: "public.customers",
      }),
    ]);
    expect(findings[0]?.message).toContain("written twice");
  });

  it("stays quiet when a table has only statement triggers", async () => {
    const statement = snapshot((tables) => {
      table(tables, "customers").triggers = [
        {
          name: "bsb_audit_stmt_insert",
          timing: "after",
          events: ["insert"],
          level: "statement",
          function: "better_supabase.audit_statement_change",
        },
      ];
    });

    expect(await run("BS651", context(statement))).toEqual([]);
  });
});

describe("reserved roles (BS319)", () => {
  const file = (text: string) => ({
    path: "supabase/migrations/20261006000000_roles.sql",
    text,
  });

  it("flags changes to reserved roles with their line", async () => {
    const findings = await run(
      "BS319",
      context(base, {
        sqlFiles: [
          file(`-- alter role supabase_admin nologin;
create table public.t (id int);
alter role supabase_auth_admin set search_path = 'auth';
grant supabase_storage_admin to postgres;
revoke pgbouncer
  from authenticator;
alter role authenticator nologin;
drop role if exists anon;
do $$
begin
  if true then
    alter role "dashboard_user" with password 'x';
  end if;
end $$;`),
        ],
      }),
    );

    expect(
      findings.map((finding) => [finding.location?.line, finding.message]),
    ).toEqual([
      [
        3,
        expect.stringContaining("alters the reserved role supabase_auth_admin"),
      ],
      [
        4,
        expect.stringContaining(
          "grants a membership of the reserved role supabase_storage_admin",
        ),
      ],
      [
        5,
        expect.stringContaining(
          "revokes a membership of the reserved role pgbouncer",
        ),
      ],
      [
        7,
        expect.stringContaining(
          "only `alter role authenticator set ...` is allowed",
        ),
      ],
      [8, expect.stringContaining("drops the reserved role anon")],
      [12, expect.stringContaining("alters the reserved role dashboard_user")],
    ]);
    expect(findings[0]).toMatchObject({
      severity: "error",
      target: "supabase/migrations/20261006000000_roles.sql:3",
    });
  });

  it("allows settings on the API roles and privileges granted to reserved roles", async () => {
    expect(
      await run(
        "BS319",
        context(base, {
          sqlFiles: [
            file(`do $$
begin
  if to_regprocedure('better_supabase.check_request()') is not null then
    alter role authenticator set pgrst.db_pre_request = 'better_supabase.check_request';
  end if;
end $$;
alter role authenticated in database postgres set statement_timeout = '8s';
alter role anon reset statement_timeout;
grant usage on schema auth to supabase_auth_admin;
revoke execute on function better_supabase.f() from public, anon, authenticated;
grant anon to authenticator;
comment on table public.t is 'alter role supabase_admin nologin';`),
          ],
        }),
      ),
    ).toEqual([]);
    expect(await run("BS319", context(base))).toEqual([]);
  });
});

describe("tables without the session policy (BS320)", () => {
  const rlsTables = toCatalog(base)
    .tables.filter(
      (entry) =>
        entry.schema === "public" && entry.kind === "table" && entry.rls,
    )
    .map((entry) => `public.${entry.name}`);

  it("lists RLS tables without a restrictive session_active() policy", async () => {
    const covered = snapshot((tables) => {
      // The repo's stack turns blocks['sessions'].options.policies on.
      for (const entry of tables) {
        entry.policies = entry.policies.filter(
          (policy) => policy.name !== "bsb_session_active",
        );
      }

      const customers = table(tables, "customers");
      customers.policies = [
        ...customers.policies,
        {
          name: "bsb_session_active",
          command: "all",
          roles: ["authenticated"],
          permissive: false,
          using: "( SELECT better_supabase.session_active() AS session_active)",
          check: "( SELECT better_supabase.session_active() AS session_active)",
        },
      ];
      const notes = table(tables, "notes");
      notes.policies = [
        ...notes.policies,
        {
          name: "permissive_only",
          command: "all",
          roles: ["authenticated"],
          permissive: true,
          using: "better_supabase.session_active()",
          check: null,
        },
      ];
    });

    const findings = await run(
      "BS320",
      context(covered, {}, { blocks: ["sessions"] }),
    );

    expect(findings.map((finding) => finding.target)).toEqual(
      rlsTables.filter((name) => name !== "public.customers"),
    );
    expect(findings[0]).toMatchObject({
      severity: "warning",
      object: { kind: "table", schema: "public" },
    });
    expect(findings[0]!.message).toContain(
      "blocks['sessions'].options.exclude",
    );
  });

  it("skips excluded tables and projects without the module", async () => {
    expect(
      await run(
        "BS320",
        context(
          base,
          {},
          { blocks: { sessions: { options: { exclude: ["public.*"] } } } },
        ),
      ),
    ).toEqual([]);
    expect(await run("BS320", context(base))).toEqual([]);
  });
});

describe("soft-delete columns reactions read (BS213)", () => {
  it("leaves out a subject's deletedAt column", async () => {
    const projects = (findings: readonly { target?: string }[]) =>
      findings.filter((finding) => finding.target === "public.projects");

    const bare = projects(await run("BS213", context()));

    expect(bare).toHaveLength(1);
    expect(bare[0]).toMatchObject({
      message: expect.stringContaining("authenticated may update deleted_at."),
    });

    expect(
      projects(
        await run(
          "BS213",
          context(
            base,
            {},
            {
              recordTypes: {
                project: { table: "projects", deletedAt: "deleted_at" },
              },
            },
          ),
        ),
      ),
    ).toEqual([]);
  });
});

describe("gen.functions.notNull entries a tag could replace (BS338)", () => {
  const tagged = (comments: Record<string, string>) =>
    snapshot((_tables, catalog) => {
      catalog.functions = catalog.functions.map((fn) =>
        comments[fn.name] === undefined
          ? fn
          : { ...fn, comment: comments[fn.name]! },
      );
    });

  it("suggests the tag, and reports entries that match or differ from it", async () => {
    const config = {
      gen: {
        functions: {
          customer_note_counts: { notNull: ["customer_id", "note_count"] },
          rs_workspace_summary: { notNull: true as const },
        },
      },
    };

    const untagged = await run("BS338", context(tagged({}), {}, config));

    expect(untagged.map((finding) => finding.severity)).toEqual([
      "info",
      "info",
    ]);
    expect(untagged[0]!.message).toContain(
      "add `@notNull(customer_id, note_count)` to the comment on public.customer_note_counts(p_customer_ids uuid[])",
    );

    const findings = await run(
      "BS338",
      context(
        tagged({
          customer_note_counts: "Counts. @notNull(note_count, customer_id)",
          rs_workspace_summary: "@notNull(id)",
        }),
        {},
        config,
      ),
    );

    expect(findings.map((finding) => finding.message)).toEqual([
      expect.stringContaining(
        "matches the @notNull(customer_id, note_count) tag",
      ),
      expect.stringContaining("differs from the @notNull(id) tag"),
    ]);
    expect(await run("BS338", context(tagged({}), {}, {}))).toEqual([]);
  });
});

describe("expose exclusions of missing columns (BS339)", () => {
  it("reports an excluded column the table doesn't have", async () => {
    const findings = await run(
      "BS339",
      context(
        base,
        {},
        {
          database: {
            expose: {
              notes: {
                authenticated: ["select(*, -body, -token_hash)"],
                anon: ["select(*, -token_hash)"],
              },
            },
          },
        },
      ),
    );

    expect(findings).toMatchObject([
      {
        severity: "warning",
        target: "public.notes.token_hash",
        message: expect.stringContaining('Remove "-token_hash"'),
      },
    ]);
    expect(
      await run(
        "BS339",
        context(
          base,
          {},
          { database: { expose: { gone: ["select(*, -x)"] } } },
        ),
      ),
    ).toEqual([]);
  });
});

describe("tenant foreign keys without a same-tenant trigger (BS340)", () => {
  const tenantSnapshot = (trigger: boolean) =>
    snapshot((tables) => {
      const notes = table(tables, "notes");
      const tags = table(tables, "tags");
      const tenant = { ...notes.columns[0]!, name: "organization_id" };

      for (const entry of [notes, tags]) {
        entry.columns = [
          ...entry.columns.filter(
            (column) => column.name !== "organization_id",
          ),
          tenant,
        ];
      }

      notes.columns = [...notes.columns, { ...tenant, name: "tag_id" }];
      notes.foreignKeys = [
        {
          name: "notes_tag_id_fkey",
          columns: ["tag_id"],
          refSchema: "public",
          refTable: "tags",
          refColumns: ["id"],
          oneToOne: false,
          onDelete: "no action",
          onUpdate: "no action",
        },
      ];
      notes.triggers = trigger
        ? [
            {
              name: "bsb_same_tenant_tag_id",
              timing: "before",
              events: ["insert", "update"],
              level: "row",
              function: "better_supabase.same_tenant",
            },
          ]
        : [];
    });

  const notes = (findings: readonly { readonly target?: string }[]) =>
    findings.filter((finding) => finding.target === "public.notes.tag_id");

  it("lists a key between two tenant tables without the trigger", async () => {
    const findings = await run(
      "BS340",
      context(tenantSnapshot(false), {}, { blocks: ["memberships"] }),
    );

    expect(notes(findings)).toMatchObject([
      {
        severity: "info",
        message: expect.stringContaining(
          "public.notes.tag_id references public.tags, and both have organization_id",
        ),
      },
    ]);
  });

  it("passes with the trigger, or without the tenant block", async () => {
    expect(
      notes(
        await run(
          "BS340",
          context(tenantSnapshot(true), {}, { blocks: ["memberships"] }),
        ),
      ),
    ).toEqual([]);
    expect(await run("BS340", context(tenantSnapshot(false)))).toEqual([]);
  });
});

describe("secret columns in data exports (BS341)", () => {
  const secrets = snapshot((tables) => {
    for (const name of ["notes", "tags"]) {
      const entry = table(tables, name);
      const text = { ...entry.columns[0]!, udt: "text", type: "text" };

      entry.columns = [
        ...entry.columns.filter((column) => column.name !== "organization_id"),
        { ...text, name: "organization_id" },
        { ...text, name: "api_key" },
        { ...text, name: "Password" },
      ];
    }
  });

  const lifecycle = (options: Readonly<Record<string, unknown>>) =>
    context(secrets, {}, { blocks: { "data-lifecycle": { options } } });

  const targets = (findings: readonly { readonly target?: string }[]) =>
    findings
      .map((finding) => finding.target)
      .filter((target) => /^public\.(notes|tags)\./.test(target ?? ""));

  it("reports secret-looking columns of listed and auto tables", async () => {
    const findings = await run(
      "BS341",
      lifecycle({
        tables: { notes: { tenant: "organization_id", omit: ["api_key"] } },
        autoTables: { schemas: ["public"] },
      }),
    );

    expect(targets(findings)).toEqual([
      "public.notes.Password",
      "public.tags.api_key",
      "public.tags.Password",
    ]);
    expect(findings[0]).toMatchObject({ severity: "warning" });
  });

  it("passes with omitPattern, an excluded table, or no export", async () => {
    expect(
      targets(
        await run(
          "BS341",
          lifecycle({ autoTables: { schemas: ["public"] }, omitPattern: true }),
        ),
      ),
    ).toEqual([]);
    expect(
      targets(
        await run(
          "BS341",
          lifecycle({
            tables: { notes: { tenant: "organization_id", export: false } },
            autoTables: { schemas: ["public"], exclude: ["public.tags"] },
          }),
        ),
      ),
    ).toEqual([]);
    expect(await run("BS341", context(secrets))).toEqual([]);
  });

  it("checks listed tables without autoTables and skips tables the snapshot lacks", async () => {
    expect(
      targets(
        await run(
          "BS341",
          lifecycle({
            tables: {
              tags: { tenant: "organization_id" },
              gone: { tenant: "organization_id" },
            },
            omitPattern: "(",
          }),
        ),
      ),
    ).toEqual(["public.tags.api_key", "public.tags.Password"]);
  });
});

describe("whole-row broadcast triggers (BS337)", () => {
  const trigger = (source: string, comment?: string) => ({
    name: "bsb_broadcast_org",
    timing: "after" as const,
    events: ["insert" as const],
    level: "row" as const,
    function: "better_supabase.bsb_broadcast_org_public_notes",
    source,
    ...(comment === undefined ? {} : { comment }),
  });

  it("reports broadcast_changes with new and old, and old_record sends", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").triggers = [
        trigger(
          "begin perform realtime.broadcast_changes(topic, tg_op, tg_op, tg_table_name, tg_table_schema, new, old); return null; end;",
        ),
      ];
      table(tables, "tags").triggers = [
        {
          ...trigger(
            "begin perform realtime.send(jsonb_build_object('old_record', old, 'record', new), tg_op, 't', true); end;",
          ),
          name: "bsb_broadcast_tags",
        },
      ];
    });

    expect(await run("BS337", context(snap))).toMatchObject([
      {
        target: "public.notes.bsb_broadcast_org",
        message: expect.stringContaining('pass `payload: "row"`'),
      },
      { target: "public.tags.bsb_broadcast_tags" },
    ]);
  });

  it("passes key payloads, marked row payloads and commented-out calls", async () => {
    const snap = snapshot((tables) => {
      table(tables, "notes").triggers = [
        trigger(
          "begin perform realtime.send(jsonb_build_object('id', 1, 'values', vals), tg_op, 't', true); end;",
        ),
        trigger(
          "begin perform realtime.send(jsonb_build_object('old_record', old, 'record', new), tg_op, 't', true); end;",
          "better-supabase: payload row",
        ),
        trigger(
          "begin\n-- realtime.broadcast_changes(topic, tg_op, tg_op, t, s, new, old)\nreturn null; end;",
        ),
        {
          name: "bsb_broadcast_topic",
          timing: "after",
          events: ["insert"],
          level: "row",
          function: "better_supabase.broadcast_topic",
          args: ["t:{id}", "", "", "row"],
        },
      ];
    });

    expect(await run("BS337", context(snap))).toEqual([]);
  });
});

describe("realtime and auth.users (BS305, BS306, BS406)", () => {
  it("passes tables with a broadcast trigger and keyed replica identity", async () => {
    const snap = snapshot((tables, catalog) => {
      table(tables, "notes").triggers = [
        {
          name: "bsb_realtime_notes",
          timing: "after",
          events: ["insert"],
          level: "statement",
          function: "better_supabase.broadcast_changes",
        },
      ];
      catalog.realtime = ["public.notes", "public.tags"];
      table(tables, "tags").primaryKey = [];
      table(tables, "notes").replicaIdentity = "FULL";
    });

    expect(
      await run(
        "BS305",
        context(snap, {}, { database: { realtime: { tables: ["notes"] } } }),
      ),
    ).toEqual([]);
    expect(await run("BS306", context(snap))).toMatchObject([
      {
        target: "public.tags",
        message: expect.stringContaining(
          "replica identity default and no primary key",
        ),
      },
    ]);
  });

  it("names an unknown replica identity", async () => {
    const snap = snapshot((tables, catalog) => {
      catalog.realtime = ["public.tags"];
      table(tables, "tags").replicaIdentity = "NOTHING";
    });

    expect((await run("BS306", context(snap)))[0]!.message).toBe(
      "public.tags is published to Realtime with replica identity nothing. Add a primary key or run `alter table public.tags replica identity full`.",
    );
  });

  it("leaves foreign keys inside the auth schema alone", async () => {
    const snap = snapshot((tables) => {
      const sessions = structuredClone(table(tables, "tags"));
      sessions.schema = "auth";
      sessions.name = "sessions";
      sessions.foreignKeys = [
        {
          name: "sessions_user_id_fkey",
          columns: ["user_id"],
          refSchema: "auth",
          refTable: "users",
          refColumns: ["id"],
          oneToOne: false,
          onDelete: "no action",
          onUpdate: "no action",
        },
      ];
      tables.push(sessions);
    });

    expect(await run("BS406", context(snap))).toEqual([]);
  });
});

describe("config.toml auth settings (BS401, BS402, BS403)", () => {
  it("passes without config.toml or with rotation off", async () => {
    for (const code of ["BS401", "BS402", "BS403"]) {
      expect(await run(code, context())).toEqual([]);
    }

    expect(
      await run(
        "BS401",
        context(base, {
          configToml: toml(
            "[auth]\nenable_refresh_token_rotation = false\nrefresh_token_reuse_interval = 0\n",
          ),
        }),
      ),
    ).toEqual([]);
    expect(
      await run("BS401", context(base, { configToml: toml("[auth]\n") })),
    ).toEqual([]);
  });

  it("reports without a location when config.toml has no [auth] table", async () => {
    const findings = await runRules(
      context(base, { configToml: toml("[db]\nport = 1\n") }),
      RULES.filter((rule) => rule.code === "BS403"),
    );

    expect(findings).toHaveLength(1);
    expect(findings[0]).not.toHaveProperty("location");
    expect(
      await run(
        "BS403",
        context(base, { configToml: toml('[db]\ndriver = "pglite"\n') }),
      ),
    ).toEqual([]);

    const nested = toml("[auth]\njwt_expiry = 7200\n");

    expect(
      (await run("BS402", context(base, { configToml: nested })))[0]!.location,
    ).toEqual({ file: "supabase/config.toml", line: 2 });
  });
});

describe("env files (BS501, BS502)", () => {
  it("flags service role keys by name and honours rooted ignore patterns", async () => {
    const envFiles = [
      {
        path: ".env.local",
        text: "export VITE_SERVICE_ROLE_KEY='abc'\n# note\n",
      },
      { path: "apps/web/.env", text: "SUPABASE_SECRET_KEY=sb_secret_x\n" },
    ];

    const findings = await runRules(
      context(base, { envFiles, gitignore: "/apps/web/.env\n" }),
      RULES.filter((rule) => ["BS501", "BS502"].includes(rule.code)),
    );

    expect(findings.map((finding) => [finding.code, finding.target])).toEqual([
      ["BS501", ".env.local:VITE_SERVICE_ROLE_KEY"],
      ["BS502", ".env.local"],
    ]);
  });
});

describe("peer versions (BS601)", () => {
  it("flags installed peers outside their range and skips the rest", async () => {
    const peers = [
      {
        name: "@supabase/postgrest-typegen",
        range: ">=0.4.0 <0.5",
        installed: "0.5.0",
      },
      {
        name: "@modelcontextprotocol/server",
        range: ">=2.3.0 <3",
        installed: "2.3.1",
      },
      { name: "hono", range: ">=4 <5", installed: undefined },
      { name: "eve", range: ">=0.71 <1", installed: "canary" },
    ];

    const findings = await run("BS601", context(base, { peers }));

    expect(findings).toEqual([
      expect.objectContaining({
        code: "BS601",
        target: "@supabase/postgrest-typegen",
        message:
          "@supabase/postgrest-typegen@0.5.0 is installed, but better-supabase needs >=0.4.0 <0.5. Install a version in that range, or remove @supabase/postgrest-typegen if nothing imports it.",
      }),
    ]);
    expect(await run("BS601", context(base))).toEqual([]);
  });

  it("skips a peer that only another dependency installs", async () => {
    const peers = [
      { name: "vue", range: ">=3.5 <4", installed: "3.4.0", direct: false },
      { name: "undici", range: ">=7 <8", installed: "6.0.0", direct: true },
    ];

    const findings = await run("BS601", context(base, { peers }));

    expect(findings.map((finding) => finding.target)).toEqual(["undici"]);
  });
});

describe("content mapper setup (BS602)", () => {
  const mapper = { gen: { contentMapper: true } };

  const ready = {
    tsconfig: {
      contentMappers: [{ package: "better-supabase", extensions: [".bsb"] }],
    },
    typescript: "7.1.0-beta",
    typecheck: "tsc --runExternalCode --noEmit",
  };

  it("passes a project that tsc can load the mapper in", async () => {
    expect(
      await run("BS602", context(base, { contentMapper: ready }, mapper)),
    ).toEqual([]);
  });

  it("names each missing piece", async () => {
    const findings = await run(
      "BS602",
      context(
        base,
        {
          contentMapper: {
            tsconfig: { compilerOptions: {} },
            typescript: "7.0.2",
            typecheck: "tsc --noEmit",
          },
        },
        mapper,
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "tsconfig.json",
      "typescript",
      "package.json",
    ]);
    expect(findings[1]?.message).toContain("typescript@7.0.2");
  });

  it("skips files mode and a project without a typecheck script", async () => {
    const setup = { ...ready, typescript: "7.0.2" };

    expect(await run("BS602", context(base, { contentMapper: setup }))).toEqual(
      [],
    );
    expect(
      await run(
        "BS602",
        context(
          base,
          { contentMapper: { ...ready, typecheck: undefined } },
          mapper,
        ),
      ),
    ).toEqual([]);
  });
});

describe("Supabase Lite gaps (BS328, BS329)", () => {
  const lite = (driver: string) => toml(`[db]\ndriver = "${driver}"\n`);

  const rpc = {
    path: "src/actions.ts",
    text: 'import { bsb } from "./bsb";\n\nawait bsb.$rpc("note_count");',
  };

  const realtime = {
    path: "src/live.ts",
    text: 'const channel = supabase.channel("notes");',
  };

  const invoke = {
    path: "src/send.ts",
    text: 'await supabase.functions.invoke("send");',
  };

  it("reports rpc() only on the SQLite drivers", async () => {
    expect(
      await run(
        "BS328",
        context(base, { configToml: lite("sqlite-postgres"), sources: [rpc] }),
      ),
    ).toMatchObject([
      {
        code: "BS328",
        target: "src/actions.ts:rpc",
        location: { file: "src/actions.ts", line: 3 },
      },
    ]);

    for (const configToml of [lite("pglite"), toml("[db]\nport = 1\n")]) {
      expect(
        await run("BS328", context(base, { configToml, sources: [rpc] })),
      ).toEqual([]);
    }
  });

  it("reads the tree: a comment or a string is not a call", async () => {
    const quiet = {
      path: "src/quiet.ts",
      text: [
        '// await bsb.$rpc("note_count"); supabase.channel("a")',
        "const note = \"supabase.functions.invoke('send') .rpc(\";",
        "export { note };",
      ].join("\n"),
    };

    expect(
      await run(
        "BS328",
        context(base, {
          configToml: lite("sqlite-postgres"),
          sources: [quiet],
        }),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS329",
        context(base, { configToml: lite("pglite"), sources: [quiet] }),
      ),
    ).toEqual([]);
  });

  it("reports Realtime and Edge Functions on any Lite driver", async () => {
    const findings = await run(
      "BS329",
      context(base, {
        configToml: lite("pglite"),
        sources: [realtime, invoke, rpc],
      }),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "src/live.ts:Realtime",
      "src/send.ts:Edge Functions",
    ]);
    expect(
      await run(
        "BS329",
        context(base, { configToml: lite("mysql"), sources: [realtime] }),
      ),
    ).toEqual([]);
    expect(await run("BS329", context(base, { sources: [realtime] }))).toEqual(
      [],
    );
  });
});

describe("session cookie encoding (BS412)", () => {
  const browser = (encode?: string) => ({
    path: "src/lib/client.ts",
    text: `import { createClient } from "better-supabase/client";\nexport const bsb = createClient(betterSupabase, {\n  env,${encode ? `\n  cookies: { encode: "${encode}" },` : ""}\n});`,
  });

  const server = (encode?: string) => ({
    path: "src/lib/server.ts",
    text: `import { createServer } from "better-supabase/server";\nexport const server = createServer(betterSupabase, { env${encode ? `, encode: '${encode}'` : ""} });`,
  });

  const shared = {
    path: "src/lib/both.ts",
    text: `import "better-supabase/client";\nimport { createServerClient } from "@supabase/ssr";\ncreateServerClient(url, key, { cookies: { encode: "tokens-only" } });`,
  };

  it("passes matching encodings and sources that never set tokens-only", async () => {
    for (const sources of [
      [browser(), server()],
      [browser("tokens-only"), server("tokens-only")],
      [browser("tokens-only")],
      [browser("tokens-only"), shared],
      [{ path: "a.ts", text: 'const encode: "tokens-only" = x;' }],
    ]) {
      expect(await run("BS412", context(base, { sources }))).toEqual([]);
    }
  });

  it("reports the side that sets tokens-only when the other side doesn't", async () => {
    const browserOnly = await run(
      "BS412",
      context(base, { sources: [browser("tokens-only"), server()] }),
    );

    expect(browserOnly).toMatchObject([
      {
        code: "BS412",
        severity: "info",
        target: "src/lib/client.ts:encode",
        location: { file: "src/lib/client.ts", line: 4 },
      },
    ]);
    expect(browserOnly[0]!.message).toContain(
      "the server side (src/lib/server.ts) uses the default `user-and-tokens`",
    );

    const serverOnly = await run(
      "BS412",
      context(base, {
        sources: [
          browser(),
          server("tokens-only"),
          {
            path: "src/ssr.ts",
            text: 'import { createBrowserClient } from "@supabase/ssr";\ncreateBrowserClient(url, key);',
          },
        ],
      }),
    );

    expect(serverOnly.map((finding) => finding.target)).toEqual([
      "src/lib/server.ts:encode",
    ]);
    expect(serverOnly[0]!.message).toContain(
      "the browser side (src/lib/client.ts, src/ssr.ts)",
    );
  });

  it("ignores tokens-only and client calls that sit in comments or strings", async () => {
    const commented = {
      path: "src/lib/notes.ts",
      text: '// encode: "tokens-only" and createServerClient(url, key)\nconst doc = `import { x } from "better-supabase/server"; encode: "tokens-only"`;\nimport { createClient } from "better-supabase/client";\n',
    };

    expect(
      await run(
        "BS412",
        context(base, {
          sources: [commented, server("tokens-only"), browser()],
        }),
      ),
    ).toMatchObject([{ target: "src/lib/server.ts:encode" }]);
    expect(
      await run("BS412", context(base, { sources: [commented, browser()] })),
    ).toEqual([]);
  });
});

describe("pg-delta schema files (BS317, BS318, BS321)", () => {
  const pgdelta = toml("[experimental.pgdelta]\nenabled = true\n");

  const file = (text: string, path = "supabase/schemas/090_grants.sql") => ({
    path,
    text,
  });

  it("flags bulk grants with their line, and only under pg-delta", async () => {
    const grants = file(
      [
        "-- grant all on all tables in schema public to anon;",
        "revoke execute on function public.f() from anon;",
        "grant execute on all functions in schema public to anon, authenticated;",
        "/* grant select on all sequences in schema x to anon; */",
        "GRANT SELECT ON ALL TABLES IN SCHEMA public, app TO authenticated;",
        "alter default privileges in schema public grant select on tables to authenticated;",
        "grant all on all tables in schema public to service_role;",
      ].join("\n"),
    );

    const findings = await run(
      "BS317",
      context(base, { configToml: pgdelta, sqlFiles: [grants] }),
    );

    expect(findings.map((finding) => finding.location?.line)).toEqual([3, 5]);
    expect(findings[0]).toMatchObject({
      severity: "warning",
      target: "supabase/schemas/090_grants.sql",
    });
    expect(findings[0]!.message).toContain("all functions in schema public");
    expect(findings[1]!.message).toContain("all tables in schema public, app");
    expect(findings[0]!.message).toContain("alter default privileges");
    expect(
      await run(
        "BS317",
        context(base, { configToml: toml("[db]\n"), sqlFiles: [grants] }),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS317",
        context(base, {
          configToml: pgdelta,
          sqlFiles: [
            file(grants.text, "supabase/migrations/1_init.sql"),
            file(`-- @bsb-block grants@1 managed\n${grants.text}`),
          ],
        }),
      ),
    ).toEqual([]);
    expect(await run("BS317", context(base, { sqlFiles: [grants] }))).toEqual(
      [],
    );
  });

  it("flags do blocks that loop over the catalog", async () => {
    const loop = file(
      [
        "create table t (id int);",
        "do $$",
        "declare r record;",
        "begin",
        "  for r in select table_name from information_schema.tables where table_schema = 'public' loop",
        "    execute format('create trigger audit after update on %I for each row execute function audit()', r.table_name);",
        "  end loop;",
        "end $$;",
        "do $body$ begin perform 1; end $body$;",
        "do $$ begin if exists (select 1 from pg_class) then raise notice 'x'; end if; end $$;",
        "do $x$ begin perform pg_catalog.pg_sleep(0); execute 'select 1' using (select 1 from pg_tables); end $x$;",
      ].join("\n"),
      "supabase/schemas/030_triggers.sql",
    );

    const findings = await run(
      "BS318",
      context(base, { configToml: pgdelta, sqlFiles: [loop] }),
    );

    expect(findings.map((finding) => finding.location?.line)).toEqual([2, 11]);
    expect(findings[0]!.message).toContain("reads information_schema.tables");
    expect(findings[0]!.message).toContain("better_supabase.audit");
    expect(
      await run(
        "BS318",
        context(base, { configToml: toml("[db]\n"), sqlFiles: [loop] }),
      ),
    ).toEqual([]);
  });

  it("flags extensions the schema files create that no migration does", async () => {
    const jobs = file(
      "-- @bsb-block queue@4 managed\ncreate extension if not exists pgmq;\ncreate extension if not exists vector with schema extensions;\nraise exception 'needs pg_cron: create extension pg_cron with schema pg_catalog';",
      "supabase/schemas/900_better_supabase_007_queue.sql",
    );

    const own = file(
      '-- create extension pg_cron;\nCREATE EXTENSION "pg_cron" WITH SCHEMA pg_catalog;\ncreate extension pgmq;',
      "supabase/schemas/010_extensions.sql",
    );

    const migration = file(
      'create extension if not exists "vector" with schema "extensions";',
      "supabase/migrations/20260101000000_init.sql",
    );

    const findings = await run(
      "BS321",
      context(base, { configToml: pgdelta, sqlFiles: [jobs, own, migration] }),
    );

    expect(
      findings.map((finding) => [finding.target, finding.location?.line]),
    ).toEqual([
      ["supabase/schemas/900_better_supabase_007_queue.sql", 2],
      ["supabase/schemas/010_extensions.sql", 2],
    ]);
    expect(findings[0]!.message).toContain("better-supabase upgrade");
    expect(findings[1]!.message).toContain(
      "create extension if not exists pg_cron;",
    );

    const data = file(
      '-- @bsb-block-data queue\ncreate extension if not exists "pgmq";\ncreate extension if not exists pg_cron;',
      "supabase/migrations/20260101000001_better_supabase_module_data.sql",
    );

    expect(
      await run(
        "BS321",
        context(base, {
          configToml: pgdelta,
          sqlFiles: [jobs, own, migration, data],
        }),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS321",
        context(base, { configToml: pgdelta, sqlFiles: [jobs] }),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS321",
        context(base, {
          configToml: toml("[db]\n"),
          sqlFiles: [jobs, migration],
        }),
      ),
    ).toEqual([]);
  });
});

describe("own copy of a pg-delta package (BS709)", () => {
  it("names the packages the project lists itself", async () => {
    const findings = await run(
      "BS709",
      context(base, {
        listedDependencies: ["better-supabase", "@supabase/pg-topo"],
      }),
    );

    expect(findings).toHaveLength(1);
    expect(findings[0]).toMatchObject({
      severity: "warning",
      target: "@supabase/pg-topo",
    });
    expect(findings[0]!.message).toContain("pnpm remove @supabase/pg-topo");
  });

  it("names both packages together", async () => {
    const findings = await run(
      "BS709",
      context(base, {
        listedDependencies: ["@supabase/pg-delta", "@supabase/pg-topo"],
      }),
    );

    expect(findings[0]!.target).toBe("@supabase/pg-delta, @supabase/pg-topo");
  });

  it("stays quiet when the project lists neither or has no package.json", async () => {
    expect(
      await run("BS709", context(base, { listedDependencies: ["pg"] })),
    ).toEqual([]);
    expect(await run("BS709", context(base))).toEqual([]);
  });
});

describe("columns entries the render refuses (BS379)", () => {
  const withView = snapshot((tables) => {
    const template = tables.find((entry) => entry.kind === "table")!;

    tables.push({
      ...structuredClone(template),
      schema: "public",
      name: "organization_memberships",
      kind: "view",
      rls: false,
      forceRls: false,
      insertable: true,
      updatable: true,
      policies: [],
      triggers: [],
      foreignKeys: [],
      columns: ["organization_id", "user_id", "role", "created_at"].map(
        (name) => ({ ...structuredClone(template.columns[0]!), name }),
      ),
    });
  });

  it("reports a null for a column the view lacks and names the codemod", async () => {
    const findings = await run(
      "BS379",
      context(
        withView,
        {},
        {
          blocks: {
            memberships: {
              tables: { memberships: "public.organization_memberships" },
              columns: { memberships: { updatedAt: null, role: "role" } },
            },
          },
        },
      ),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "error",
        target: "blocks.memberships.columns.memberships.updatedAt",
        message: expect.stringContaining("Remove it."),
      }),
    ]);
  });

  it("reports a tenant entry that repeats sql.tenantColumn", async () => {
    const findings = await run(
      "BS379",
      context(
        base,
        {},
        {
          database: { sql: { tenantColumn: "org_id" } },
          blocks: { tags: { columns: { tags: { tenant: "org_id" } } } },
        },
      ),
    );

    expect(findings.map((finding) => finding.target)).toEqual([
      "blocks.tags.columns.tags.tenant",
    ]);
  });

  it("passes a project without either", async () => {
    expect(await run("BS379", context(base))).toEqual([]);
  });
});

describe("block writes through a view Postgres can't update (BS349)", () => {
  const VIEW = "organization_memberships";

  const withView = (updatable: boolean) =>
    snapshot((tables) => {
      const template = tables.find((entry) => entry.kind === "table")!;

      tables.push({
        ...structuredClone(template),
        schema: "public",
        name: VIEW,
        kind: "view",
        rls: false,
        forceRls: false,
        insertable: updatable,
        updatable,
        policies: [],
        triggers: [],
        foreignKeys: [],
        columns: ["organization_id", "user_id", "role", "created_at"].map(
          (name) => ({ ...structuredClone(template.columns[0]!), name }),
        ),
      });
    });

  const config: BetterSupabaseConfig = {
    blocks: { memberships: { tables: { memberships: `public.${VIEW}` } } },
  };

  it("reports a block table on a view that is not auto-updatable", async () => {
    expect(await run("BS349", context(withView(false), {}, config))).toEqual([
      expect.objectContaining({
        severity: "warning",
        target: `public.${VIEW}`,
        message: expect.stringContaining("can't write through"),
      }),
    ]);
  });

  it("passes a view Postgres writes through", async () => {
    expect(await run("BS349", context(withView(true), {}, config))).toEqual([]);
  });
});

describe("update policy checks a read permission (BS362)", () => {
  const withPolicy = (using: string, command: "update" | "select" | "all") =>
    snapshot((tables) => {
      const notes = table(tables, "notes");

      notes.policies = [
        {
          name: "notes_policy",
          command,
          roles: ["authenticated"],
          permissive: true,
          using,
          check: null,
        },
      ];
    });

  it("reports an update policy that checks a .read key", async () => {
    const findings = await run(
      "BS362",
      context(
        withPolicy("better_supabase.can(tenant_id, 'notes.read')", "update"),
      ),
    );

    expect(findings).toEqual([
      expect.objectContaining({
        severity: "warning",
        message: expect.stringContaining('"notes.read"'),
      }),
    ]);
  });

  it("reports a .view key in tenant_ids_with for all", async () => {
    expect(
      await run(
        "BS362",
        context(
          withPolicy(
            "tenant_id in (select better_supabase.tenant_ids_with('notes.view'))",
            "all",
          ),
        ),
      ),
    ).toHaveLength(1);
  });

  it("passes a write key and a select policy", async () => {
    expect(
      await run(
        "BS362",
        context(
          withPolicy("better_supabase.can(tenant_id, 'notes.write')", "update"),
        ),
      ),
    ).toEqual([]);
    expect(
      await run(
        "BS362",
        context(
          withPolicy("better_supabase.can(tenant_id, 'notes.read')", "select"),
        ),
      ),
    ).toEqual([]);
  });
});

describe("a block adds a column to a table the app creates (BS622)", () => {
  let root: string;

  const APP = `create table public.reminders (id uuid primary key, organization_id uuid not null);
create table public.reminder_rules (id uuid primary key, organization_id uuid not null);
create table public.reminder_deliveries (id uuid primary key, organization_id uuid not null);`;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "better-supabase-bs622-"));
    await mkdir(join(root, "supabase/schemas"), { recursive: true });
    await writeFile(join(root, "supabase/schemas/app.sql"), APP);
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const rooted = (files: readonly TextFile[]): DoctorContext => ({
    ...context(),
    config: resolveConfig(
      {
        blocks: {
          reminders: {
            tables: {
              rules: "public.reminder_rules",
              reminders: "public.reminders",
              deliveries: "public.reminder_deliveries",
            },
          },
        },
      },
      root,
    ),
    sqlFiles: files,
  });

  it("warns for a required column the app's files don't declare, and not for an optional one", async () => {
    const found = await run(
      "BS622",
      rooted([{ path: "supabase/schemas/app.sql", text: APP }]),
    );

    expect(found).toContainEqual(
      expect.objectContaining({
        severity: "warning",
        target: "public.reminders.subject_type",
        message: expect.stringContaining("Declare it in your schema files"),
      }),
    );

    expect(found.map((finding) => finding.target)).not.toContain(
      "public.reminders.remind_at",
    );
  });
});

describe("app-declared shares", () => {
  it("reports a share that disagrees with the provider (BS652)", async () => {
    const found = await run(
      "BS652",
      context(
        base,
        {},
        {
          auth: {
            authorization: {
              ...stubProvider,
              tables: {
                "public.customers": {
                  share: "tenant",
                  permissions: ["crm.read"],
                },
              },
            },
          },
          shares: {
            tables: {
              "public.customers": { share: "row", permissions: ["crm.read"] },
              "public.notes": { share: "tenant", permissions: ["notes.read"] },
            },
          },
        },
      ),
    );

    expect(found.map((finding) => finding.target)).toEqual([
      "shares.tables.public.customers",
    ]);
  });
});

describe("a check that did not finish (BS252)", () => {
  const partial = {
    code: "BS997",
    severity: "warning" as const,
    title: "Partial",
    description: "Stops early.",
    check: () => [
      { message: "found one", target: "public.a" },
      {
        message: "checked 3 of 5",
        incomplete: {
          check: "BS997",
          reason: "time-limit" as const,
          checked: 3,
          total: 5,
        },
      },
    ],
  };

  it("reports it in the check's place as a hint", async () => {
    const findings = await runRules(context(), [partial]);

    expect(findings).toEqual([
      expect.objectContaining({ code: "BS997", target: "public.a" }),
      expect.objectContaining({
        code: "BS252",
        severity: "info",
        title: "A doctor check did not finish",
        target: "BS997",
        message: "checked 3 of 5",
        incomplete: {
          check: "BS997",
          reason: "time-limit",
          checked: 3,
          total: 5,
        },
      }),
    ]);
  });

  it("is an error under tooling.doctor.strict", async () => {
    const findings = await runRules(
      context(base, {}, { tooling: { doctor: { strict: true } } }),
      [partial],
    );

    expect(findings.find((finding) => finding.code === "BS252")).toMatchObject({
      severity: "error",
    });
  });
});

describe("a rule that fails inside (BS250)", () => {
  it("reports the failure and runs the other rules", async () => {
    const broken = {
      code: "BS999",
      severity: "warning" as const,
      title: "Broken",
      description: "Throws.",
      check: () => {
        throw new Error("not primed");
      },
    };

    const after = {
      code: "BS998",
      severity: "info" as const,
      title: "After",
      description: "Runs.",
      check: () => [{ message: "ran" }],
    };

    const findings = await runRules(context(), [broken, after]);

    expect(findings).toEqual([
      expect.objectContaining({
        code: "BS250",
        severity: "error",
        target: "BS999",
        message: expect.stringContaining("not primed"),
      }),
      expect.objectContaining({ code: "BS998", message: "ran" }),
    ]);
  });
});
