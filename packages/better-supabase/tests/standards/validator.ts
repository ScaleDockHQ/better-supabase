import type { ErrorObject, ValidateFunction } from "ajv";

import Ajv from "ajv";
import addFormats from "ajv-formats";
import Ajv2020 from "ajv/dist/2020.js";
import { readFileSync } from "node:fs";

type Json = Record<string, unknown>;

/** Draft-07 (and draft-04, see SOURCES.md) schemas. */
const draft7 = new Ajv({ strict: false, allErrors: true });

/** JSON Schema 2020-12, the dialect of OpenAPI 3.1+ and current MCP. */
const draft2020 = new Ajv2020({ strict: false, allErrors: true });

addFormats(draft7);

addFormats(draft2020);

function vendored(file: string): Json {
  return JSON.parse(
    readFileSync(new URL(`schemas/${file}`, import.meta.url), "utf-8"),
  ) as Json;
}

function engineFor(schema: Json): Ajv | Ajv2020 {
  return String(schema["$schema"] ?? "").includes("2020-12")
    ? draft2020
    : draft7;
}

/**
 * Ajv resolves `$dynamicRef` against the wrong scope for the OpenAPI schemas.
 * With one `$dynamicAnchor` of a name in the document, `$dynamicRef: "#name"`
 * means the same as a `$ref` to the anchor's location, so rewrite it.
 */
function staticDynamicRefs(schema: Json): void {
  const anchors = new Map<string, string>();

  const findAnchors = (node: unknown, pointer: string) => {
    if (!node || typeof node !== "object") {
      return;
    }

    for (const [key, value] of Object.entries(node)) {
      if (key === "$dynamicAnchor" && typeof value === "string") {
        if (anchors.has(value)) {
          throw new Error(`Two $dynamicAnchor ${value}`);
        }

        anchors.set(value, `#${pointer}`);
      } else {
        findAnchors(value, `${pointer}/${key}`);
      }
    }
  };

  findAnchors(schema, "");

  const rewrite = (node: unknown) => {
    if (!node || typeof node !== "object") {
      return;
    }

    const record = node as Json;
    const dynamic = record["$dynamicRef"];

    if (typeof dynamic === "string" && anchors.has(dynamic.slice(1))) {
      delete record["$dynamicRef"];
      record["$ref"] = anchors.get(dynamic.slice(1));
    }

    for (const value of Object.values(record)) {
      rewrite(value);
    }
  };

  rewrite(schema);
}

/**
 * Draft-04 writes an exclusive bound as `minimum: n, exclusiveMinimum: true`;
 * draft-07 writes `exclusiveMinimum: n`. Same meaning, so rewrite it.
 */
function draft07Bounds(node: unknown): void {
  if (!node || typeof node !== "object") {
    return;
  }

  const record = node as Json;

  for (const [bound, exclusive] of [
    ["minimum", "exclusiveMinimum"],
    ["maximum", "exclusiveMaximum"],
  ] as const) {
    if (typeof record[exclusive] !== "boolean") {
      continue;
    }

    if (record[exclusive] && typeof record[bound] === "number") {
      record[exclusive] = record[bound];
      delete record[bound];
    } else if (!record[exclusive]) {
      delete record[exclusive];
    }
  }

  for (const value of Object.values(record)) {
    draft07Bounds(value);
  }
}

/**
 * The AsyncAPI bundles embed the draft-07 meta-schema under its own `$id`,
 * which Ajv already registers, so drop the copy and let `$ref`s resolve to
 * Ajv's.
 */
function builtInDraft07(schema: Json): void {
  const definitions = schema["definitions"] as Json | undefined;

  for (const [key, definition] of Object.entries(definitions ?? {})) {
    if (
      String((definition as Json)["$id"]).startsWith(
        "http://json-schema.org/draft-07/schema",
      )
    ) {
      delete definitions![key];
    }
  }
}

/**
 * The shadcn registry schema refers to the item schema by its published URL, so
 * register the vendored item schema of the same release under it.
 */
function shadcnItemSchema(engine: Ajv | Ajv2020, file: string): void {
  const url = "https://ui.shadcn.com/schema/registry-item.json";

  if (!engine.getSchema(url)) {
    engine.addSchema(shadcnDraft07(vendored(file)), url);
  }
}

/**
 * The shadcn schemas name draft-07 by its `https` URL; Ajv registers the
 * meta-schema under `http`. Same dialect, so use Ajv's name for it.
 */
function shadcnDraft07(schema: Json): Json {
  if (schema["$schema"] === "https://json-schema.org/draft-07/schema#") {
    schema["$schema"] = "http://json-schema.org/draft-07/schema#";
  }

  return schema;
}

function load(file: string): { engine: Ajv | Ajv2020; key: string } {
  const schema = vendored(file);
  const engine = engineFor(schema);

  if (!engine.getSchema(file)) {
    if (String(schema["$schema"] ?? "").includes("draft-04")) {
      delete schema["$schema"];
      schema["$id"] = schema["id"];
      delete schema["id"];
      draft07Bounds(schema);
    }

    if (file.startsWith("openapi-")) {
      staticDynamicRefs(schema);
    }

    if (file.startsWith("asyncapi-")) {
      builtInDraft07(schema);
    }

    if (file.startsWith("shadcn-registry-")) {
      shadcnDraft07(schema);
    }

    if (file.startsWith("shadcn-registry-") && !file.includes("-item-")) {
      shadcnItemSchema(
        engine,
        file.replace("shadcn-registry-", "shadcn-registry-item-"),
      );
    }

    engine.addSchema(schema, file);
  }

  return { engine, key: file };
}

/**
 * A validator for a vendored schema, or for one definition in it (`definition`
 * is a JSON pointer such as `#/$defs/InitializeResult`).
 */
export function validatorFor(file: string, definition = ""): ValidateFunction {
  const { engine, key } = load(file);
  const validate = engine.getSchema(`${key}${definition}`);

  if (!validate) {
    throw new Error(`No schema ${key}${definition}`);
  }

  return validate;
}

/**
 * The 2020-12 meta-schema, to check that generated schemas are themselves
 * valid.
 */
export function metaSchema2020(): ValidateFunction {
  const validate = draft2020.getSchema(
    "https://json-schema.org/draft/2020-12/schema",
  );

  if (!validate) {
    throw new Error("ajv has no 2020-12 meta-schema");
  }

  return validate;
}

/** The draft-07 meta-schema, for schemas that pg_jsonschema checks (ADR 1310). */
export function metaSchemaDraft07(): ValidateFunction {
  const validate = draft7.getSchema("http://json-schema.org/draft-07/schema");

  if (!validate) {
    throw new Error("ajv has no draft-07 meta-schema");
  }

  return validate;
}

/** Errors as readable lines, for `expect(...).toEqual([])`. */
export function problems(validate: ValidateFunction, value: unknown): string[] {
  if (validate(value)) {
    return [];
  }

  return (validate.errors ?? []).map(
    (error: ErrorObject) =>
      `${error.instancePath || "/"} ${error.message ?? ""} ${JSON.stringify(error.params)}`,
  );
}
