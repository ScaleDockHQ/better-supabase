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
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { Snapshot } from "../../src/cli/introspect/types.ts";

import { parseSnapshot } from "../../src/cli/commands/snapshot.ts";
import { defineCliCommand } from "../../src/cli/core/command.ts";
import { CLI_ERROR_CODES } from "../../src/cli/core/errors.ts";
import { createCli, run } from "../../src/cli/core/run.ts";
import { formatReport } from "../../src/cli/doctor/format.ts";
import { RULES, runRules } from "../../src/cli/doctor/rules.ts";
import { generatorJsonSchema } from "../../src/cli/introspect/typegen.ts";
import { buildManifest } from "../../src/cli/spec/diagnostics.ts";
import {
  parseToml,
  makeSupabaseConfig,
} from "../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../src/config/index.ts";
import { resultDoc } from "./error-doc.ts";
import { snapshotFixture as fixture } from "./fixtures/library.ts";

type Schema = Readonly<Record<string, unknown>>;

const SCHEMAS = new URL(
  "./",
  import.meta.resolve("better-supabase/schemas/config-v1.json"),
);

const load = async (name: string): Promise<Schema> =>
  JSON.parse(await readFile(new URL(name, SCHEMAS), "utf-8")) as Schema;

const typeOf = (value: unknown): string => {
  if (value === null) {
    return "null";
  }

  if (Array.isArray(value)) {
    return "array";
  }

  if (Number.isInteger(value)) {
    return "integer";
  }

  return typeof value;
};

/**
 * Enough of JSON Schema 2020-12 for the shipped schemas: type, enum, const,
 * $ref, properties, additionalProperties, items, oneOf, anyOf.
 */
function validate(
  root: Schema,
  schema: Schema,
  value: unknown,
  path: string,
  errors: string[],
): void {
  if (typeof schema["$ref"] === "string") {
    const target = schema["$ref"]
      .replace(/^#\//, "")
      .split("/")
      .reduce<unknown>((node, key) => (node as Schema)[key], root) as Schema;

    validate(root, target, value, path, errors);
  }

  if (Array.isArray(schema["oneOf"])) {
    const matches = (schema["oneOf"] as Schema[]).filter((option) => {
      const inner: string[] = [];
      validate(root, option, value, path, inner);

      return inner.length === 0;
    });

    if (matches.length !== 1) {
      errors.push(`${path}: matches ${matches.length} oneOf options`);
    }
  }

  if (Array.isArray(schema["anyOf"])) {
    const matches = (schema["anyOf"] as Schema[]).some((option) => {
      const inner: string[] = [];
      validate(root, option, value, path, inner);

      return inner.length === 0;
    });

    if (!matches) {
      errors.push(`${path}: matches no anyOf option`);
    }
  }

  if ("const" in schema && value !== schema["const"]) {
    errors.push(`${path}: expected ${JSON.stringify(schema["const"])}`);
  }

  if (
    Array.isArray(schema["enum"]) &&
    !(schema["enum"] as unknown[]).includes(value)
  ) {
    errors.push(
      `${path}: ${JSON.stringify(value)} is not one of ${JSON.stringify(schema["enum"])}`,
    );
  }

  if (schema["type"] !== undefined) {
    const types: unknown[] = Array.isArray(schema["type"])
      ? schema["type"]
      : [schema["type"]];

    const actual = typeOf(value);

    if (
      !types.includes(actual) &&
      !(actual === "integer" && types.includes("number"))
    ) {
      errors.push(`${path}: expected ${types.join(" | ")}, got ${actual}`);

      return;
    }
  }

  if (typeOf(value) === "object") {
    const object = value as Record<string, unknown>;
    const properties = (schema["properties"] ?? {}) as Record<string, Schema>;

    for (const key of (schema["required"] ?? []) as string[]) {
      if (!(key in object)) {
        errors.push(`${path}: missing ${key}`);
      }
    }

    for (const [key, item] of Object.entries(object)) {
      const additional = schema["additionalProperties"];

      if (properties[key]) {
        validate(root, properties[key], item, `${path}.${key}`, errors);
      } else if (additional === false) {
        errors.push(`${path}: unexpected ${key}`);
      } else if (typeof additional === "object" && additional !== null) {
        validate(root, additional as Schema, item, `${path}.${key}`, errors);
      }
    }
  }

  if (Array.isArray(value) && schema["items"]) {
    for (const [index, item] of value.entries()) {
      validate(
        root,
        schema["items"] as Schema,
        item,
        `${path}[${index}]`,
        errors,
      );
    }
  }
}

async function errorsFor(name: string, value: unknown): Promise<string[]> {
  const schema = await load(name);
  const errors: string[] = [];
  validate(schema, schema, value, "$", errors);

  return errors;
}

describe("shipped JSON Schemas", () => {
  it("have an $id matching their file and are referenced by the code", async () => {
    // error-codes.json is the raise-code catalog, not a JSON Schema.
    const files = (await readdir(SCHEMAS)).filter(
      (file) => file.endsWith(".json") && file !== "error-codes.json",
    );

    expect(files.toSorted((a, b) => a.localeCompare(b))).toEqual([
      "ai-message-v1.json",
      "ai-message-v2.json",
      "cli-commands-v2.json",
      "cli-result-v3.json",
      "config-actions-v1.json",
      "config-functions-v1.json",
      "config-policies-v1.json",
      "config-v1.json",
      "design-v1.json",
      "doctor-report-v1.json",
      "events-v1.json",
      "record-actions-v1.json",
      "snapshot-v2.json",
      "snapshot-v3.json",
      "spec-manifest-v1.json",
    ]);

    for (const file of files) {
      expect((await load(file))["$id"]).toBe(
        `https://unpkg.com/better-supabase/schemas/${file}`,
      );
    }
  });

  it("describe the command tree that --help --json prints", async () => {
    const root = await run(["--help", "--json"]);

    expect(root.code).toBe(0);
    expect(
      await errorsFor("cli-commands-v2.json", JSON.parse(root.stdout)),
    ).toEqual([]);

    const gen = JSON.parse((await run(["gen", "--help", "--json"])).stdout);

    expect(await errorsFor("cli-commands-v2.json", gen)).toEqual([]);
    expect(
      gen.commands.map((command: { name: string }) => command.name),
    ).toEqual(["gen"]);
  });

  it.each([
    [["--version", "--json"], 0, "success"],
    [["gen", "--chek", "--json"], 2, "error"],
    [["gne", "--json"], 2, "error"],
    [["skills", "list", "--json"], 0, "success"],
    [["blocks", "list", "--installed", "--json"], 0, "success"],
    [["blocks", "view", "--sql", "mfa", "--json"], 0, "success"],
    [["blocks", "view", "--sql", "--json"], 2, "action_required"],
    [["blocks", "view", "--sql", "nope", "--json"], 2, "error"],
    [["--json"], 2, "error"],
    [["blocks", "--json"], 2, "error"],
  ])("describe the result of %j", async (argv, code, status) => {
    const result = await run(argv);
    const envelope = resultDoc(result);

    expect(result.code).toBe(code);
    expect(envelope.status).toBe(status);
    expect(await errorsFor("cli-result-v3.json", envelope)).toEqual([]);
  });

  it("keeps a command's warnings in the --json document", async () => {
    const hello = defineCliCommand({
      meta: { name: "hello", description: "Says hello" },
      args: {},
      run: () =>
        Promise.resolve({
          code: 0,
          data: {},
          warnings: ["the config is stale"],
        }),
    });

    const result = await createCli({ commands: { hello } }).run([
      "hello",
      "--json",
    ]);

    const envelope = JSON.parse(result.stdout) as Record<string, unknown>;

    expect(envelope["warnings"]).toEqual(["the config is stale"]);
    expect(await errorsFor("cli-result-v3.json", envelope)).toEqual([]);
  });

  describe("in a project", () => {
    let dir = "";
    let workspace = "";

    const snapshot = fileURLToPath(
      new URL("fixtures/module-snapshot.json", import.meta.url),
    );

    beforeAll(async () => {
      dir = await mkdtemp(join(tmpdir(), "better-supabase-schemas-"));
      await writeFile(
        join(dir, "package.json"),
        JSON.stringify({ name: "app", dependencies: { next: "16.0.0" } }),
      );
      await writeFile(join(dir, "better-supabase.config.json"), "{}\n");
      workspace = await mkdtemp(join(tmpdir(), "better-supabase-schemas-ws-"));
      await mkdir(join(workspace, "apps/web"), { recursive: true });
      await writeFile(join(workspace, "package.json"), '{"name":"root"}');
      await writeFile(
        join(workspace, "pnpm-workspace.yaml"),
        "packages:\n  - apps/*\n",
      );
      await writeFile(
        join(workspace, "apps/web/package.json"),
        JSON.stringify({ name: "web", dependencies: { next: "16.0.0" } }),
      );
    });

    afterAll(async () => {
      await rm(dir, { recursive: true, force: true });
      await rm(workspace, { recursive: true, force: true });
    });

    it.each([
      [["init", "--dry-run", "--yes"], 0, "success"],
      [["init", "--force", "--agent", "yes"], 2, "action_required"],
      [["init", "--cwd", "WORKSPACE", "--agent", "yes"], 2, "action_required"],
      [["add", "mfa", "--dry-run"], 0, "success"],
      [["add", "--preset", "saas", "--dry-run"], 0, "success"],
      [["add", "--adopt", "audit", "--snapshot", "SNAPSHOT"], 1, "error"],
      [["config", "--preset"], 0, "success"],
      [["blocks", "list", "--preset", "nope"], 2, "error"],
      [["blocks", "list"], 0, "success"],
      [["blocks", "view", "audit"], 0, "success"],
      [["blocks", "search", "audit"], 0, "success"],
      [["skills", "install", "--for", "cursor", "--dry-run"], 0, "success"],
      [["completion", "zsh"], 0, "success"],
      [["gen", "--snapshot", "SNAPSHOT", "--dry-run"], 0, "success"],
      [["spec", "validate"], 1, "error"],
      [["dev", "keys", "--dry-run"], 0, "success"],
      [["doctor", "--snapshot", "SNAPSHOT"], 1, "error"],
      [["config"], 0, "success"],
      [["add", "mfa", "--dry-run"], 0, "success"],
      [["codemod", "read-many", "--dry-run"], 0, "success"],
      [["codemod", "adopt-names", "--dry-run"], 0, "success"],
      [["codemod", "expire-tags", "--dry-run"], 0, "success"],
      [
        ["codemod", "audit-statement", "public.orders", "--dry-run"],
        0,
        "success",
      ],
      [["codes"], 0, "success"],
      [["automations", "list", "--all"], 0, "success"],
      [["blocks", "list", "--preset", "saas"], 0, "success"],
      [["config", "operations"], 0, "success"],
      [["db", "rows"], 0, "success"],
      [["cache", "purge", "--dry-run"], 0, "success"],
    ])("describe the result of %j", async (argv, code, status) => {
      const result = await run(
        [
          ...argv.map(
            (word) =>
              ({ SNAPSHOT: snapshot, WORKSPACE: workspace })[word] ?? word,
          ),
          ...(argv.includes("--cwd") ? [] : ["--cwd", dir]),
          "--json",
        ],
        { cwd: dir },
      );

      const envelope = resultDoc(result);

      expect([result.code, envelope.status]).toEqual([code, status]);
      expect(await errorsFor("cli-result-v3.json", envelope)).toEqual([]);
    });
  });

  it("describe the operations of a project with blocks", async () => {
    const dir = await mkdtemp(join(tmpdir(), "better-supabase-operations-"));

    try {
      await writeFile(
        join(dir, "better-supabase.config.json"),
        JSON.stringify({ blocks: [{ block: "leases" }] }),
      );

      const result = await run([
        "config",
        "operations",
        "--json",
        "--cwd",
        dir,
      ]);

      const { data } = JSON.parse(result.stdout) as {
        readonly data: { readonly operations: readonly unknown[] };
      };

      // tests/setup/cli-data.ts holds each row against the published schema.
      expect(data.operations.length).toBeGreaterThan(0);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("list every CLI error code in the result schema", async () => {
    const schema = (await load("cli-result-v3.json")) as {
      $defs: { envelope: { properties: { code: { enum: string[] } } } };
    };

    expect(schema.$defs.envelope.properties.code.enum).toEqual(
      CLI_ERROR_CODES.map((code) => `CLI.${code.toUpperCase()}`),
    );
  });

  it("describe the fixture snapshot", async () => {
    // The shared fixture is the saved version 3 file `gen --save-snapshot` writes.
    expect(await errorsFor("snapshot-v3.json", fixture)).toEqual([]);

    expect(
      await errorsFor("snapshot-v3.json", await parseSnapshot(fixture)),
    ).toEqual([]);

    const [first] = fixture.extras.tables;

    const broken = {
      ...fixture,
      extras: {
        ...fixture.extras,
        tables: [
          {
            ...first,
            foreignKeys: [
              { name: "fk", onDelete: "explode", onUpdate: "cascade" },
            ],
            extra: 1,
          },
        ],
      },
    };

    expect(await errorsFor("snapshot-v3.json", broken)).toEqual([
      '$.extras.tables[0].foreignKeys[0].onDelete: "explode" is not one of ["no action","restrict","cascade","set null","set default"]',
      "$.extras.tables[0]: unexpected extra",
    ]);
  });

  it("embed the postgrest-typegen metadata schema unchanged", async () => {
    const schema = (await load("snapshot-v3.json")) as {
      $defs: { generator: unknown };
    };

    expect(schema.$defs.generator).toEqual(await generatorJsonSchema());
  });

  it("match the snapshot the examples and type tests generate from", async () => {
    const shared = await readFile(
      new URL("../../../../supabase/snapshot.json", import.meta.url),
      "utf-8",
    );

    expect(JSON.parse(shared)).toEqual(fixture);
  });

  it("describe doctor reports", async () => {
    const snapshot = structuredClone(fixture) as unknown as {
      generator: { tables: { schema: string; rls_enabled: boolean }[] };
    };

    snapshot.generator.tables.find(
      (table) => table.schema === "public",
    )!.rls_enabled = false;

    const context = {
      config: resolveConfig({}, "/project"),
      snapshot: snapshot as unknown as Snapshot,
      configToml: makeSupabaseConfig({
        path: "supabase/config.toml",
        dir: "supabase",
        text: "[auth]\njwt_expiry = 7200\n",
        document: parseToml("[auth]\njwt_expiry = 7200\n"),
        parser: "smol-toml" as const,
        format: "toml",
      }),
      envFiles: [{ path: ".env", text: "SUPABASE_SECRET_KEY=x\n" }],
      gitignore: "",
      sources: [],
    };

    const findings = await runRules(
      context,
      RULES.filter((rule) => rule.code !== "BS303"),
    );

    expect(findings.length).toBeGreaterThan(2);

    // A check that did not finish carries its `incomplete` object (BS252).
    const partial = await runRules(context, [
      {
        code: "BS427",
        severity: "warning",
        title: "Partial",
        description: "Stops early.",
        check: () => [
          {
            message: "checked 3 of 5",
            incomplete: {
              check: "BS427",
              reason: "time-limit",
              checked: 3,
              total: 5,
            },
          },
        ],
      },
    ]);

    const report = JSON.parse(
      formatReport([...findings, ...partial], {
        format: "json",
        rules: RULES,
        version: "0.0.0",
        fallbackFile: "package.json",
      }),
    ) as unknown;

    expect(await errorsFor("doctor-report-v1.json", report)).toEqual([]);
    expect(report).toMatchObject({ summary: { incomplete: 1 } });
  });

  it("describe the config actions and policies listings", async () => {
    expect(
      await errorsFor("config-actions-v1.json", {
        version: 1,
        actions: [
          {
            kind: "bucket",
            name: "logos",
            action: "read",
            key: null,
            source: "default",
          },
        ],
      }),
    ).toEqual([]);

    expect(
      await errorsFor("config-functions-v1.json", {
        version: 1,
        counts: {
          public: {
            policy: 0,
            trigger: 1,
            "app RPC": 2,
            "service only": 0,
            unreferenced: 0,
          },
        },
        functions: [
          {
            schema: "public",
            name: "my_rpc",
            signature: "tenant uuid",
            caller: "app RPC",
          },
        ],
      }),
    ).toEqual([]);

    expect(
      await errorsFor("config-policies-v1.json", {
        version: 1,
        policies: [
          {
            schema: "public",
            table: "items",
            operation: "read",
            name: "bsb_access_items_read",
            key: "items.read",
            tenantColumn: "tenant_id",
            actorGuard: false,
          },
        ],
      }),
    ).toEqual([]);
  });

  it("describe a full config", async () => {
    const config = {
      $schema: "https://unpkg.com/better-supabase/schemas/config-v1.json",
      database: {
        source: { snapshot: "supabase/snapshot.json" },
        schemas: ["public"],
      },
      gen: {
        casing: "camel",
        file: "src/lib/supabase/generated.ts",
        postgrestVersion: "13",
        tables: { audit_logs: { serviceRole: true } },
      },
      tooling: {
        doctor: { ignore: ["BS204"], strict: true, sources: ["app/**/*.tsx"] },
      },
      api: {
        specs: {
          entry: "src/lib/api.ts",
          outputs: [
            { format: "openapi", version: "3.2", ui: "scalar" },
            { format: "asyncapi", file: "asyncapi.yaml", overlays: ["o.yaml"] },
          ],
          failOn: "warning",
        },
      },
    };

    expect(await errorsFor("config-v1.json", config)).toEqual([]);
    expect(
      await errorsFor("config-v1.json", {
        ...config,
        gen: { ...config.gen, casing: "kebab" },
      }),
    ).toHaveLength(1);
  });

  it("describe the CLI keys and the environment blocks", async () => {
    const config = {
      gen: { tasks: ["types", "sql", "spec"], watchInterval: 1000 },
      tooling: {
        env: { file: ".env.development.local", prefix: "NEXT_PUBLIC_" },
        doctor: { only: ["BS100"], format: "sarif", file: "doctor.sarif" },
        skills: { agents: ["cursor"] },
        keys: { file: "supabase/keys.json" },
      },
      adapters: ["next", "client"],
      api: { specs: { manifest: "spec-manifest.json" } },
      $env: { staging: { tooling: { doctor: { strict: true } } } },
      $ci: { gen: { tasks: ["types"] } },
    };

    expect(await errorsFor("config-v1.json", config)).toEqual([]);
    expect(
      await errorsFor("config-v1.json", { $ci: { gen: { tasks: ["lint"] } } }),
    ).toHaveLength(1);
    expect(
      await errorsFor("config-v1.json", { $env: { staging: { $ci: {} } } }),
    ).toHaveLength(1);
  });

  it("describe the spec diagnostics manifest", async () => {
    const manifest = buildManifest(
      [
        {
          format: "openapi",
          version: "3.1",
          pin: "3.1.2",
          path: "openapi.json",
          sha256: "0".repeat(64),
          status: "written",
          cached: false,
          diagnostics: [
            {
              code: "preview-version",
              severity: "warning",
              message: "m",
              pointer: "/",
            },
          ],
        },
      ],
      "error",
      true,
    );

    expect(manifest.summary).toEqual({ error: 0, warning: 1, info: 0 });
    expect(await errorsFor("spec-manifest-v1.json", manifest)).toEqual([]);
    expect(
      await errorsFor("spec-manifest-v1.json", { ...manifest, failOn: "loud" }),
    ).toHaveLength(1);
  });
});
