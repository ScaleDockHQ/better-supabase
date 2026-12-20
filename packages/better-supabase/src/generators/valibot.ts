import type {
  GeneratedFile,
  Generator,
  GeneratorInput,
} from "../config/index.ts";
import type { FieldSpec } from "../core/table-json-schema.ts";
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

export interface ValibotGeneratorOptions {
  /**
   * Output path relative to the project root. Defaults to
   * `<output>.valibot.ts`.
   */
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
   * Also export `fieldMeta`: a label, a required flag, enum options and bounds
   * for each writable field, for building forms.
   */
  readonly fieldMeta?: boolean;
  /**
   * Emit one module per table (`valibot/<table>.ts`) and per block
   * (`valibot/blocks/<block>.ts`) alongside the aggregate entry that re-exports
   * every schema and `validators`. Defaults to `false`.
   */
  readonly split?: boolean;
}

function scalar(kind: ScalarKind): string {
  switch (kind.kind) {
    case "uuid": {
      return "v.pipe(v.string(), v.uuid())";
    }

    case "string": {
      return "v.string()";
    }

    case "integer": {
      return "v.pipe(v.number(), v.integer())";
    }

    case "number": {
      return "v.number()";
    }

    case "boolean": {
      return "v.boolean()";
    }

    case "datetime": {
      return "v.pipe(v.string(), v.isoTimestamp())";
    }

    case "date": {
      return "v.pipe(v.string(), v.isoDate())";
    }

    case "instant": {
      return "v.custom<Temporal.Instant>(isInstant)";
    }

    case "plainDate": {
      return "v.custom<Temporal.PlainDate>(isPlainDate)";
    }

    case "plainDateTime": {
      return "v.custom<Temporal.PlainDateTime>(isPlainDateTime)";
    }

    case "bigint": {
      return "v.bigint()";
    }

    case "json": {
      return "json";
    }

    case "enum": {
      return `v.picklist([${kind.values.map((value) => JSON.stringify(value)).join(", ")}])`;
    }

    case "unknown": {
      return "v.unknown()";
    }

    default: {
      const exhaustive: never = kind;

      return exhaustive;
    }
  }
}

/** `expr` with `actions` appended, flattening an existing top-level `v.pipe`. */
function piped(expr: string, actions: readonly string[]): string {
  if (actions.length === 0) {
    return expr;
  }

  const inner = /^v\.pipe\((.*)\)$/s.exec(expr)?.[1];

  return `v.pipe(${inner ?? expr}, ${actions.join(", ")})`;
}

function boundActions(docs: FieldDocs): string[] {
  return [
    docs.minimum === undefined ? undefined : `v.minValue(${docs.minimum})`,
    docs.exclusiveMinimum === undefined
      ? undefined
      : `v.gtValue(${docs.exclusiveMinimum})`,
    docs.maximum === undefined ? undefined : `v.maxValue(${docs.maximum})`,
    docs.exclusiveMaximum === undefined
      ? undefined
      : `v.ltValue(${docs.exclusiveMaximum})`,
    docs.minLength === undefined ? undefined : `v.minLength(${docs.minLength})`,
    docs.maxLength === undefined ? undefined : `v.maxLength(${docs.maxLength})`,
  ].filter((action): action is string => action !== undefined);
}

function docActions(docs: FieldDocs): string[] {
  return [
    ...(docs.description === undefined
      ? []
      : [`v.description(${JSON.stringify(docs.description)})`]),
    ...(docs.examples === undefined
      ? []
      : [`v.examples(${JSON.stringify(docs.examples)})`]),
  ];
}

function field(
  table: string,
  plan: FieldPlan,
  jsonImports: ReadonlyMap<string, string>,
  docs: FieldDocs,
): string {
  const imported = jsonImports.get(`${table}.${plan.column.db}`);

  if (
    plan.column.fields &&
    imported === undefined &&
    !plan.customJson &&
    plan.column.storage === undefined
  ) {
    return `  ${propertyKey(plan.name)}: ${specExpr(fieldSpec(plan, docs))},`;
  }

  const effectiveBounds =
    plan.column.array && plan.column.elementBounds !== undefined
      ? { ...docs, ...plan.column.elementBounds }
      : docs;

  let expr =
    imported ??
    (plan.customJson
      ? `v.custom<NonNullable<RowOf<'${table}'>['${plan.name}']>>((value) => value !== undefined)`
      : plan.column.storage === undefined
        ? piped(scalar(plan.scalar), boundActions(effectiveBounds))
        : `(v.string() as unknown as v.GenericSchema<${rowType(table, plan)}>)`);

  if (plan.column.array) {
    const item =
      plan.column.elementNotNull === false ? `v.nullable(${expr})` : expr;

    expr = `v.array(${item})`;
  }

  if (plan.nullable) {
    expr = `v.nullable(${expr})`;
  }

  expr = piped(expr, docActions(docs));

  if (plan.optional) {
    expr = `v.exactOptional(${expr})`;
  }

  return `  ${propertyKey(plan.name)}: ${expr},`;
}

function specExpr(spec: FieldSpec): string {
  if (spec.kind === "object") {
    const entries = Object.entries(spec.fields)
      .map(([name, field]) => `${propertyKey(name)}: ${specExpr(field)}`)
      .join(", ");

    let expr = `v.object({ ${entries} })`;

    if (spec.array) {
      expr = `v.array(${spec.elementNotNull === false ? `v.nullable(${expr})` : expr})`;
    }

    if (spec.nullable) {
      expr = `v.nullable(${expr})`;
    }

    expr = piped(expr, docActions(spec));

    return spec.optional ? `v.exactOptional(${expr})` : expr;
  }

  const specBounds =
    spec.array && spec.elementBounds !== undefined
      ? { ...spec, ...spec.elementBounds }
      : spec;

  let expr =
    spec.kind === "custom"
      ? "v.unknown()"
      : piped(scalar(spec), boundActions(specBounds));

  if (spec.array) {
    expr = `v.array(${spec.elementNotNull === false ? `v.nullable(${expr})` : expr})`;
  }

  if (spec.nullable) {
    expr = `v.nullable(${expr})`;
  }

  expr = piped(expr, docActions(spec));

  return spec.optional ? `v.exactOptional(${expr})` : expr;
}

function resultExpr(
  result: ResultSchema,
  rows: ReadonlySet<string>,
): string | undefined {
  if (result.of.kind === "row") {
    if (!rows.has(result.of.table)) {
      return undefined;
    }

    const row = schemaName(result.of.table, "Row");

    return result.set ? `v.array(${row})` : `v.nullable(${row})`;
  }

  if (result.of.kind === "fields") {
    const object = specExpr({ kind: "object", fields: result.of.fields });
    const element = result.nullable ? `v.nullable(${object})` : object;

    return result.set ? `v.array(${element})` : element;
  }

  const item = scalar(result.of.scalar);
  const element = result.nullable ? `v.nullable(${item})` : item;

  return result.set ? `v.array(${element})` : element;
}

function extraLines(input: GeneratorInput, extras: ExtraSchemas): string[] {
  const lines: string[] = [];

  for (const schema of extras.inputs) {
    lines.push("", `export const ${schema.name} = v.pipe(v.object({`);

    for (const [name, spec] of Object.entries(schema.fields)) {
      lines.push(`  ${propertyKey(name)}: ${specExpr(spec)},`);
    }

    lines.push(
      `}), v.title(${JSON.stringify(schema.title)})) satisfies v.GenericSchema<${objectType(schema)}>;`,
    );
  }

  const rows = new Set(Object.keys(input.meta.tables));

  for (const result of extras.results) {
    const expr = resultExpr(result, rows);

    if (expr !== undefined) {
      lines.push(
        "",
        `export const ${result.name}: v.GenericSchema<${resultType(result)}> = ${expr};`,
      );
    }
  }

  return lines;
}

/** Valibot schemas for every table's Row, Insert and Update shape. */
export function valibot(options: ValibotGeneratorOptions = {}): Generator {
  return {
    apiVersion: 3,
    version: VERSION,
    options,
    pure: true,
    provides: options.validators === false ? [] : ["validators"],
    workerSafe: true,
    module: {
      specifier: "better-supabase/generators/valibot",
      export: "valibot",
    },
    name: "valibot",
    generate(input: GeneratorInput): GeneratedFile[] {
      const path =
        options.output ?? siblingPath(input.config.output, "valibot.ts");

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

      const lines = [
        HEADER,
        'import * as v from "valibot";',
        ...optionalLine(temporalGuardImport(input, extraKinds(extras))),
        "",
        `import type { InsertOf, Json, RowOf, UpdateOf } from ${JSON.stringify(relativeImport(path, input.config.output))};`,
      ];

      for (const [from, names] of imports) {
        lines.push(
          `import { ${[...new Set(names)].toSorted().join(", ")} } from ${JSON.stringify(from)};`,
        );
      }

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

      const jsonHelper = [
        "",
        "const json: v.GenericSchema<Json> = v.lazy(() =>",
        "  v.union([v.string(), v.number(), v.boolean(), v.null(), v.array(json), v.record(v.string(), v.optional(json))]),",
        ");",
      ];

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

          const objectActions = docs
            ? [
                `v.title(${JSON.stringify(variantTitle(docs, variant))})`,
                ...(docs.description === undefined
                  ? []
                  : [`v.description(${JSON.stringify(docs.description)})`]),
              ]
            : [];

          tableLines.push(
            `export const ${name} = ${objectActions.length > 0 ? "v.pipe(" : ""}v.object({`,
          );

          for (const plan of fieldsFor(table, variant, input)) {
            tableLines.push(
              field(key, plan, jsonImports, fieldDocs(docs, plan)),
            );
          }

          tableLines.push(
            objectActions.length > 0
              ? `}), ${objectActions.join(", ")}) satisfies v.GenericSchema<${variant}Of<'${key}'>>;`
              : `}) satisfies v.GenericSchema<${variant}Of<'${key}'>>;`,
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
        const splitDir = joinPath(baseDir, "valibot");
        const splitFiles: GeneratedFile[] = [];

        const nonBlockInputs = extras.inputs.filter(
          (schema) => schema.block === undefined,
        );

        const needsAggregateValibot =
          nonBlockInputs.length > 0 || extras.results.length > 0;

        const aggregateLines: string[] = [
          HEADER,
          ...(needsAggregateValibot ? ['import * as v from "valibot";'] : []),
          ...optionalLine(temporalGuardImport(input, extraKinds(extras))),
          ...(needsAggregateValibot
            ? [
                "",
                `import type { Json } from ${JSON.stringify(relativeImport(path, input.config.output))};`,
                ...jsonHelper,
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
              'import * as v from "valibot";',
              "",
              `import type { InsertOf, Json, RowOf, UpdateOf } from ${JSON.stringify(relativeImport(tablePath, input.config.output))};`,
              ...tableImports,
              ...jsonHelper,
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

        for (const schema of extras.inputs) {
          if (schema.block !== undefined) {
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

          splitFiles.push({
            path: blockPath,
            contents: [
              HEADER,
              'import * as v from "valibot";',
              ...optionalLine(
                temporalGuardImport(input, extraKinds(blockExtras)),
              ),
              "",
              `import type { Json } from ${JSON.stringify(relativeImport(blockPath, input.config.output))};`,
              ...jsonHelper,
              ...extraLines(input, blockExtras),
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
          ...extraLines(input, {
            inputs: nonBlockInputs,
            results: extras.results,
          }),
          ...(options.fieldMeta ? fieldMetaLines(input, extras) : []),
          "",
        );

        return [{ path, contents: aggregateLines.join("\n") }, ...splitFiles];
      }

      lines.push(...jsonHelper);

      const validators: string[] = [];
      const validatorTypes: string[] = [];

      for (const [key, table] of tableEntries(input)) {
        lines.push("");
        const built = emitTableBody(key, table);
        lines.push(...built.lines);

        if (built.writable) {
          const insert = schemaName(key, "Insert");
          const update = schemaName(key, "Update");
          validators.push(
            `  ${propertyKey(key)}: { insert: ${insert}, update: ${update} },`,
          );
          validatorTypes.push(
            `  readonly ${propertyKey(key)}: { readonly insert: typeof ${insert}; readonly update: typeof ${update} };`,
          );
        }
      }

      lines.push(
        "",
        "/** Write validators; the generated schema installs them through `validation`. */",
        "export const validators: {",
        ...validatorTypes,
        "} = {",
        ...validators,
        "};",
        ...extraLines(input, extras),
        ...(options.fieldMeta ? fieldMetaLines(input, extras) : []),
        "",
      );

      return [{ path, contents: lines.join("\n") }];
    },
  };
}
