import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { Snapshot } from "../../../src/cli/introspect/types.ts";
import type {
  Generator,
  GeneratorInput,
  GeneratorSourceKind,
} from "../../../src/config/index.ts";

import { setCacheEnabled } from "../../../src/cli/cache/store.ts";
import { createLog } from "../../../src/cli/core/log.ts";
import { runMetadataGen } from "../../../src/cli/gen/metadata.ts";
import { buildModel } from "../../../src/cli/gen/model.ts";
import { render } from "../../../src/cli/gen/render.ts";
import { runGen } from "../../../src/cli/gen/run.ts";
import { runGenerators } from "../../../src/cli/generators/run.ts";
import { runJob } from "../../../src/cli/generators/worker.ts";
import { METADATA_GAPS } from "../../../src/cli/introspect/from-metadata.ts";
import { resolveConfig } from "../../../src/config/resolve.ts";
import { tableSchema as tableSchemaObject } from "../../../src/core/table-schema-object.ts";
import { tableSchema } from "../../../src/core/table-schema.ts";
import { fieldSpec, fieldsFor } from "../../../src/generators/index.ts";
import { toJsonSchema } from "../../../src/generators/json-schema.ts";
import { standardSchema } from "../../../src/generators/standard-schema.ts";
import { valibot } from "../../../src/generators/valibot.ts";
import { zod } from "../../../src/generators/zod.ts";

function domainArraySnapshot(withDomainMetadata: boolean): Snapshot {
  return {
    version: 3,
    schemas: ["public"],
    generator: {
      version: 1,
      schemas: [{ id: 1, name: "public", owner: "postgres" }],
      tables: [
        {
          id: 100,
          schema: "public",
          name: "metrics",
          rls_enabled: true,
          rls_forced: false,
          replica_identity: "DEFAULT",
          bytes: 0,
          size: "0 bytes",
          live_rows_estimate: 0,
          dead_rows_estimate: 0,
          comment: null,
        },
      ],
      views: [],
      foreignTables: [],
      materializedViews: [],
      primaryKeys: [
        { schema: "public", table_name: "metrics", name: "id", table_id: 100 },
      ],
      relationships: [],
      columns: [
        {
          table_id: 100,
          schema: "public",
          table: "metrics",
          id: "100.1",
          ordinal_position: 1,
          name: "id",
          default_value: null,
          data_type: "uuid",
          format: "uuid",
          type_schema: "pg_catalog",
          domain: null,
          is_identity: false,
          identity_generation: null,
          is_generated: false,
          is_nullable: false,
          is_updatable: true,
          is_unique: true,
          enums: [],
          check: null,
          comment: null,
        },
        {
          table_id: 100,
          schema: "public",
          table: "metrics",
          id: "100.2",
          ordinal_position: 2,
          name: "nullable_arr_non_null_items",
          default_value: null,
          data_type: "ARRAY",
          format: "_int4",
          type_schema: "pg_catalog",
          domain: { schema: "public", name: "positive_int" },
          is_identity: false,
          identity_generation: null,
          is_generated: false,
          is_nullable: true,
          is_updatable: true,
          is_unique: false,
          enums: [],
          check: null,
          comment: null,
        },
        {
          table_id: 100,
          schema: "public",
          table: "metrics",
          id: "100.3",
          ordinal_position: 3,
          name: "non_null_arr_nullable_items",
          default_value: null,
          data_type: "ARRAY",
          format: "_int4",
          type_schema: "pg_catalog",
          domain: { schema: "public", name: "maybe_positive_int" },
          is_identity: false,
          identity_generation: null,
          is_generated: false,
          is_nullable: false,
          is_updatable: true,
          is_unique: false,
          enums: [],
          check: null,
          comment: null,
        },
      ],
      types: [
        {
          id: 23,
          name: "int4",
          schema: "pg_catalog",
          format: "int4",
          enums: [],
          attributes: [],
          comment: null,
          type_relation_id: null,
        },
        {
          id: 1007,
          name: "_int4",
          schema: "pg_catalog",
          format: "_int4",
          enums: [],
          attributes: [],
          comment: null,
          type_relation_id: null,
        },
        {
          id: 2001,
          name: "positive_int",
          schema: "public",
          format: "positive_int",
          enums: [],
          attributes: [],
          comment: null,
          type_relation_id: null,
          base_type_id: 23,
        },
        {
          id: 2003,
          name: "maybe_positive_int",
          schema: "public",
          format: "maybe_positive_int",
          enums: [],
          attributes: [],
          comment: null,
          type_relation_id: null,
          base_type_id: 23,
        },
      ],
      functions: [],
    },
    extras: {
      ...(withDomainMetadata ? {} : { fromMetadata: true }),
      tables: [
        {
          id: 100,
          schema: "public",
          name: "metrics",
          primaryKey: ["id"],
          uniques: [],
          foreignKeys: [],
          checks: [],
          indexes: [],
          policies: [],
          triggers: [],
          grants: [],
        },
      ],
      buckets: [],
      realtime: [],
      ...(withDomainMetadata
        ? {
            domains: [
              {
                schema: "public",
                name: "positive_int",
                notNull: true,
                checks: ["CHECK (VALUE > 0)"],
              },
              {
                schema: "public",
                name: "maybe_positive_int",
                notNull: false,
                checks: ["CHECK (VALUE > 0)"],
              },
            ],
          }
        : {}),
    },
  };
}

describe("generator provenance across live, snapshot, metadata, workers and cache", () => {
  let root = "";

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-provenance-"));
    setCacheEnabled(true);
  });

  afterEach(async () => {
    setCacheEnabled(false);
    await rm(root, { recursive: true, force: true });
  });

  it("passes live, snapshot and metadata provenance through runGen, runMetadataGen, workers and cache hits", async () => {
    const observed: {
      readonly source: GeneratorSourceKind;
      readonly unavailable: readonly string[];
    }[] = [];

    const probeGenerator = (outPath: string): Generator => ({
      apiVersion: 3,
      name: "provenance-probe",
      version: "1.0.0",
      pure: true,
      generate(input: GeneratorInput) {
        observed.push({
          source: input.provenance.source,
          unavailable: [...input.provenance.unavailable],
        });

        return [{ path: outPath, contents: JSON.stringify(input.provenance) }];
      },
    });

    const snap = domainArraySnapshot(true);
    const snapPath = join(root, "supabase/snapshot.json");
    const metaPath = join(root, "supabase/metadata.json");
    await mkdir(join(root, "supabase"), { recursive: true });
    await writeFile(snapPath, JSON.stringify(snap));
    await writeFile(metaPath, JSON.stringify(snap.generator));

    // 1. Live provenance via runGen (source: "live").
    const liveConfig = resolveConfig(
      { gen: { generators: [probeGenerator("src/provenance.json")] } },
      root,
    );

    const liveResult = await runGen({
      config: liveConfig,
      env: {},
      check: false,
      snapshot: snap,
      source: "live",
    });

    expect(liveResult.code).toBe(0);

    const liveJson = JSON.parse(
      await readFile(join(root, "src/provenance.json"), "utf-8"),
    ) as { source: string; unavailable: string[] };

    expect(liveJson).toEqual({ source: "live", unavailable: [] });

    // Cache hit for identical live input keeps live provenance without re-invoking generator.
    const countAfterLive = observed.length;

    const liveCached = await runGen({
      config: liveConfig,
      env: {},
      check: false,
      snapshot: snap,
      source: "live",
    });

    expect(liveCached.code).toBe(0);
    expect(observed).toHaveLength(countAfterLive);

    // 2. Snapshot file provenance via runGen (reads supabase/snapshot.json -> source: "snapshot").
    const snapResult = await runGen({
      config: liveConfig,
      env: {},
      check: false,
      snapshotPath: "supabase/snapshot.json",
    });

    expect(snapResult.code).toBe(0);

    const snapJson = JSON.parse(
      await readFile(join(root, "src/provenance.json"), "utf-8"),
    ) as { source: string; unavailable: string[] };

    expect(snapJson).toEqual({ source: "snapshot", unavailable: [] });
    expect(observed).toHaveLength(countAfterLive + 1);

    // 3. Metadata provenance via runMetadataGen (--metadata -> source: "metadata" + METADATA_GAPS).
    const metaOutDir = join(root, "meta-out");

    const silentIo = { stdout: () => {}, stderr: () => {} };

    const metaResult = await runMetadataGen({
      config: liveConfig,
      env: {},
      cwd: root,
      io: silentIo,
      log: createLog({ write: () => {}, paint: (_c, t) => t, debug: false }),
      metadata: "supabase/metadata.json",
      out: metaOutDir,
      check: false,
    });

    expect(metaResult.code).toBe(0);

    const metaJson = JSON.parse(
      await readFile(join(root, "src/provenance.json"), "utf-8"),
    ) as { source: string; unavailable: string[] };

    expect(metaJson).toEqual({
      source: "metadata",
      unavailable: [...METADATA_GAPS],
    });

    // 4. Worker-thread path observes identical provenance for live, snapshot and metadata.
    const workerModulePath = join(root, "probe-gen.mjs");
    await writeFile(
      workerModulePath,
      `export function probeGen(opts = {}) {
        return {
          apiVersion: 3,
          name: "worker-probe",
          version: "1.0.0",
          pure: true,
          workerSafe: true,
          module: { specifier: ${JSON.stringify(pathToFileURL(workerModulePath).href)}, export: "probeGen" },
          options: opts,
          generate(input) {
            return [{ path: opts.out ?? "src/worker-prov.json", contents: JSON.stringify(input.provenance) }];
          },
        };
      }\n`,
    );

    const mod = (await import(pathToFileURL(workerModulePath).href)) as {
      probeGen: (opts: { out: string }) => Generator;
    };

    for (const source of ["live", "snapshot", "metadata"] as const) {
      const rendered = await render(
        resolveConfig(
          {
            gen: {
              generators: [mod.probeGen({ out: `src/main-${source}.json` })],
            },
          },
          root,
        ),
        source === "metadata" ? domainArraySnapshot(false) : snap,
        { source },
      );

      const mainFile = rendered.files.find(
        (file) => file.path === `src/main-${source}.json`,
      );

      const expected = {
        source,
        unavailable: source === "metadata" ? [...METADATA_GAPS] : [],
      };

      expect(JSON.parse(mainFile!.contents)).toEqual(expected);

      // Run the exact same generator module through the worker's runJob entry point.
      const input: GeneratorInput = {
        config: liveConfig,
        meta: buildModel(
          source === "metadata" ? domainArraySnapshot(false) : snap,
          liveConfig,
        ).meta,
        model: { tables: [], enums: [], functions: [], blocks: [] },
        introspection: snap.generator,
        extras: (source === "metadata" ? domainArraySnapshot(false) : snap)
          .extras,
        dependencyTypes: [],
        imports: { runtime: "better-supabase" },
        provenance: expected,
      };

      const workerRes = await runJob(
        {
          id: 1,
          name: "worker-probe",
          version: "1.0.0",
          module: {
            specifier: pathToFileURL(workerModulePath).href,
            export: "probeGen",
          },
          options: { out: `src/worker-${source}.json` },
        },
        input,
      );

      expect(workerRes.ok).toBe(true);
      expect(
        JSON.parse(workerRes.ok ? workerRes.files[0]!.contents : "null"),
      ).toEqual(expected);

      // Main-thread runGenerators cache hit preserves exact provenance.
      const runFirst = await runGenerators(
        [mod.probeGen({ out: `src/cached-${source}.json` })],
        input,
        { root, taken: new Set() },
      );

      const runSecond = await runGenerators(
        [mod.probeGen({ out: `src/cached-${source}.json` })],
        input,
        { root, taken: new Set() },
      );

      expect(runSecond.cached).toEqual(["worker-probe"]);
      expect(JSON.parse(runFirst.files[0]!.file.contents)).toEqual(expected);
      expect(JSON.parse(runSecond.files[0]!.file.contents)).toEqual(expected);
    }
  });
});

describe("domain array element constraints propagation", () => {
  it("propagates elementNotNull and elementBounds separately from array nullability into model, validators and JSON Schema", async () => {
    const config = resolveConfig(
      {
        gen: {
          casing: "camel",
          generators: [
            zod({ output: "src/zod.ts" }),
            zod({
              output: "src/zod-mini.ts",
              flavor: "mini",
              validators: false,
            }),
            valibot({ output: "src/valibot.ts", validators: false }),
            standardSchema({ output: "src/standard.ts", validators: false }),
          ],
        },
      },
      "/project",
    );

    const snap = domainArraySnapshot(true);
    const model = buildModel(snap, config);
    const table = model.meta.tables["metrics"]!;

    // 1. Nullable array of non-null constrained domain elements
    const colA = table.columns["nullableArrNonNullItems"]!;

    expect(colA).toMatchObject({
      db: "nullable_arr_non_null_items",
      type: "int4",
      array: true,
      nullable: true,
      elementNotNull: true,
      elementBounds: { exclusiveMinimum: 0 },
    });

    // 2. Non-null array of nullable constrained domain elements
    const colB = table.columns["nonNullArrNullableItems"]!;

    expect(colB).toMatchObject({
      db: "non_null_arr_nullable_items",
      type: "int4",
      array: true,
      elementNotNull: false,
      elementBounds: { exclusiveMinimum: 0 },
    });
    expect(colB.nullable).toBeUndefined();

    // Verify generated TS model types keep element nullability distinct from outer array nullability.
    const modelTable = model.tables[0]!;

    const modelColA = modelTable.columns.find(
      (c) => c.db === "nullable_arr_non_null_items",
    )!;

    const modelColB = modelTable.columns.find(
      (c) => c.db === "non_null_arr_nullable_items",
    )!;

    expect(modelColA.nullable).toBe(true);
    expect(modelColA.tsType).toBe("number[]");
    expect(modelColB.nullable).toBe(false);
    expect(modelColB.tsType).toBe("(number | null)[]");

    // Verify Zod, Zod Mini, Valibot and Standard Schema output.
    const rendered = await render(config, snap, { source: "live" });

    const fileOf = (path: string): string =>
      rendered.files.find((f) => f.path === path)!.contents;

    const zodCode = fileOf("src/zod.ts");

    expect(zodCode).toContain(
      "nullableArrNonNullItems: z.array(z.int().gt(0)).nullable(),",
    );
    expect(zodCode).toContain(
      "nonNullArrNullableItems: z.array(z.int().gt(0).nullable()),",
    );

    const miniCode = fileOf("src/zod-mini.ts");

    expect(miniCode).toContain(
      "nullableArrNonNullItems: z.nullable(z.array(z.int().check(z.gt(0)))),",
    );
    expect(miniCode).toContain(
      "nonNullArrNullableItems: z.array(z.nullable(z.int().check(z.gt(0)))),",
    );

    const valibotCode = fileOf("src/valibot.ts");

    expect(valibotCode).toContain(
      "nullableArrNonNullItems: v.nullable(v.array(v.pipe(v.number(), v.integer(), v.gtValue(0)))),",
    );
    expect(valibotCode).toContain(
      "nonNullArrNullableItems: v.array(v.nullable(v.pipe(v.number(), v.integer(), v.gtValue(0)))),",
    );

    // Verify runtime tableSchema (both flat and object variants) enforces both cases accurately.
    const input: GeneratorInput = {
      config,
      meta: model.meta,
      model: { tables: [], enums: [], functions: [], blocks: [] },
      introspection: snap.generator,
      extras: snap.extras,
      dependencyTypes: [],
      imports: { runtime: "better-supabase" },
      provenance: { source: "live", unavailable: [] },
    };

    const rowFields = Object.fromEntries(
      fieldsFor(table, "Row", input).map((plan) => [
        plan.name,
        fieldSpec(plan, {}),
      ]),
    );

    for (const build of [tableSchema, tableSchemaObject]) {
      const schema = build({ fields: rowFields });

      const check = (value: unknown) =>
        schema["~standard"].validate(value) as { issues?: readonly unknown[] };

      // Valid: nullable array is null; non-null array has null + positive elements.
      expect(
        check({
          id: "00000000-0000-4000-8000-000000000001",
          nullableArrNonNullItems: null,
          nonNullArrNullableItems: [null, 1, 42],
        }).issues,
      ).toBeUndefined();

      // Invalid: nullable array of NOT NULL elements rejects [null].
      expect(
        check({
          id: "00000000-0000-4000-8000-000000000001",
          nullableArrNonNullItems: [null],
          nonNullArrNullableItems: [1],
        }).issues,
      ).toBeDefined();

      // Invalid: nullable array element violates elementBounds (0 is not > 0).
      expect(
        check({
          id: "00000000-0000-4000-8000-000000000001",
          nullableArrNonNullItems: [0],
          nonNullArrNullableItems: [1],
        }).issues,
      ).toBeDefined();

      // Invalid: non-null array of nullable elements rejects null for the array itself.
      expect(
        check({
          id: "00000000-0000-4000-8000-000000000001",
          nullableArrNonNullItems: [1],
          nonNullArrNullableItems: null,
        }).issues,
      ).toBeDefined();

      // Invalid: non-null array of nullable elements still enforces elementBounds on non-null items.
      expect(
        check({
          id: "00000000-0000-4000-8000-000000000001",
          nullableArrNonNullItems: [1],
          nonNullArrNullableItems: [null, 0],
        }).issues,
      ).toBeDefined();
    }

    // Verify JSON Schema output distinguishes both cases cleanly.
    const jsonDoc = toJsonSchema(input) as {
      $defs: Record<string, { properties: Record<string, unknown> }>;
    };

    const rowProps = jsonDoc.$defs["metricsRow"]!.properties;

    expect(rowProps["nullableArrNonNullItems"]).toEqual({
      type: ["array", "null"],
      items: { type: "integer", exclusiveMinimum: 0 },
    });
    expect(rowProps["nonNullArrNullableItems"]).toEqual({
      type: "array",
      items: { type: ["integer", "null"], exclusiveMinimum: 0 },
    });
  });

  it("keeps missing domain metadata explicit instead of guessing element constraints", () => {
    const config = resolveConfig({ gen: { casing: "camel" } }, "/project");

    const model = buildModel(domainArraySnapshot(false), config);
    const table = model.meta.tables["metrics"]!;

    expect(
      table.columns["nullableArrNonNullItems"]!.elementNotNull,
    ).toBeUndefined();
    expect(
      table.columns["nullableArrNonNullItems"]!.elementBounds,
    ).toBeUndefined();
    expect(
      table.columns["nonNullArrNullableItems"]!.elementNotNull,
    ).toBeUndefined();
    expect(
      table.columns["nonNullArrNullableItems"]!.elementBounds,
    ).toBeUndefined();
  });
});
