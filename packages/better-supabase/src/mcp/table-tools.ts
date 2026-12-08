import type { ResourceHandler } from "../server/resource-types.ts";
import type { ResourceOperation } from "../spec/model.ts";
import type { Json } from "./json-rpc.ts";
import type { ToolAnnotations, ToolInfo } from "./protocol.ts";
import type { ListBudget } from "./result-budget.ts";

import { pageInputSchema, pageSchema } from "../spec/resource-schemas.ts";

/**
 * The operations a table in `resources` gets tools for when it sets no
 * `operations` of its own: `read` (`list` and `get`, the default), `all` (every
 * operation the table serves) or a list. Views get only `list` and `get`.
 */
export type TableOperations = "read" | "all" | readonly ResourceOperation[];

const READ_OPERATIONS: readonly ResourceOperation[] = ["list", "get"];

/** The operations a resource without its own `operations` gets tools for. */
export function defaultOperations(
  setting: TableOperations,
  view: boolean,
): readonly ResourceOperation[] | undefined {
  if (setting === "all") {
    return undefined;
  }

  const wanted = setting === "read" ? READ_OPERATIONS : setting;

  return view
    ? wanted.filter((operation) => READ_OPERATIONS.includes(operation))
    : wanted;
}

const ANNOTATIONS: { readonly [K in ResourceOperation]: ToolAnnotations } = {
  list: { readOnlyHint: true, openWorldHint: false },
  get: { readOnlyHint: true, openWorldHint: false },
  create: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
  update: {
    readOnlyHint: false,
    destructiveHint: true,
    idempotentHint: true,
    openWorldHint: false,
  },
  delete: {
    readOnlyHint: false,
    destructiveHint: true,
    idempotentHint: true,
    openWorldHint: false,
  },
};

export function tableTools(
  resource: ResourceHandler<unknown>,
  defs: Readonly<Record<string, Json>>,
  { maxRows }: Required<ListBudget>,
): { info: ToolInfo; operation: ResourceOperation }[] {
  const { table, keyParam } = resource;
  const row = defs[`${table}Row`] ?? { type: "object" };

  // SAFETY: toJsonSchema writes row schemas with a properties object of JSON Schemas.
  const key: Json | undefined = keyParam
    ? ((row["properties"] as Record<string, Json> | undefined)?.[keyParam] ?? {
        type: "string",
      })
    : undefined;

  const keyInput = (more: Json = {}): Json => ({
    type: "object",
    properties: { [keyParam!]: key, ...more },
    required: [keyParam!, ...Object.keys(more)],
    additionalProperties: false,
  });

  const cursor = resource.pagination === "cursor";
  const page: Json = pageSchema(row, cursor);
  const tools: { info: ToolInfo; operation: ResourceOperation }[] = [];

  const add = (
    operation: ResourceOperation,
    description: string,
    inputSchema: Json,
    outputSchema?: Json,
  ): void => {
    tools.push({
      operation,
      info: {
        name: `${table}_${operation}`,
        title: `${operation[0]!.toUpperCase()}${operation.slice(1)} ${table}`,
        description,
        inputSchema,
        ...(outputSchema ? { outputSchema } : {}),
        annotations: ANNOTATIONS[operation],
      },
    });
  };

  for (const operation of resource.operations) {
    switch (operation) {
      case "list": {
        // SAFETY: list schemas are JSON Schema objects.
        const { $schema: _, ...listSchema } = (resource.list?.jsonSchema ??
          pageInputSchema(cursor, maxRows)) as Record<string, unknown>;

        add(
          "list",
          `List ${table} rows visible to the caller, one page at a time, at most ${String(maxRows)} rows per call.`,
          listSchema,
          page,
        );
        break;
      }

      case "get": {
        if (keyParam) {
          add("get", `Get one ${table} row by ${keyParam}.`, keyInput(), row);
        }

        break;
      }

      case "create": {
        add(
          "create",
          `Create a ${table} row. Returns the created row.`,
          defs[`${table}Insert`] ?? { type: "object" },
          row,
        );
        break;
      }

      case "update": {
        if (keyParam) {
          add(
            "update",
            `Update the columns in "patch" on one ${table} row.`,
            keyInput({ patch: defs[`${table}Update`] ?? { type: "object" } }),
            row,
          );
        }

        break;
      }

      case "delete": {
        if (keyParam) {
          add("delete", `Delete one ${table} row by ${keyParam}.`, keyInput());
        }

        break;
      }

      default: {
        const unknown: never = operation;
        throw new TypeError(`Unknown operation ${String(unknown)}`);
      }
    }
  }

  return tools;
}
