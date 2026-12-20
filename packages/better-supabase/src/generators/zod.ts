import type {
  GeneratedFile,
  Generator,
  GeneratorInput,
} from "../config/index.ts";
import type { FieldOptions, FieldSpec } from "../core/table-json-schema.ts";
import type {
  ExtraSchemas,
  FieldDocs,
  FieldPlan,
  ResultSchema,
  ScalarKind,
} from "./kit.ts";

import { VERSION } from "../core/version.ts";
import {
  extraKinds,
  extraSchemas,
  fieldDocs,
  fieldMetaLines,
  fieldSpec,
  fieldsFor,
  HEADER,
  objectType,
  optionalLine,
  parseImport,
  propertyKey,
  relativeImport,
  resultType,
  rowType,
  schemaName,
  siblingPath,
  tableDocs,
  tableEntries,
  temporalGuardImport,
  variantsFor,
  variantTitle,
} from "./kit.ts";

export interface ZodGeneratorOptions {
  /** Output path relative to the project root. Defaults to `<output>.zod.ts`. */
  readonly output?: string;
  /**
   * Install these schemas as the schema's `validation`, so writes are checked.
   * Only one configured generator may; set `false` on the others. Defaults to
   * `true`.
   */
  readonly validators?: boolean;
  /**
   * Schemas for typed jsonb columns: `{ 'customers.metadata':
   * './schemas.ts#metadata' }`.
   */
  readonly json?: Readonly<Record<string, string>>;
  /**
   * `classic` (the default) imports `zod` and chains methods; `mini` imports
   * `zod/mini` and uses its functional API (`z.nullable(...)`, `.check(...)`),
   * which tree-shakes to a smaller bundle. Both need zod 4.
   */
  readonly flavor?: ZodFlavor;
  /**
   * Emit one module per table (`zod/<table>.ts`) and per block
   * (`zod/blocks/<block>.ts`) alongside the aggregate entry that re-exports
   * every schema and `validators`. Defaults to `false`.
   */
  readonly split?: boolean;
  /**
   * Also export `fieldMeta`: a label, a required flag, enum options and bounds
   * for each writable field, for building forms.
   */
  readonly fieldMeta?: boolean;
}

export type ZodFlavor = "classic" | "mini";

function scalar(kind: ScalarKind): string {
  switch (kind.kind) {
    case "uuid": {
      return "z.guid()";
    }

    case "string": {
      return "z.string()";
    }

    case "integer": {
      return "z.int()";
    }

    case "number": {
      return "z.number()";
    }

    case "boolean": {
      return "z.boolean()";
    }

    case "datetime": {
      return "z.iso.datetime({ offset: true })";
    }

    case "date": {
      return "z.iso.date()";
    }

    case "instant": {
      return "z.custom<Temporal.Instant>(isInstant)";
    }

    case "plainDate": {
      return "z.custom<Temporal.PlainDate>(isPlainDate)";
    }

    case "plainDateTime": {
      return "z.custom<Temporal.PlainDateTime>(isPlainDateTime)";
    }

    case "bigint": {
      return "z.bigint()";
    }

    case "json": {
      return "z.json()";
    }

    case "enum": {
      return `z.enum([${kind.values.map((value) => JSON.stringify(value)).join(", ")}])`;
    }

    case "unknown": {
      return "z.unknown()";
    }

    default: {
      const exhaustive: never = kind;

      return exhaustive;
    }
  }
}

function bounds(docs: FieldDocs, flavor: ZodFlavor): string {
  if (flavor === "mini") {
    const checks = [
      docs.minimum === undefined ? "" : `z.gte(${docs.minimum})`,
      docs.exclusiveMinimum === undefined
        ? ""
        : `z.gt(${docs.exclusiveMinimum})`,
      docs.maximum === undefined ? "" : `z.lte(${docs.maximum})`,
      docs.exclusiveMaximum === undefined
        ? ""
        : `z.lt(${docs.exclusiveMaximum})`,
      docs.minLength === undefined ? "" : `z.minLength(${docs.minLength})`,
      docs.maxLength === undefined ? "" : `z.maxLength(${docs.maxLength})`,
    ].filter((check) => check !== "");

    return checks.length === 0 ? "" : `.check(${checks.join(", ")})`;
  }

  return [
    docs.minimum === undefined ? "" : `.min(${docs.minimum})`,
    docs.exclusiveMinimum === undefined ? "" : `.gt(${docs.exclusiveMinimum})`,
    docs.maximum === undefined ? "" : `.max(${docs.maximum})`,
    docs.exclusiveMaximum === undefined ? "" : `.lt(${docs.exclusiveMaximum})`,
    docs.minLength === undefined ? "" : `.min(${docs.minLength})`,
    docs.maxLength === undefined ? "" : `.max(${docs.maxLength})`,
  ].join("");
}

/**
 * `.meta({ ... })` (`.check(z.meta({ ... }))` in mini) for the entries that are
 * set, or nothing.
 */
function meta(
  entries: Readonly<Record<string, unknown>>,
  flavor: ZodFlavor,
): string {
  const set = Object.entries(entries).filter(
    ([, value]) => value !== undefined,
  );

  if (set.length === 0) {
    return "";
  }

  const object = `{ ${set.map(([key, value]) => `${key}: ${JSON.stringify(value)}`).join(", ")} }`;

  return flavor === "mini" ? `.check(z.meta(${object}))` : `.meta(${object})`;
}

function field(
  table: string,
  plan: FieldPlan,
  jsonImports: ReadonlyMap<string, string>,
  docs: FieldDocs,
  flavor: ZodFlavor,
): string {
  const imported = jsonImports.get(`${table}.${plan.column.db}`);

  if (
    plan.column.fields &&
    imported === undefined &&
    !plan.customJson &&
    plan.column.storage === undefined
  ) {
    return `  ${propertyKey(plan.name)}: ${specExpr(fieldSpec(plan, docs), flavor)},`;
  }

  const effectiveBounds =
    plan.column.array && plan.column.elementBounds !== undefined
      ? { ...docs, ...plan.column.elementBounds }
      : docs;

  const expr =
    imported ??
    (plan.customJson
      ? `z.custom<NonNullable<RowOf<'${table}'>['${plan.name}']>>((value) => value !== undefined)`
      : plan.column.storage === undefined
        ? `${scalar(plan.scalar)}${bounds(effectiveBounds, flavor)}`
        : `(z.string() as unknown as ${typeName(flavor)}<${rowType(table, plan)}>)`);

  return `  ${propertyKey(plan.name)}: ${wrap(
    expr,
    {
      array: plan.column.array === true,
      ...(plan.column.elementNotNull === undefined
        ? {}
        : { elementNotNull: plan.column.elementNotNull }),
      nullable: plan.nullable,
      optional: plan.optional,
      ...docs,
    },
    flavor,
  )},`;
}

/** `expr` as an array, nullable, documented and optional, as `spec` says. */
function wrap(expr: string, spec: FieldOptions, flavor: ZodFlavor): string {
  const mini = flavor === "mini";

  const item =
    spec.array && spec.elementNotNull === false
      ? mini
        ? `z.nullable(${expr})`
        : `${expr}.nullable()`
      : expr;

  let out = spec.array ? `z.array(${item})` : expr;

  if (spec.nullable) {
    out = mini ? `z.nullable(${out})` : `${out}.nullable()`;
  }

  out += meta(
    { description: spec.description, examples: spec.examples },
    flavor,
  );

  if (spec.optional) {
    out = mini ? `z.exactOptional(${out})` : `${out}.exactOptional()`;
  }

  return out;
}

function specExpr(spec: FieldSpec, flavor: ZodFlavor): string {
  if (spec.kind === "object") {
    const entries = Object.entries(spec.fields)
      .map(
        ([name, field]) => `${propertyKey(name)}: ${specExpr(field, flavor)}`,
      )
      .join(", ");

    return wrap(`z.object({ ${entries} })`, spec, flavor);
  }

  const specBounds =
    spec.array && spec.elementBounds !== undefined
      ? { ...spec, ...spec.elementBounds }
      : spec;

  return wrap(
    spec.kind === "custom"
      ? "z.unknown()"
      : `${scalar(spec)}${bounds(specBounds, flavor)}`,
    spec,
    flavor,
  );
}

function resultExpr(
  result: ResultSchema,
  rows: ReadonlySet<string>,
  flavor: ZodFlavor,
): string | undefined {
  const mini = flavor === "mini";

  if (result.of.kind === "row") {
    if (!rows.has(result.of.table)) {
      return undefined;
    }

    const row = schemaName(result.of.table, "Row");

    if (result.set) {
      return `z.array(${row})`;
    }

    return mini ? `z.nullable(${row})` : `${row}.nullable()`;
  }

  if (result.of.kind === "fields") {
    const object = specExpr(
      { kind: "object", fields: result.of.fields },
      flavor,
    );

    const item = result.nullable
      ? mini
        ? `z.nullable(${object})`
        : `${object}.nullable()`
      : object;

    return result.set ? `z.array(${item})` : item;
  }

  const item = scalar(result.of.scalar);
  const nullable = mini ? `z.nullable(${item})` : `${item}.nullable()`;

  if (result.set) {
    return `z.array(${result.nullable ? nullable : item})`;
  }

  return result.nullable ? nullable : item;
}

function extraLines(
  input: GeneratorInput,
  extras: ExtraSchemas,
  flavor: ZodFlavor,
): string[] {
  const lines: string[] = [];

  for (const schema of extras.inputs) {
    lines.push("", `export const ${schema.name} = z.object({`);

    for (const [name, spec] of Object.entries(schema.fields)) {
      lines.push(`  ${propertyKey(name)}: ${specExpr(spec, flavor)},`);
    }

    lines.push(
      `})${meta({ title: schema.title }, flavor)} satisfies ${typeName(flavor)}<${objectType(schema)}>;`,
    );
  }

  const rows = new Set(Object.keys(input.meta.tables));

  for (const result of extras.results) {
    const expr = resultExpr(result, rows, flavor);

    if (expr !== undefined) {
      lines.push(
        "",
        `export const ${result.name}: ${typeName(flavor)}<${resultType(result)}> = ${expr};`,
      );
    }
  }

  return lines;
}

function typeName(flavor: ZodFlavor): string {
  return flavor === "mini" ? "z.ZodMiniType" : "z.ZodType";
}

/**
 * Zod 4 schemas for every table's Row, Insert and Update shape, for `zod` or,
 * with `flavor: 'mini'`, `zod/mini`.
 */
export function zod(options: ZodGeneratorOptions = {}): Generator {
  const flavor = options.flavor ?? "classic";

  return {
    apiVersion: 3,
    version: VERSION,
    options,
    pure: true,
    provides: options.validators === false ? [] : ["validators"],
    workerSafe: true,
    module: { specifier: "better-supabase/generators/zod", export: "zod" },
    name: "zod",
    generate(input: GeneratorInput): GeneratedFile[] {
      const path = options.output ?? siblingPath(input.config.output, "zod.ts");
      const imports = new Map<string, string[]>();
      const jsonImports = new Map<string, string>();

      const tableNames = new Map(
        Object.values(input.meta.tables).map((t) => [t.name, t.key]),
      );

      for (const [key, spec] of Object.entries(options.json ?? {})) {
        const [tableName, column] = key.split(".");
        const { from, name } = parseImport(spec);

        const specifier = from.startsWith(".")
          ? relativeImport(path, from)
          : from;

        imports.set(specifier, [...(imports.get(specifier) ?? []), name]);
        jsonImports.set(
          `${tableNames.get(tableName ?? "") ?? tableName}.${column}`,
          name,
        );
      }

      const extras = extraSchemas(input);
      const kinds = extraKinds(extras);

      const dirOf = (filePath: string): string => {
        const slash = filePath.lastIndexOf("/");

        return slash === -1 ? "" : filePath.slice(0, slash);
      };

      const joinPath = (dir: string, tail: string): string =>
        dir === "" ? tail : `${dir}/${tail}`;

      const kebabSlug = (value: string): string =>
        value
          .replaceAll(/([a-z0-9])([A-Z])/g, "$1-$2")
          .replaceAll(/[^A-Za-z0-9]+/g, "-")
          .replaceAll(/^-|-$/g, "")
          .toLowerCase();

      const zodImport =
        flavor === "mini"
          ? 'import { z } from "zod/mini";'
          : 'import { z } from "zod";';

      const emitTableBody = (
        key: string,
        table: (typeof input.meta.tables)[string],
      ): { lines: string[]; exports: string[]; writable: boolean } => {
        const tableLines: string[] = [];
        const variants = variantsFor(table);
        const docs = tableDocs(input, table);
        const exported: string[] = [];

        for (const variant of variants) {
          const name = schemaName(key, variant);
          exported.push(name);
          tableLines.push(`export const ${name} = z.object({`);

          for (const plan of fieldsFor(table, variant, input)) {
            tableLines.push(
              field(key, plan, jsonImports, fieldDocs(docs, plan), flavor),
            );
          }

          tableLines.push(
            `})${docs ? meta({ title: variantTitle(docs, variant), description: docs.description }, flavor) : ""} satisfies ${typeName(flavor)}<${variant}Of<'${key}'>>;`,
          );
        }

        return {
          lines: tableLines,
          exports: exported,
          writable: variants.includes("Insert"),
        };
      };

      if (options.split === true) {
        const baseDir = dirOf(path);
        const splitDir = joinPath(baseDir, "zod");
        const splitFiles: GeneratedFile[] = [];

        const aggregateLines: string[] = [
          HEADER,
          ...(extras.inputs.some((s) => s.block === undefined) ||
          extras.results.length > 0
            ? [zodImport]
            : []),
          ...optionalLine(temporalGuardImport(input, kinds)),
          ...(kinds.includes("json")
            ? [
                "",
                `import type { Json } from ${JSON.stringify(relativeImport(path, input.config.output))};`,
              ]
            : []),
        ];

        const tableValidators: string[] = [];
        const validatorTypes: string[] = [];
        const tableCounts = new Map<string, number>();

        for (const [, table] of tableEntries(input)) {
          tableCounts.set(table.name, (tableCounts.get(table.name) ?? 0) + 1);
        }

        for (const [key, table] of tableEntries(input)) {
          const slug = kebabSlug(
            (tableCounts.get(table.name) ?? 0) > 1
              ? `${table.schema}_${table.name}`
              : table.name,
          );

          const tablePath = joinPath(splitDir, `${slug}.ts`);
          const built = emitTableBody(key, table);
          const tableImports: string[] = [];

          for (const [from, names] of imports) {
            const used = names.filter((name) =>
              built.lines.some((line) => line.includes(name)),
            );

            if (used.length > 0) {
              const target =
                from.startsWith(".") && options.json
                  ? relativeImport(
                      tablePath,
                      parseImport(
                        Object.values(options.json).find((spec) =>
                          spec.endsWith(`#${used[0]}`),
                        ) ?? from,
                      ).from,
                    )
                  : from;

              tableImports.push(
                `import { ${[...new Set(used)].toSorted().join(", ")} } from ${JSON.stringify(target)};`,
              );
            }
          }

          splitFiles.push({
            path: tablePath,
            contents: [
              HEADER,
              zodImport,
              "",
              `import type { InsertOf, RowOf, UpdateOf } from ${JSON.stringify(relativeImport(tablePath, input.config.output))};`,
              ...tableImports,
              "",
              ...built.lines,
              "",
            ].join("\n"),
          });

          const rel = relativeImport(path, tablePath);
          aggregateLines.push(
            `import { ${built.exports.join(", ")} } from ${JSON.stringify(rel)};`,
            `export { ${built.exports.join(", ")} } from ${JSON.stringify(rel)};`,
          );

          if (built.writable) {
            const insert = schemaName(key, "Insert");
            const update = schemaName(key, "Update");
            tableValidators.push(
              `  ${propertyKey(key)}: { insert: ${insert}, update: ${update} },`,
            );
            validatorTypes.push(
              `  readonly ${propertyKey(key)}: { readonly insert: typeof ${insert}; readonly update: typeof ${update} };`,
            );
          }
        }

        const blocksByName = new Map<
          string,
          ExtraSchemas["inputs"][number][]
        >();

        const nonBlockInputs: ExtraSchemas["inputs"][number][] = [];

        for (const schema of extras.inputs) {
          if (schema.block === undefined) {
            nonBlockInputs.push(schema);
          } else {
            const list = blocksByName.get(schema.block) ?? [];
            list.push(schema);
            blocksByName.set(schema.block, list);
          }
        }

        for (const [blockName, blockSchemas] of blocksByName) {
          const blockPath = joinPath(
            splitDir,
            `blocks/${kebabSlug(blockName)}.ts`,
          );

          const blockExtras: ExtraSchemas = {
            inputs: blockSchemas,
            results: [],
          };

          const blockKinds = extraKinds(blockExtras);

          splitFiles.push({
            path: blockPath,
            contents: [
              HEADER,
              zodImport,
              ...optionalLine(temporalGuardImport(input, blockKinds)),
              ...(blockKinds.includes("json")
                ? [
                    "",
                    `import type { Json } from ${JSON.stringify(relativeImport(blockPath, input.config.output))};`,
                  ]
                : []),
              ...extraLines(input, blockExtras, flavor),
              "",
            ].join("\n"),
          });

          const rel = relativeImport(path, blockPath);
          aggregateLines.push(
            `export { ${blockSchemas.map((s) => s.name).join(", ")} } from ${JSON.stringify(rel)};`,
          );
        }

        aggregateLines.push(
          "",
          "/** Write validators; the generated schema installs them through `validation`. */",
          "export const validators: {",
          ...validatorTypes,
          "} = {",
          ...tableValidators,
          "};",
          ...extraLines(
            input,
            { inputs: nonBlockInputs, results: extras.results },
            flavor,
          ),
          ...(options.fieldMeta ? fieldMetaLines(input, extras) : []),
          "",
        );

        return [{ path, contents: aggregateLines.join("\n") }, ...splitFiles];
      }

      const lines = [
        HEADER,
        zodImport,
        ...optionalLine(temporalGuardImport(input, kinds)),
        "",
        `import type { InsertOf, ${kinds.includes("json") ? "Json, " : ""}RowOf, UpdateOf } from ${JSON.stringify(relativeImport(path, input.config.output))};`,
      ];

      for (const [from, names] of imports) {
        lines.push(
          `import { ${[...new Set(names)].toSorted().join(", ")} } from ${JSON.stringify(from)};`,
        );
      }

      const validators: string[] = [];

      for (const [key, table] of tableEntries(input)) {
        lines.push("");
        const built = emitTableBody(key, table);
        lines.push(...built.lines);

        if (built.writable) {
          validators.push(
            `  ${propertyKey(key)}: { insert: ${schemaName(key, "Insert")}, update: ${schemaName(key, "Update")} },`,
          );
        }
      }

      lines.push(
        "",
        "/** Write validators; the generated schema installs them through `validation`. */",
        "export const validators: {",
      );

      for (const [key, table] of tableEntries(input)) {
        if (!variantsFor(table).includes("Insert")) {
          continue;
        }

        lines.push(
          `  readonly ${propertyKey(key)}: { readonly insert: typeof ${schemaName(key, "Insert")}; readonly update: typeof ${schemaName(key, "Update")} };`,
        );
      }

      lines.push(
        "} = {",
        ...validators,
        "};",
        ...extraLines(input, extras, flavor),
        ...(options.fieldMeta ? fieldMetaLines(input, extras) : []),
        "",
      );

      return [{ path, contents: lines.join("\n") }];
    },
  };
}
