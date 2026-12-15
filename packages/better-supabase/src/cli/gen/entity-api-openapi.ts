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
 * The OpenAPI 3.2 document of the entities: one path per collection and item,
 * the block's input schemas as components, and RFC 9457 Problem Details for
 * every error response.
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
    Page: {
      type: "object",
      description: "One keyset page (ADR 0749).",
      properties: {
        items: { type: "array", items: { type: "object" } },
        nextCursor: {
          type: ["string", "null"],
          description:
            "An opaque cursor: pass it back unchanged as `after` for the next page. Null on the last page.",
        },
      },
      required: ["items"],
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

  for (const entity of context.entities) {
    const tag = entity.entity;
    const base = `${context.basePath}/${entity.path}`;
    const record = { type: "object", description: `A ${entity.singular}.` };

    const has = (operation: EntityApiOperation) =>
      entity.operations.includes(operation);

    const ok = (description: string, schema: unknown) => ({
      "200": { description, content: { "application/json": { schema } } },
    });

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

    const inputName = `${pascal(entity.path)}Input`;
    const changeName = `${pascal(entity.path)}Change`;

    if (has("create") && entity.input) {
      schemas[inputName] = bodySchema(entity.input);
    }

    if (has("update") && entity.change) {
      schemas[changeName] = bodySchema(entity.change);
    }

    const collection: Record<string, unknown> = {};

    if (has("list") && entity.list) {
      const { list } = entity;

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
                  schema: { type: "string" },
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
            schema: { type: "string" },
          })),
        ],
        responses: {
          ...ok("One page.", { $ref: "#/components/schemas/Page" }),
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
        responses: { ...ok("The new record.", record), ...problems("create") },
      };
    }

    const item: Record<string, unknown> = {};

    if (has("get")) {
      item["get"] = {
        operationId: `${entity.entity}.get`,
        tags: [tag],
        summary: `Get a ${entity.singular}`,
        responses: { ...ok("The record.", record), ...problems("get") },
      };
    }

    if (has("update")) {
      item["patch"] = {
        operationId: `${entity.entity}.update`,
        tags: [tag],
        summary: `Update a ${entity.singular}`,
        requestBody: json(changeName),
        responses: {
          ...ok("The changed record.", record),
          ...problems("update"),
        },
      };
    }

    if (has("delete")) {
      item["delete"] = {
        operationId: `${entity.entity}.delete`,
        tags: [tag],
        summary: `Delete a ${entity.singular}`,
        responses: { ...ok("Deleted.", {}), ...problems("delete") },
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
