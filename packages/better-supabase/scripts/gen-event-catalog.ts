/**
 * Writes the event catalog (ADR 1420) from what the blocks already declare, so
 * no schema is written by hand:
 *
 * - The data types of every `src/blocks/<name>/events.ts`, as JSON Schema,
 * - The version and the `public` mark in the block manifests,
 * - The subject collection in each SQL module's `names.events`.
 *
 * It writes `schemas/events-v1.json`, the document a relayed event's
 * `dataschema` names, and `src/event-catalog/catalog.generated.ts`, which
 * `better-supabase/event-catalog` reads. A published schema only changes in
 * ways every receiver keeps reading: the script refuses another change until
 * the event map raises the event's version.
 *
 * Node scripts/gen-event-catalog.ts
 *
 * `--check` compares the files instead of writing them.
 */
import type {
  Checker,
  Symbol as TsSymbol,
  Type,
  TypeReference,
} from "typescript/unstable/sync";

import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { API } from "typescript/unstable/sync";

import { BLOCK_MANIFESTS } from "../src/blocks/registry.ts";
import { statusEventTemplates } from "../src/blocks/state-machine/events.ts";
import { isRecord } from "../src/core/guards.ts";
import { breakingChanges } from "../src/event-catalog/compatible.ts";
import {
  EVENT_SCHEMAS_URL,
  schemaKey,
} from "../src/event-catalog/schema-url.ts";
import { SQL_MODULES } from "../src/sql/registry.ts";

const ROOT = dirname(import.meta.dirname);
const DOCUMENT = join(ROOT, "schemas/events-v1.json");
const MODULE = join(ROOT, "src/event-catalog/catalog.generated.ts");

type Json = Readonly<Record<string, unknown>>;

interface DataType {
  readonly name: string;
  readonly schema: Json;
}

/** Deeper than any event's data; a recursive type would never end. */
const MAX_DEPTH = 8;

/** `SymbolFlags.Optional`. */
const OPTIONAL = 16_777_216;

const isArray = (value: unknown): value is readonly unknown[] =>
  Array.isArray(value);

const isReference = (type: Type): type is TypeReference => "getTarget" in type;

const nullable = (schema: Json): Json => {
  const { type, enum: values, ...rest } = schema;

  if (isArray(values)) {
    return values.includes(null)
      ? schema
      : { ...rest, enum: [...values, null] };
  }

  const types = isArray(type) ? type : type === undefined ? [] : [type];

  return types.length === 0 || types.includes("null")
    ? schema
    : { type: [...types, "null"], ...rest };
};

function literals(values: readonly unknown[]): Json {
  return { enum: values };
}

/** Reads the checker's types as JSON Schema (2020-12). */
function converter(checker: Checker): (type: Type, at: string) => Json {
  const described = (symbol: TsSymbol): Json => {
    const text = checker
      .getDocumentationCommentOfSymbol(symbol)
      .replaceAll(/\s+/gu, " ")
      .trim();

    return text === "" ? {} : { description: text };
  };

  /** The item type of an array type, or nothing for another type. */
  const itemOf = (type: Type): Type | undefined =>
    checker.isArrayType(type) && isReference(type)
      ? checker.getTypeArguments(type)[0]
      : undefined;

  const union = (types: readonly Type[], at: string, depth: number): Json => {
    const names = types.map((type) =>
      type.isIntrinsicType() ? type.intrinsicName : undefined,
    );

    const rest = types.filter(
      (_, index) => names[index] !== "null" && names[index] !== "undefined",
    );

    const values = rest.flatMap((type) =>
      type.isLiteralType() ? [type.value] : [],
    );

    const booleans = rest.every((type) =>
      ["true", "false", "boolean"].includes(checker.typeToString(type)),
    );

    const schema = booleans
      ? { type: "boolean" }
      : values.length === rest.length
        ? literals(values)
        : rest.length === 1 && rest[0] !== undefined
          ? convert(rest[0], at, depth + 1)
          : { anyOf: rest.map((type) => convert(type, at, depth + 1)) };

    return names.includes("null") ? nullable(schema) : schema;
  };

  const object = (type: Type, at: string, depth: number): Json => {
    const properties: Record<string, Json> = {};
    const required: string[] = [];

    for (const property of checker.getPropertiesOfType(type)) {
      const own = checker.getTypeOfSymbol(property);

      if (own === undefined) {
        throw new Error(`${at}.${property.name} has no type`);
      }

      const schema = convert(own, `${at}.${property.name}`, depth + 1);
      // oxlint-disable-next-line no-bitwise -- the compiler's symbol flags are bits (1 finding)
      const optional = (property.flags & OPTIONAL) !== 0;

      // The database writes a key it has no value for as null.
      properties[property.name] = {
        ...(optional ? nullable(schema) : schema),
        ...described(property),
      };

      if (!optional) {
        required.push(property.name);
      }
    }

    const [index] = checker.getIndexInfosOfType(type);

    return {
      type: "object",
      ...(Object.keys(properties).length === 0 ? {} : { properties }),
      ...(required.length === 0 ? {} : { required }),
      ...(index === undefined
        ? {}
        : {
            additionalProperties: convert(
              index.valueType,
              `${at}[]`,
              depth + 1,
            ),
          }),
    };
  };

  const convert = (type: Type, at: string, depth = 0): Json => {
    if (depth > MAX_DEPTH) {
      throw new Error(`${at} is nested more than ${String(MAX_DEPTH)} levels`);
    }

    if (type.isUnionType()) {
      return union(type.getTypes(), at, depth);
    }

    if (type.isLiteralType()) {
      return literals([type.value]);
    }

    if (type.isIntrinsicType()) {
      switch (type.intrinsicName) {
        case "string":
        case "number":
        case "boolean": {
          return { type: type.intrinsicName };
        }

        case "true":
        case "false": {
          return { type: "boolean" };
        }

        case "unknown":
        case "any": {
          return {};
        }

        default: {
          throw new Error(`${at}: no JSON Schema for ${type.intrinsicName}`);
        }
      }
    }

    if (checker.isArrayType(type)) {
      const item = itemOf(type);

      return {
        type: "array",
        ...(item === undefined
          ? {}
          : { items: convert(item, `${at}[]`, depth + 1) }),
      };
    }

    if (type.getSymbol()?.name === "Instant") {
      return { type: "string", format: "date-time" };
    }

    if (type.isObjectType() || type.isIntersectionType()) {
      return object(type, at, depth);
    }

    throw new Error(`${at}: no JSON Schema for ${checker.typeToString(type)}`);
  };

  return (type, at) => convert(type, at);
}

/** Every event type in the event maps, with its data type. */
function dataTypes(): ReadonlyMap<string, DataType> {
  const api = new API({ cwd: ROOT });

  try {
    const [project] = api
      .updateSnapshot({ openProjects: [join(ROOT, "tsconfig.json")] })
      .getProjects();

    if (project === undefined) {
      throw new Error("no TypeScript project for tsconfig.json");
    }

    const { checker, program } = project;
    const convert = converter(checker);
    const found = new Map<string, DataType>();

    for (const block of readdirSync(join(ROOT, "src/blocks")).toSorted()) {
      const path = join(ROOT, "src/blocks", block, "events.ts");
      const file = existsSync(path) ? program.getSourceFile(path) : undefined;
      const module = file && checker.getSymbolAtLocation(file);

      for (const exported of module ? checker.getExportsOfModule(module) : []) {
        const type = checker.getTypeOfSymbol(exported);
        const carried = type && checker.getPropertyOfType(type, "~map");
        const optional = carried && checker.getTypeOfSymbol(carried);
        const map = optional && checker.getNonNullableType(optional);

        for (const event of map ? checker.getPropertiesOfType(map) : []) {
          const data = checker.getTypeOfSymbol(event);

          if (data !== undefined) {
            found.set(event.name, {
              name: checker.typeToString(data),
              schema: convert(data, event.name),
            });
          }
        }
      }
    }

    return found;
  } finally {
    api.close();
  }
}

const same = (a: unknown, b: unknown): boolean =>
  JSON.stringify(a) === JSON.stringify(b);

const pascal = (type: string): string =>
  type
    .split(/[^a-z0-9]+/iu)
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join("");

/** One name per distinct schema: the data type's, or one from the event. */
function namedSchemas(types: ReadonlyMap<string, DataType>): {
  readonly schemas: Readonly<Record<string, Json>>;
  readonly nameOf: ReadonlyMap<string, string>;
} {
  const schemas: Record<string, Json> = {};
  const nameOf = new Map<string, string>();

  for (const [type, data] of [...types].toSorted(([a], [b]) =>
    a < b ? -1 : 1,
  )) {
    const known = schemas[data.name];

    const name =
      /^[A-Z]\w*$/u.test(data.name) &&
      (known === undefined || same(known, data.schema))
        ? data.name
        : `${pascal(type)}EventData`;

    schemas[name] = data.schema;
    nameOf.set(type, name);
  }

  return {
    schemas: Object.fromEntries(
      Object.entries(schemas).toSorted(([a], [b]) => (a < b ? -1 : 1)),
    ),
    nameOf,
  };
}

const types = dataTypes();
const { schemas, nameOf } = namedSchemas(types);

const subjects = new Map(
  Object.values(SQL_MODULES).flatMap((module) =>
    Object.entries(module.names?.events ?? {}).flatMap(([type, spec]) =>
      spec === undefined ? [] : [[type, spec.subject] as const],
    ),
  ),
);

const blocksOf = (type: string): readonly string[] =>
  statusEventTemplates.types.includes(type)
    ? ["state-machine"]
    : BLOCK_MANIFESTS.filter((block) => block.events.types.includes(type)).map(
        (block) => block.name,
      );

const events = Object.fromEntries(
  [...nameOf].map(([type, schema]) => {
    const blocks = blocksOf(type);

    if (blocks.length === 0) {
      throw new Error(`no block's manifest lists ${type}`);
    }

    const owners = BLOCK_MANIFESTS.filter((block) =>
      blocks.includes(block.name),
    );

    const version = Math.max(
      ...owners.map((block) => block.events.versions?.[type] ?? 1),
    );

    const subject = subjects.get(type);

    return [
      type,
      {
        blocks,
        schema,
        ...(subject === undefined ? {} : { subject }),
        ...(version === 1 ? {} : { version }),
        ...(owners.some((block) => block.events.public?.includes(type))
          ? { public: true }
          : {}),
      },
    ];
  }),
);

/** The committed document's schemas, with each `$ref` replaced by its target. */
function publishedSchemas(): ReadonlyMap<string, Json> {
  const text = existsSync(DOCUMENT) ? readFileSync(DOCUMENT, "utf-8") : "{}";
  const document: unknown = JSON.parse(text);
  const defs = isRecord(document) ? document["$defs"] : undefined;

  if (!isRecord(defs)) {
    return new Map();
  }

  return new Map(
    Object.entries(defs).flatMap(([key, schema]) => {
      if (!/\.v\d+$/u.test(key) || !isRecord(schema)) {
        return [];
      }

      const ref = schema["$ref"];

      const target =
        typeof ref === "string" ? defs[ref.replace("#/$defs/", "")] : schema;

      return isRecord(target) ? [[key, target] as const] : [];
    }),
  );
}

const published = publishedSchemas();
const versioned: Record<string, Json> = {};
const refused: string[] = [];

for (const [type, event] of Object.entries(events)) {
  const version = event.version ?? 1;
  const key = schemaKey(type, version);
  const before = published.get(key);
  const now = schemas[event.schema] ?? {};

  if (before !== undefined) {
    refused.push(
      ...breakingChanges(before, now).map((change) => `${key}: ${change}`),
    );
  }

  // An earlier version stays readable: its events are still stored.
  for (let old = 1; old < version; old += 1) {
    const schema = published.get(schemaKey(type, old));

    if (schema !== undefined) {
      versioned[schemaKey(type, old)] = schema;
    }
  }

  versioned[key] = { $ref: `#/$defs/${event.schema}` };
}

if (refused.length > 0) {
  throw new Error(
    `These changes break a receiver of a published schema. Raise the event's version (\`event<T>({ version: 2 })\` in the block's events.ts and \`version: 2\` in the module's names.events):\n${refused.join("\n")}`,
  );
}

const document = {
  $schema: "https://json-schema.org/draft/2020-12/schema",
  $id: EVENT_SCHEMAS_URL,
  title: "better-supabase block events",
  description:
    "The data of every event the blocks record, as `$defs/<type>.v<version>`. `*` stands for the record a state machine is named after. A receiver accepts keys it does not know.",
  $defs: { ...versioned, ...schemas },
};

/** An object literal with one entry per line, which keeps the module small. */
const lines = (entries: Readonly<Record<string, unknown>>): string =>
  `{\n${Object.entries(entries)
    .map(
      ([key, value]) => `  ${JSON.stringify(key)}: ${JSON.stringify(value)},`,
    )
    .join("\n")}\n}`;

const outputs: readonly (readonly [string, string])[] = [
  [DOCUMENT, `${JSON.stringify(document, null, 2)}\n`],
  [
    MODULE,
    `// Generated by scripts/gen-event-catalog.ts from the blocks' event maps and
// SQL_MODULES. Do not edit; run \`pnpm regen event-catalog\`.
import type { CatalogEvent } from "./catalog-types.ts";

/** The data schemas of the blocks' events, by the name of their type. */
export const CATALOG_SCHEMAS: Readonly<Record<string, Readonly<Record<string, unknown>>>> = ${lines(schemas)};

/** Every event the blocks record, by type. */
export const CATALOG_EVENTS: Readonly<Record<string, CatalogEvent>> = ${lines(events)};
`,
  ],
];

const stale = outputs.filter(
  ([path, text]) => !existsSync(path) || readFileSync(path, "utf-8") !== text,
);

if (process.argv.includes("--check")) {
  if (stale.length > 0) {
    console.error(
      `Stale: ${stale.map(([path]) => path).join(", ")}. Run pnpm regen event-catalog.`,
    );
    process.exitCode = 1;
  }
} else {
  for (const [path, text] of stale) {
    writeFileSync(path, text);
  }

  console.log(
    `${String(Object.keys(events).length)} events, ${String(Object.keys(schemas).length)} schemas, ${String(stale.length)} files written`,
  );
}
