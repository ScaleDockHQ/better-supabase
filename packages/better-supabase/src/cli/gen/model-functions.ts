import type { ColumnMeta, FunctionResult } from "../../index.ts";
import type { FunctionModel, ModelContext, TableModel } from "./model-types.ts";

import { clientNotNull, resolveBlock } from "../../sql/index.ts";
import { compositeFields } from "./composites.ts";
import { CODEC_TYPE, applyCasing, codecFor, enumType } from "./model-types.ts";
import { arrayOf, configFor, isJsonUdt } from "./shared.ts";

const NOT_NULL_TAG = /@notNull(?:\(([^)]*)\))?/u;
const RETURNS_TAG = /@bsb\s+returns=(\S+)/u;

const COALESCE_RETURN = /\b(?:return|select)\s+coalesce\s*\(/i;

/**
 * A scalar function whose body returns `coalesce(...)` always yields a value.
 * `undefined` when the body is missing or the shape is not that simple.
 */
export function inferNotNull(source: string | undefined): true | undefined {
  if (source === undefined) {
    return undefined;
  }

  const body = source
    .replaceAll(/--[^\n]*/g, "")
    .replaceAll(/\/\*[\s\S]*?\*\//g, "");

  return COALESCE_RETURN.test(body) ? true : undefined;
}

/**
 * The `@notNull` tag in a function's comment: `true` for every result, or the
 * columns `@notNull(a, b)` names. `undefined` without a tag.
 */
export function notNullTag(
  comment: string | undefined,
): true | readonly string[] | undefined {
  const match = comment === undefined ? null : NOT_NULL_TAG.exec(comment);

  if (!match) {
    return undefined;
  }

  const list = match[1];

  return list === undefined
    ? true
    : list
        .split(",")
        .map((name) => name.trim())
        .filter((name) => name !== "");
}

/**
 * Which not-null declaration applies: the app's `gen.functions` entry, the
 * function's own `@notNull` tag, what its block declares, then what the body
 * shows. A closer one wins whole, `notNull: []` included.
 */
export function notNullPrecedence(sources: {
  readonly configured?: true | readonly string[] | undefined;
  readonly tagged?: true | readonly string[] | undefined;
  readonly declared?: true | readonly string[] | undefined;
  readonly inferred?: true | undefined;
}): true | readonly string[] | undefined {
  return (
    sources.configured ?? sources.tagged ?? sources.declared ?? sources.inferred
  );
}

/** `@bsb returns=./file.ts#Schema` from a function comment. */
export function returnsTag(comment: string | undefined): string | undefined {
  const match = comment === undefined ? null : RETURNS_TAG.exec(comment);

  return match?.[1];
}

const RAISES_TAG = /@bsb\s+raises=([A-Z0-9_,\s]+)/u;

/** `@bsb raises=CODE_A,CODE_B` from a function comment. */
export function raisesTag(comment: string | undefined): readonly string[] {
  const match = comment === undefined ? null : RAISES_TAG.exec(comment);

  if (match === null || match[1] === undefined) {
    return [];
  }

  return match[1]
    .split(",")
    .map((code) => code.trim())
    .filter((code) => code !== "");
}

/**
 * What an installed block declares about a function's null results: the block
 * whose schema (or API schema) holds `schema.name` and lists `name` in its
 * not-null results.
 */
function blockNotNull(
  blocks: ModelContext["config"]["blocks"],
  schema: string,
  name: string,
): true | readonly string[] | undefined {
  for (const [key, entry] of Object.entries(blocks)) {
    const resolved = resolveBlock(entry);

    if (resolved.schema !== schema && resolved.api?.schema !== schema) {
      continue;
    }

    const declared = clientNotNull(entry?.block ?? key, name);

    if (declared !== undefined) {
      return declared;
    }
  }

  return undefined;
}

/** The callable functions; warns about functions another schema shadows. */
export function buildFunctions(
  ctx: ModelContext,
  tableModels: readonly TableModel[],
): FunctionModel[] {
  const { config, catalog, enumsByName, tsType, warnings } = ctx;

  const tablesByName = new Map(
    tableModels.map((table) => [
      `${table.snapshot.schema}.${table.snapshot.name}`,
      table,
    ]),
  );

  // `$rpc` calls a function by its name, so one schema owns each name: the
  // first configured schema. Overloads in that schema stay, in signature order.
  const callable = catalog.functions
    .filter((fn) => config.schemas.includes(fn.schema))
    .filter((fn) => fn.returns !== "trigger" && fn.returns !== "event_trigger")
    .filter((fn) => !fn.args.some((arg) => arg.udt === "internal"));

  const ownerSchema = new Map<string, string>();

  for (const schema of config.schemas) {
    for (const fn of callable) {
      if (fn.schema === schema && !ownerSchema.has(fn.name)) {
        ownerSchema.set(fn.name, schema);
      }
    }
  }

  const shadowed = new Set<string>();
  const unpromised: string[] = [];

  const functions: FunctionModel[] = callable
    .filter((fn) => {
      if (ownerSchema.get(fn.name) === fn.schema) {
        return true;
      }

      shadowed.add(`${fn.schema}.${fn.name}`);

      return false;
    })
    .map((fn) => {
      const typeOf = (format: string, typeSchema?: string): string => {
        const isArray = format.startsWith("_");

        const values = enumsByName.get(
          `${typeSchema ?? fn.schema}.${isArray ? format.slice(1) : format}`,
        );

        if (values) {
          return isArray ? arrayOf(enumType(values)) : enumType(values);
        }

        return tsType(fn.schema, format, typeSchema);
      };

      const configured = configFor(
        config.functions,
        fn.schema,
        fn.name,
      )?.notNull;

      const tagged = notNullTag(fn.comment);
      const declared = blockNotNull(config.blocks, fn.schema, fn.name);

      // Config, then the function's own tag, then what its block declares, then
      // what the body shows.
      const notNull = notNullPrecedence({
        configured,
        tagged,
        declared,
        inferred: inferNotNull(fn.source),
      });

      let source = `functions.${fn.name}.notNull`;

      if (configured === undefined) {
        source =
          tagged === undefined && declared !== undefined
            ? `the block's not-null results for ${fn.name}`
            : `the @notNull tag on ${fn.schema}.${fn.name}`;
      }

      const notNullColumns = new Set(Array.isArray(notNull) ? notNull : []);

      if (Array.isArray(notNull)) {
        for (const name of notNullColumns) {
          if (!fn.returnsTable?.some((column) => column.name === name)) {
            throw new TypeError(
              `${source}: "${name}" is not a column the function returns`,
            );
          }
        }
      }

      const orNull = (type: string, column?: string): string =>
        notNull === true ||
        (column !== undefined && notNullColumns.has(column)) ||
        type === "undefined" ||
        type === "Json" ||
        type === "unknown"
          ? type
          : `${type} | null`;

      let returns: string;
      let result: FunctionResult | undefined;
      let returnsFields: Readonly<Record<string, ColumnMeta>> | undefined;

      const rowTable = fn.returnsRelation
        ? tablesByName.get(fn.returnsRelation)
        : undefined;

      if (fn.returnsTable) {
        const columns = fn.returnsTable.map((column) => {
          const codec = codecFor(column.udt, config);

          const tsType = codec
            ? CODEC_TYPE[codec]
            : typeOf(column.udt, column.typeSchema);

          const app = applyCasing(column.name, config.casing);

          const fields = compositeFields(
            ctx.introspection.types,
            column.typeSchema ?? fn.schema,
            column.udt,
          );

          return {
            db: column.name,
            app,
            codec,
            udt: column.udt,
            notNull: column.notNull === true,
            ...(fields ? { fields } : {}),
            tsType: column.notNull ? tsType : orNull(tsType, column.name),
          };
        });

        if (
          notNull === undefined &&
          columns.some((column) => column.tsType.endsWith(" | null"))
        ) {
          unpromised.push(`${fn.schema}.${fn.name}`);
        }

        returns = `{ ${columns
          .map((column) => `${JSON.stringify(column.app)}: ${column.tsType}`)
          .join("; ")} }[]`;

        returnsFields = Object.fromEntries(
          columns.map((column) => [
            column.app,
            {
              db: column.db,
              type: column.udt,
              ...(column.notNull ? {} : { nullable: true }),
              ...(column.codec ? { codec: column.codec } : {}),
              ...(column.fields ? { fields: column.fields } : {}),
              ...(isJsonUdt(column.udt) ? { json: true } : {}),
            },
          ]),
        );

        if (
          columns.some(
            (column) => column.codec !== undefined || column.app !== column.db,
          )
        ) {
          result = {
            columns: columns.map(({ db, app, codec }) => ({
              db,
              ...(app === db ? {} : { name: app }),
              ...(codec ? { codec } : {}),
            })),
          };
        }
      } else if (rowTable) {
        returns = `Models[${JSON.stringify(rowTable.key)}]['Row']`;
        returns = fn.returnsSet ? arrayOf(returns) : orNull(returns);

        if (
          rowTable.columns.some(
            (column) => column.codec !== undefined || column.app !== column.db,
          )
        ) {
          result = { table: rowTable.key };
        }
      } else {
        returns = orNull(typeOf(fn.returns, fn.returnsSchema));

        if (fn.returnsSet) {
          returns = arrayOf(returns);
        }

        const element = fn.returns.replace(/^_/, "");

        const fields = compositeFields(
          ctx.introspection.types,
          fn.returnsSchema ?? fn.schema,
          element,
        );

        if (fields) {
          returnsFields = fields;
        }
      }

      const given = configFor(config.functions, fn.schema, fn.name)?.returns;
      let returnsSchema: string | undefined;

      if (given !== undefined && !("schema" in given)) {
        if ("type" in given) {
          returns = given.type;
        } else {
          const [from, name] = given.import.split("#");

          if (!from || !name) {
            throw new TypeError(
              `functions.${fn.name}.returns.import must look like "./path.ts#TypeName"`,
            );
          }

          ctx.jsonImports.set(name, { name, from });
          returns = name;
        }
      } else {
        const tagged =
          given === undefined ? returnsTag(fn.comment) : given.schema;

        if (tagged !== undefined) {
          const [from, name] = tagged.split("#");

          if (!from || !name) {
            throw new TypeError(
              given === undefined
                ? `@bsb returns on ${fn.schema}.${fn.name} must look like "./path.ts#schemaName"`
                : `functions.${fn.name}.returns.schema must look like "./path.ts#schemaName"`,
            );
          }

          ctx.jsonImports.set(name, { name, from, value: true });
          returnsSchema = name;
          returns = `StandardSchemaV1.InferOutput<typeof ${name}>`;
        }
      }

      const raises =
        configFor(config.functions, fn.schema, fn.name)?.errors ??
        raisesTag(fn.comment);

      return {
        key: fn.name,
        ...(raises.length > 0 ? { raises } : {}),
        meta: {
          name: fn.name,
          schema: fn.schema,
          args: fn.args.map((arg) => ({ name: arg.name, type: arg.udt })),
          returns: fn.returns,
          returnsSet: fn.returnsSet,
          volatility: fn.volatility,
          ...(result ? { result } : {}),
          ...(returnsSchema ? { returnsSchema } : {}),
        },
        args: fn.args.map((arg) => ({
          name: arg.name,
          tsType: typeOf(arg.isArray ? `_${arg.udt}` : arg.udt, arg.typeSchema),
          optional: arg.hasDefault,
          values: enumsByName.get(`${arg.typeSchema ?? fn.schema}.${arg.udt}`),
        })),
        returns,
        ...(returnsFields ? { returnsFields } : {}),
      };
    });

  for (const name of Object.keys(config.functions)) {
    if (
      !functions.some(
        (fn) => fn.key === name || `${fn.meta.schema}.${fn.key}` === name,
      )
    ) {
      throw new TypeError(
        `functions.${name}: no function "${name}" in ${config.schemas.join(", ")}`,
      );
    }
  }

  if (unpromised.length > 0) {
    const names = [...new Set(unpromised)];

    ctx.notices.push(
      `Notice: Postgres can't declare a \`returns table\` column not null, so ${names.length === 1 ? "this function's columns are" : `the columns of these ${names.length} functions are`} typed \`| null\`: ${names.join(", ")}. Name the columns that are never null with an \`@notNull(a, b)\` tag in the function's comment or with \`gen.functions.<name>.notNull\`; \`notNull: []\` keeps them all nullable and silences this notice.`,
    );
  }

  for (const id of shadowed) {
    const name = id.slice(id.indexOf(".") + 1);
    warnings.push(
      `${id}: ${ownerSchema.get(name) ?? ""}.${name} has the same name and comes first in \`schemas\`, so ${id} gets no \`$rpc\` types.`,
    );
  }

  return functions;
}
