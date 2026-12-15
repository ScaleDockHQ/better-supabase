import { isList } from "../core/guards.ts";
import { toDraft07 } from "../generators/json-schema-target.ts";

/**
 * The dialect of every schema a pg_jsonschema check embeds. The release
 * Supabase ships (`SPEC_PINS.pgJsonschema`) validates by draft-07 rules: it
 * ignores 2020-12 keywords such as `prefixItems`, `unevaluatedProperties` and
 * `dependentRequired` without an error, also when `$schema` names 2020-12 (ADR
 * 1310).
 */
export const PG_JSONSCHEMA_DIALECT = "http://json-schema.org/draft-07/schema#";

type JsonSchema = Record<string, unknown>;

function isObject(value: unknown): value is JsonSchema {
  return typeof value === "object" && value !== null && !isList(value);
}

/**
 * Keywords draft-07 has no form for. `toDraft07` would drop them, and
 * pg_jsonschema would ignore them, so a value they reject would pass.
 */
const UNSUPPORTED = new Set([
  "unevaluatedProperties",
  "unevaluatedItems",
  "$dynamicRef",
  "$dynamicAnchor",
  "$recursiveRef",
  "$recursiveAnchor",
  "$anchor",
  "$vocabulary",
  "minContains",
  "maxContains",
]);

/** 2020-12 keywords `toDraft07` rewrites; none may be left after it. */
const LOWERED = new Set([
  "prefixItems",
  "$defs",
  "dependentRequired",
  "dependentSchemas",
]);

/** Keywords whose value is one subschema. */
const SINGLE = new Set([
  "additionalProperties",
  "additionalItems",
  "unevaluatedProperties",
  "unevaluatedItems",
  "contains",
  "propertyNames",
  "not",
  "if",
  "then",
  "else",
]);

/** Keywords whose value is a list of subschemas. */
const LISTS = new Set(["allOf", "anyOf", "oneOf", "prefixItems"]);

/** Keywords whose value maps names to subschemas. */
const MAPS = new Set([
  "properties",
  "patternProperties",
  "definitions",
  "$defs",
  "dependentSchemas",
  "dependencies",
]);

const pointer = (key: string): string =>
  key.replaceAll("~", "~0").replaceAll("/", "~1");

/**
 * Calls `visit` on every subschema of `schema` with its JSON Pointer, and
 * rebuilds the schema from what `visit` returns. Property names are never read
 * as keywords.
 */
function eachSchema(
  schema: unknown,
  path: string,
  visit: (node: JsonSchema, path: string) => JsonSchema,
): unknown {
  if (!isObject(schema)) {
    return schema;
  }

  const node = visit(schema, path);
  const out: JsonSchema = {};

  for (const [key, value] of Object.entries(node)) {
    const at = `${path}/${pointer(key)}`;

    if (SINGLE.has(key) || (key === "items" && !isList(value))) {
      out[key] = eachSchema(value, at, visit);
    } else if ((LISTS.has(key) || key === "items") && isList(value)) {
      out[key] = value.map((item, index) =>
        eachSchema(item, `${at}/${String(index)}`, visit),
      );
    } else if (MAPS.has(key) && isObject(value)) {
      out[key] = Object.fromEntries(
        Object.entries(value).map(([name, child]) => [
          name,
          eachSchema(child, `${at}/${pointer(name)}`, visit),
        ]),
      );
    } else {
      out[key] = value;
    }
  }

  return out;
}

/**
 * Keywords that evaluate properties or items through a subschema. Next to one
 * of them `unevaluated*` depends on what the subschema matched, which draft-07
 * cannot say.
 */
const APPLICATORS = [
  "allOf",
  "anyOf",
  "oneOf",
  "if",
  "then",
  "else",
  "$ref",
  "$dynamicRef",
  "$recursiveRef",
  "dependentSchemas",
  "contains",
];

/**
 * Rewrites `unevaluatedProperties` and `unevaluatedItems` on a schema with no
 * applicator next to them: there, the properties and items they see are the
 * ones `properties`, `patternProperties`, `prefixItems` and `items` leave, so
 * `additionalProperties` and `items` say the same. A node with an applicator
 * keeps them, and `pgJsonschemaDocument` refuses it.
 */
function lowerUnevaluated(node: JsonSchema): JsonSchema {
  if (APPLICATORS.some((key) => key in node)) {
    return node;
  }

  const { unevaluatedProperties, unevaluatedItems, ...rest } = node;
  const out: JsonSchema = { ...rest };

  if (
    unevaluatedProperties !== undefined &&
    rest["additionalProperties"] === undefined
  ) {
    out["additionalProperties"] = unevaluatedProperties;
  }

  // In 2020-12, items covers what prefixItems leaves; toDraft07 then makes
  // it additionalItems.
  if (unevaluatedItems !== undefined && rest["items"] === undefined) {
    out["items"] = unevaluatedItems;
  }

  return out;
}

/** Keywords that only describe; draft-07 may ignore them next to `$ref`. */
const ANNOTATIONS = new Set([
  "$ref",
  "$comment",
  "title",
  "description",
  "default",
  "examples",
  "deprecated",
  "readOnly",
  "writeOnly",
]);

/**
 * Draft-07 ignores every keyword next to `$ref`, where 2020-12 applies them, so
 * a `$ref` with other assertions moves into an `allOf` of its own.
 */
function refAlone(node: JsonSchema): JsonSchema {
  if (
    node["$ref"] === undefined ||
    Object.keys(node).every((key) => ANNOTATIONS.has(key))
  ) {
    return node;
  }

  const { $ref, ...rest } = node;
  const allOf = isList(rest["allOf"]) ? rest["allOf"] : [];

  return { ...rest, allOf: [{ $ref }, ...allOf] };
}

/** A `format` the database copy left out with no `pattern` to check it. */
export interface UncheckedFormat {
  readonly format: string;
  readonly path: string;
}

/**
 * The document a pg_jsonschema check embeds: `schema` lowered to draft-07
 * (`prefixItems` becomes the array form of `items`, `dependentRequired` becomes
 * `dependencies`, `$defs` becomes `definitions`), without `format`.
 * pg_jsonschema 0.3.3 asserts some formats and 0.3.4 none, so a check that kept
 * `format` would loosen on an extension upgrade; a `pattern` next to it (Zod
 * emits one for `z.email()`, `z.uuid()`, `z.iso.date()` and `z.iso.datetime()`)
 * keeps checking. Throws for a keyword draft-07 cannot express, naming `label`
 * and the keyword's path.
 */
export function pgJsonschemaDocument(
  schema: Readonly<JsonSchema>,
  label: string,
): {
  readonly schema: JsonSchema;
  readonly uncheckedFormats: UncheckedFormat[];
} {
  const unsupported: string[] = [];
  // SAFETY: eachSchema returns an object for an object input.
  const lowerable = eachSchema(schema, "", lowerUnevaluated) as JsonSchema;

  eachSchema(lowerable, "", (node, path) => {
    for (const key of Object.keys(node)) {
      if (UNSUPPORTED.has(key)) {
        unsupported.push(`${key} at ${path === "" ? "/" : path}`);
      }
    }

    return node;
  });

  if (unsupported.length > 0) {
    throw new TypeError(
      `${label}: pg_jsonschema checks by draft-07 rules and would ignore ${unsupported.join(", ")}, so the database would accept values the schema rejects. Express it with draft-07 keywords (additionalProperties instead of unevaluatedProperties, items and additionalItems for a tuple), or keep the schema out of the database check.`,
    );
  }

  const uncheckedFormats: UncheckedFormat[] = [];

  const lowered = eachSchema(toDraft07(lowerable), "", (node, path) => {
    const { format, ...rest } = node;

    if (format !== undefined && typeof rest["pattern"] !== "string") {
      uncheckedFormats.push({
        format: String(format),
        path: path === "" ? "/" : path,
      });
    }

    return refAlone(format === undefined ? node : rest);
  });

  // toDraft07 does not walk every position (the items of a draft-07 tuple),
  // so a 2020-12 keyword nested there survives; refuse it like the others.
  eachSchema(lowered, "", (node, path) => {
    for (const key of Object.keys(node)) {
      if (LOWERED.has(key)) {
        unsupported.push(`${key} at ${path === "" ? "/" : path}`);
      }
    }

    return node;
  });

  if (unsupported.length > 0) {
    throw new TypeError(
      `${label}: ${unsupported.join(", ")} sits where better-supabase cannot rewrite it to draft-07, and pg_jsonschema would ignore it. Use the draft-07 form of the keyword there.`,
    );
  }

  return {
    // SAFETY: eachSchema returns an object for an object input.
    schema: { $schema: PG_JSONSCHEMA_DIALECT, ...(lowered as JsonSchema) },
    uncheckedFormats,
  };
}
