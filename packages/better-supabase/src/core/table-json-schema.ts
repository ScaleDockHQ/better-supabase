import type { StandardSchemaV1 } from "@standard-schema/spec";

import { isList } from "./guards.ts";

/** Validator for one scalar, independent of the target library. */
export type ScalarKind =
  | { readonly kind: "uuid" }
  | { readonly kind: "string" }
  | { readonly kind: "integer" }
  | { readonly kind: "number" }
  | { readonly kind: "boolean" }
  | { readonly kind: "datetime" }
  | { readonly kind: "date" }
  | { readonly kind: "instant" }
  | { readonly kind: "plainDate" }
  | { readonly kind: "plainDateTime" }
  | { readonly kind: "bigint" }
  | { readonly kind: "json" }
  | { readonly kind: "enum"; readonly values: readonly string[] }
  | { readonly kind: "unknown" };

export interface FieldOptions {
  readonly nullable?: boolean;
  /** The key may be left out. A present key never accepts `undefined`. */
  readonly optional?: boolean;
  readonly array?: boolean;
  /**
   * Element nullability when `array` is `true` and the element type is a domain
   * (`true` rejects null elements; `false` allows null elements).
   */
  readonly elementNotNull?: boolean;
  /** Bounds applied to each element of an array field. */
  readonly elementBounds?: Pick<
    FieldOptions,
    | "minimum"
    | "exclusiveMinimum"
    | "maximum"
    | "exclusiveMaximum"
    | "minLength"
    | "maxLength"
  >;
  /**
   * Filled by a block extension (`updatedAtExtension()`,
   * `createdByExtension()`, `trashExtension()`).
   */
  readonly readOnly?: boolean;
  readonly description?: string;
  readonly examples?: readonly unknown[];
  readonly minimum?: number;
  readonly exclusiveMinimum?: number;
  readonly maximum?: number;
  readonly exclusiveMaximum?: number;
  readonly minLength?: number;
  readonly maxLength?: number;
  /** Validates a typed jsonb column; its JSON Schema is used when it has one. */
  readonly schema?: StandardSchemaV1;
}

/**
 * One column of a table schema. `custom` is a jsonb column with a TypeScript
 * type from the config and no schema: any value except `undefined` passes.
 * `object` is a composite type, or a page and aggregate wrapper.
 */
export type FieldSpec = (
  | ScalarKind
  | { readonly kind: "custom" }
  | {
      readonly kind: "object";
      readonly fields: Readonly<Record<string, FieldSpec>>;
    }
) &
  FieldOptions;

export interface TableSchemaSpec {
  readonly title?: string;
  readonly description?: string;
  readonly fields: Readonly<Record<string, FieldSpec>>;
  /**
   * What to do with a key the schema does not name. `strip` (the default) drops
   * it. `reject` fails the value, which catches a column that leaked into a
   * payload.
   */
  readonly unknownKeys?: "strip" | "reject";
}

export type JsonSchema = Record<string, unknown>;

type ScalarField = Exclude<FieldSpec, { readonly kind: "object" }>;

/** JSON Schema for one scalar. Codec values are described by their wire form. */
export function scalarJsonSchema(kind: ScalarField): JsonSchema {
  switch (kind.kind) {
    case "uuid": {
      return { type: "string", format: "uuid" };
    }

    case "string": {
      return { type: "string" };
    }

    case "integer": {
      return { type: "integer" };
    }

    case "number": {
      return { type: "number" };
    }

    case "boolean": {
      return { type: "boolean" };
    }

    case "datetime": {
      return { type: "string", format: "date-time" };
    }

    case "date": {
      return { type: "string", format: "date" };
    }

    case "instant": {
      return { type: "string", format: "date-time" };
    }

    case "plainDate": {
      return { type: "string", format: "date" };
    }

    case "plainDateTime": {
      return {
        type: "string",
        pattern: "^\\d{4}-\\d{2}-\\d{2}[T ]\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?$",
      };
    }

    case "bigint": {
      return { type: "string", pattern: "^-?\\d+$" };
    }

    case "json":
    case "unknown":
    case "custom": {
      return {};
    }

    case "enum": {
      return { type: "string", enum: [...kind.values] };
    }

    default: {
      const exhaustive: never = kind;

      return exhaustive;
    }
  }
}

function withNullable(schema: JsonSchema): JsonSchema {
  if (Object.keys(schema).length === 0) {
    return schema;
  }

  const { enum: values, ...rest } = schema;

  if (isList(values)) {
    return { ...rest, type: ["string", "null"], enum: [...values, null] };
  }

  return typeof schema["type"] === "string"
    ? { ...schema, type: [schema["type"], "null"] }
    : { anyOf: [schema, { type: "null" }] };
}

/** Wraps a column's schema for arrays and `null`. */
function columnJsonSchema(
  base: JsonSchema,
  field: Pick<FieldOptions, "array" | "nullable" | "elementNotNull">,
): JsonSchema {
  const item =
    field.array && field.elementNotNull === false ? withNullable(base) : base;

  const schema = field.array ? { type: "array", items: item } : base;

  return field.nullable ? withNullable(schema) : schema;
}

const BOUND_KEYS = [
  "minimum",
  "exclusiveMinimum",
  "maximum",
  "exclusiveMaximum",
  "minLength",
  "maxLength",
] as const;

export function propertySchema(field: FieldSpec, base: JsonSchema): JsonSchema {
  const bounds: JsonSchema = {};

  const source =
    field.array && field.elementBounds !== undefined
      ? field.elementBounds
      : field;

  for (const key of BOUND_KEYS) {
    const value = source[key];

    if (value !== undefined) {
      bounds[key] = value;
    }
  }

  const schema = {
    ...columnJsonSchema({ ...base, ...bounds }, field),
    ...(field.description === undefined
      ? {}
      : { description: field.description }),
    ...(field.examples === undefined ? {} : { examples: [...field.examples] }),
  };

  return field.readOnly ? { ...schema, readOnly: true } : schema;
}

/**
 * The JSON Schema object for a table shape. `nested` converts a typed jsonb
 * column's own schema; without it those columns accept any value.
 */
export function tableJsonSchema(
  spec: TableSchemaSpec,
  nested?: (schema: StandardSchemaV1) => JsonSchema | undefined,
): JsonSchema {
  const properties: Record<string, JsonSchema> = {};
  const required: string[] = [];

  for (const [name, field] of Object.entries(spec.fields)) {
    const base =
      (field.schema && nested?.(field.schema)) ??
      // SAFETY: `gen` expands composite fields before this runs. The runtime
      // document has no object fields, and the cast is erased.
      scalarJsonSchema(field as ScalarField);

    properties[name] = propertySchema(field, base);

    if (!field.optional) {
      required.push(name);
    }
  }

  return {
    ...(spec.title === undefined ? {} : { title: spec.title }),
    ...(spec.description === undefined
      ? {}
      : { description: spec.description }),
    type: "object",
    properties,
    ...(required.length > 0 ? { required } : {}),
    additionalProperties: false,
  };
}
