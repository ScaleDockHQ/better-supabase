import type {
  StandardJSONSchemaV1,
  StandardSchemaV1,
} from "@standard-schema/spec";

import type { FieldSpec } from "../core/table-json-schema.ts";
import type { EntitySchema } from "./entity-schema.ts";

import { isList, isRecord } from "../core/guards.ts";
import { TEMPORAL_MISSING, optionalTemporal } from "../core/temporal.ts";

/**
 * A Standard Schema over the JSON form of an entity input, as an HTTP body or
 * an MCP tool call carries it. It turns ISO 8601 strings into Temporal values
 * and integer strings into `bigint`s, by the fields of `schema`, then validates
 * with `schema`. Its JSON Schema is the one `schema` describes, which is
 * already the JSON form.
 */
export interface EntityWireSchema<T> {
  readonly "~standard": StandardSchemaV1.Props<unknown, T> &
    StandardJSONSchemaV1.Props<unknown, T>;
}

type Issue = StandardSchemaV1.Issue;

type Path = readonly PropertyKey[];

const INTEGER = /^-?\d+$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

function temporalOf(
  value: unknown,
  kind: "plainDate" | "plainDateTime" | "instant",
  path: Path,
  issues: Issue[],
): unknown {
  if (typeof value !== "string") {
    return value;
  }

  const namespace = optionalTemporal();

  if (namespace === undefined) {
    issues.push({ message: TEMPORAL_MISSING, path });

    return value;
  }

  try {
    switch (kind) {
      case "plainDate": {
        if (!DATE.test(value)) {
          throw new RangeError(value);
        }

        return namespace.PlainDate.from(value);
      }

      case "plainDateTime": {
        return namespace.PlainDateTime.from(value);
      }

      case "instant": {
        return namespace.Instant.from(value);
      }

      default: {
        const unreachable: never = kind;

        return unreachable;
      }
    }
  } catch {
    issues.push({
      message:
        kind === "plainDate"
          ? "Expected an ISO 8601 date"
          : kind === "instant"
            ? "Expected an ISO 8601 date-time with an offset"
            : "Expected an ISO 8601 date-time",
      path,
    });

    return value;
  }
}

/** The fields of a nested entity schema (`moneyField`), when it has a spec. */
function nestedFields(
  field: FieldSpec,
): Readonly<Record<string, FieldSpec>> | undefined {
  if (field.kind === "object") {
    return field.fields;
  }

  const nested: unknown = field.schema;

  if (isRecord(nested) && isRecord(nested["spec"])) {
    const fields: unknown = nested["spec"]["fields"];

    // SAFETY: an EntitySchema's spec holds FieldSpecs by name.
    return isRecord(fields)
      ? (fields as Readonly<Record<string, FieldSpec>>)
      : undefined;
  }

  return undefined;
}

function decodeOne(
  field: FieldSpec,
  value: unknown,
  path: Path,
  issues: Issue[],
): unknown {
  if (value === null || value === undefined) {
    return value;
  }

  if (
    field.kind === "plainDate" ||
    field.kind === "plainDateTime" ||
    field.kind === "instant"
  ) {
    return temporalOf(value, field.kind, path, issues);
  }

  if (field.kind === "bigint") {
    if (typeof value === "string" && INTEGER.test(value)) {
      return BigInt(value);
    }

    return typeof value === "number" && Number.isSafeInteger(value)
      ? BigInt(value)
      : value;
  }

  const fields = nestedFields(field);

  return fields === undefined
    ? value
    : decodeObject(fields, value, path, issues);
}

function decodeField(
  field: FieldSpec,
  value: unknown,
  path: Path,
  issues: Issue[],
): unknown {
  return field.array === true && isList(value)
    ? value.map((item, index) =>
        decodeOne(field, item, [...path, index], issues),
      )
    : decodeOne(field, value, path, issues);
}

function decodeObject(
  fields: Readonly<Record<string, FieldSpec>>,
  value: unknown,
  path: Path,
  issues: Issue[],
): unknown {
  if (!isRecord(value)) {
    return value;
  }

  const out: Record<string, unknown> = { ...value };

  for (const [name, field] of Object.entries(fields)) {
    if (Object.hasOwn(value, name)) {
      out[name] = decodeField(field, value[name], [...path, name], issues);
    }
  }

  return out;
}

/**
 * The JSON form of a block's input schema, for request bodies and tool
 * arguments: `{ "startsOn": "2027-01-01", "value": { "amount": "1200" } }`
 * parses to a `Temporal.PlainDate` and a `bigint` before `schema` validates it.
 * A string that is no ISO 8601 value is an issue at its path.
 *
 * ```ts
 * import { contractInputSchema } from "better-supabase/blocks/contracts";
 * import { entityWireSchema } from "better-supabase/blocks";
 *
 * const body = await validate(
 *   entityWireSchema(contractInputSchema),
 *   await request.json(),
 * );
 * ```
 */
export function entityWireSchema<T>(
  schema: EntitySchema<T>,
): EntityWireSchema<T> {
  const typed = schema["~standard"];

  const validate = (
    input: unknown,
  ): StandardSchemaV1.Result<T> | Promise<StandardSchemaV1.Result<T>> => {
    const issues: Issue[] = [];
    const decoded = decodeObject(schema.spec.fields, input, [], issues);

    return issues.length > 0 ? { issues } : typed.validate(decoded);
  };

  return {
    "~standard": {
      version: 1,
      vendor: "better-supabase",
      validate,
      jsonSchema: typed.jsonSchema,
    },
  };
}
