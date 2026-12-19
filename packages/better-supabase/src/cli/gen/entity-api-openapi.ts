import { posix } from "node:path";

import type { EntityApiOperation } from "../../blocks/index.ts";
import type {
  EntityApiContext,
  EntityApiEmitter,
} from "./entity-api-shared.ts";

import { SPEC_PINS } from "../../index.ts";
import {
  API_GENERATED_HEADER,
  bodySchema,
  editableHeader,
  relativeImport,
} from "./entity-api-shared.ts";
import { q } from "./shared.ts";

const PROBLEM_STATUSES: Readonly<
  Record<EntityApiOperation, readonly string[]>
> = {
  list: ["401", "403", "422"],
  get: ["401", "403", "404"],
  create: ["400", "401", "403", "409", "422"],
  update: ["400", "401", "403", "404", "409", "412", "422"],
  delete: ["401", "403", "404", "409"],
};

const STATUS_TEXT: Readonly<Record<string, string>> = {
  "400": "The body is not JSON or the input is invalid.",
  "401": "No valid access token or session.",
  "403":
    "The caller may not do this: the block's permission check or RLS refused it.",
  "404": "No such record, or the caller can't read it.",
  "409": "The write conflicts with another record.",
  "412": "The record changed since the version the caller read.",
  "422": "The input failed validation.",
};

const pascal = (name: string): string =>
  name
    .split(/[-_.]/)
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join("");

/**
 * Derives a typed public item schema strictly from declared public payload
 * projections (never raw database tables): prefers `entity.output`, otherwise
 * projects the public fields declared on `entity.input` / `entity.change` plus
 * `id`.
 */
function itemPayloadSchema(
  entity: EntityApiContext["entities"][number],
): Record<string, unknown> {
  if (entity.output !== undefined) {
    return bodySchema(entity.output);
  }

  const properties: Record<string, unknown> = {
    id: { type: "string", description: `The ${entity.singular} identifier.` },
  };

  const required = new Set<string>(["id"]);

  for (const source of [entity.input, entity.change]) {
    if (source === undefined) {
      continue;
    }

    const projected = bodySchema(source);
    const sourceProps = projected["properties"];

    if (
      typeof sourceProps === "object" &&
      sourceProps !== null &&
      !Array.isArray(sourceProps)
    ) {
      for (const [key, value] of Object.entries(sourceProps)) {
        if (!(key in properties)) {
          properties[key] = value;
        }
      }
    }

    if (source === entity.input && Array.isArray(projected["required"])) {
      for (const field of projected["required"]) {
        if (typeof field === "string") {
          required.add(field);
        }
      }
    }
  }

  return {
    type: "object",
    description: `Public ${entity.singular} payload.`,
    properties,
    required: [...required],
    additionalProperties: false,
  };
}

/**
 * The OpenAPI 3.2 document of the entities: one path per collection and item,
 * the block's input schemas and per-operation response components, and RFC 9457
 * Problem Details for every error response.
 */
export function entityApiOpenApi(
  context: Pick<EntityApiContext, "entities" | "basePath" | "info">,
): Record<string, unknown> {
  const schemas: Record<string, unknown> = {
    Problem: {
      type: "object",
      description: "RFC 9457 Problem Details.",
      properties: {
        type: { type: "string", format: "uri-reference" },
        title: { type: "string" },
        status: { type: "integer" },
        detail: { type: "string" },
        instance: { type: "string" },
        code: { type: "string", description: "The Postgres or block code." },
        hint: { type: "string", description: "The block's hint code." },
        issues: {
          type: "array",
          description: "What failed validation, by path.",
          items: {
            type: "object",
            properties: {
              message: { type: "string" },
              path: { type: "array", items: { type: ["string", "integer"] } },
            },
            required: ["message"],
          },
        },
        errors: {
          type: "array",
          description:
            "The same findings, each with the JSON Pointer of the value at fault.",
          items: {
            type: "object",
            properties: {
              detail: { type: "string" },
              pointer: { type: "string" },
            },
            required: ["detail"],
          },
        },
      },
    },
  };

  const responses: Record<string, unknown> = Object.fromEntries(
    Object.entries(STATUS_TEXT).map(([status, description]) => [
      `Problem${status}`,
      {
        description,
        content: {
          "application/problem+json": {
            schema: { $ref: "#/components/schemas/Problem" },
          },
        },
      },
    ]),
  );

  const paths: Record<string, Record<string, unknown>> = {};

  const problems = (operation: EntityApiOperation) =>
    Object.fromEntries(
      PROBLEM_STATUSES[operation].map((status) => [
        status,
        { $ref: `#/components/responses/Problem${status}` },
      ]),
    );

  const registerResponse = (
    name: string,
    description: string,
    schemaRef: string,
  ): Record<string, unknown> => {
    responses[name] = {
      description,
      content: {
        "application/json": {
          schema: { $ref: `#/components/schemas/${schemaRef}` },
        },
      },
    };

    return { "200": { $ref: `#/components/responses/${name}` } };
  };

  for (const entity of context.entities) {
    const tag = entity.entity;
    const base = `${context.basePath}/${entity.path}`;
    const prefix = pascal(entity.path);

    const has = (operation: EntityApiOperation) =>
      entity.operations.includes(operation);

    const idParam = {
      name: "id",
      in: "path",
      required: true,
      schema: { type: "string" },
    };

    const json = (name: string) => ({
      required: true,
      content: {
        "application/json": {
          schema: { $ref: `#/components/schemas/${name}` },
        },
      },
    });

    const inputName = `${prefix}Input`;
    const changeName = `${prefix}Change`;
    const itemName = `${prefix}Item`;
    const pageName = `${prefix}Page`;
    const deleteResultName = `${prefix}DeleteResult`;

    if (has("create") && entity.input) {
      schemas[inputName] = bodySchema(entity.input);
    }

    if (has("update") && entity.change) {
      schemas[changeName] = bodySchema(entity.change);
    }

    if (has("list") || has("get") || has("create") || has("update")) {
      schemas[itemName] = itemPayloadSchema(entity);
    }

    const collection: Record<string, unknown> = {};

    if (has("list") && entity.list) {
      const { list } = entity;
      schemas[pageName] = {
        type: "object",
        description: `One keyset page of ${entity.path} (ADR 0749).`,
        properties: {
          items: {
            type: "array",
            items: { $ref: `#/components/schemas/${itemName}` },
          },
          nextCursor: {
            type: ["string", "null"],
            description:
              "An opaque cursor: pass it back unchanged as `after` for the next page. Null on the last page.",
          },
        },
        required: ["items"],
      };

      collection["get"] = {
        operationId: `${entity.entity}.list`,
        tags: [tag],
        summary: `List ${entity.path}`,
        parameters: [
          ...(list.search === false
            ? []
            : [
                {
                  name: "q",
                  in: "query",
                  description: "Free text over the searched columns.",
                  schema: { type: "string" },
                },
              ]),
          ...(list.sorts.length === 0
            ? []
            : [
                {
                  name: "sort",
                  in: "query",
                  description: `\`key\` or \`key:asc|desc\`, comma separated. Keys: ${list.sorts.join(", ")}.`,
                  style: "form",
                  explode: false,
                  schema: { type: "array", items: { type: "string" } },
                },
              ]),
          {
            name: "limit",
            in: "query",
            schema: { type: "integer", minimum: 1 },
          },
          {
            name: "after",
            in: "query",
            description:
              "The previous page's `nextCursor`, passed back unchanged.",
            schema: { type: "string" },
          },
          ...list.filters.map((filter) => ({
            name: filter,
            in: "query",
            description: "Any of these values, comma separated.",
            style: "form",
            explode: false,
            schema: { type: "array", items: { type: "string" } },
          })),
        ],
        responses: {
          ...registerResponse(`${prefix}ListResponse`, "One page.", pageName),
          ...problems("list"),
        },
      };
    }

    if (has("create")) {
      collection["post"] = {
        operationId: `${entity.entity}.create`,
        tags: [tag],
        summary: `Create a ${entity.singular}`,
        requestBody: json(inputName),
        responses: {
          ...registerResponse(
            `${prefix}CreateResponse`,
            "The new record.",
            itemName,
          ),
          ...problems("create"),
        },
      };
    }

    const item: Record<string, unknown> = {};

    if (has("get")) {
      item["get"] = {
        operationId: `${entity.entity}.get`,
        tags: [tag],
        summary: `Get a ${entity.singular}`,
        responses: {
          ...registerResponse(`${prefix}GetResponse`, "The record.", itemName),
          ...problems("get"),
        },
      };
    }

    if (has("update")) {
      item["patch"] = {
        operationId: `${entity.entity}.update`,
        tags: [tag],
        summary: `Update a ${entity.singular}`,
        requestBody: json(changeName),
        responses: {
          ...registerResponse(
            `${prefix}UpdateResponse`,
            "The changed record.",
            itemName,
          ),
          ...problems("update"),
        },
      };
    }

    if (has("delete")) {
      schemas[deleteResultName] = {
        type: "object",
        description: `Result of deleting a ${entity.singular}.`,
        additionalProperties: false,
      };
      item["delete"] = {
        operationId: `${entity.entity}.delete`,
        tags: [tag],
        summary: `Delete a ${entity.singular}`,
        responses: {
          ...registerResponse(
            `${prefix}DeleteResponse`,
            "Deleted.",
            deleteResultName,
          ),
          ...problems("delete"),
        },
      };
    }

    if (Object.keys(collection).length > 0) {
      paths[base] = collection;
    }

    if (Object.keys(item).length > 0) {
      paths[`${base}/{id}`] = { parameters: [idParam], ...item };
    }
  }

  return {
    openapi: SPEC_PINS.openapi32,
    info: context.info,
    tags: context.entities.map((entity) => ({ name: entity.entity })),
    paths,
    components: {
      schemas,
      responses,
      securitySchemes: {
        bearer: {
          type: "http",
          scheme: "bearer",
          bearerFormat: "JWT",
          description:
            "A Supabase access token. A browser sends the session cookie instead.",
        },
      },
    },
    security: [{ bearer: [] }],
  };
}

const openApiModule = (context: EntityApiContext): string =>
  posix.join(context.dir, "openapi.ts");

/**
 * `<dir>/openapi.ts` with the document, and the editable route that serves it
 * at `<basePath>/openapi.json` when the Next.js routes are written too.
 */
export const OPENAPI: EntityApiEmitter = {
  apiVersion: 1,
  id: "openapi",
  render(context) {
    const document = entityApiOpenApi(context);
    const module = openApiModule(context);

    return [
      {
        path: module,
        editable: false,
        contents: [
          API_GENERATED_HEADER,
          "",
          "/** The OpenAPI 3.2 document of the routes `gen api` writes. */",
          `export const entityApiDocument: Readonly<Record<string, unknown>> = ${JSON.stringify(document, null, 2)};`,
          "",
        ].join("\n"),
      },
    ];
  },
};

/** `<appDir><basePath>/openapi.json/route.ts`, with the Next.js routes. */
export const NEXT_OPENAPI_ROUTE: EntityApiEmitter = {
  apiVersion: 1,
  id: "next-openapi",
  render(context) {
    const path = posix.join(
      context.appDir,
      context.basePath.replace(/^\//, ""),
      "openapi.json",
      "route.ts",
    );

    return [
      {
        path,
        editable: true,
        contents: [
          editableHeader("the OpenAPI document"),
          "",
          `import { entityApiDocument } from ${q(relativeImport(path, openApiModule(context)))};`,
          "",
          `/** \`GET ${context.basePath}/openapi.json\`: the document of the generated routes. */`,
          "export function GET(): Response {",
          "  return Response.json(entityApiDocument);",
          "}",
          "",
        ].join("\n"),
      },
    ];
  },
};
