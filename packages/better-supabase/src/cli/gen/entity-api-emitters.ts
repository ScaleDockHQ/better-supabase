import { posix } from "node:path";

import type { EntityApiOperation } from "../../blocks/index.ts";
import type { ApiFile, EntityApiEmitter } from "./entity-api-shared.ts";

import {
  bodyLines,
  editableHeader,
  fillCall,
  listExport,
  listModule,
  relativeImport,
  schemaImports,
  serverImport,
} from "./entity-api-shared.ts";
import { camelOf } from "./renamed-blocks.ts";
import { q } from "./shared.ts";

/**
 * Next.js route handlers: `<appDir><basePath>/<path>/route.ts` with `GET`
 * (list) and `POST` (create), and `<path>/[id]/route.ts` with `GET`, `PATCH`
 * and `DELETE`. Each calls the block's client through `bsb.route`, so the
 * caller's token, RLS and the block's own checks decide, and an error is a
 * Problem Details response.
 */
/**
 * The tool's `permission` (required by `createMcp`): the block's declared key,
 * or an explicit `null` when it declares none and its own checks and RLS
 * decide.
 */
function permissionLines(key: string | undefined): readonly string[] {
  return key === undefined
    ? [
        "    // The block declares no permission key: its own checks and RLS decide.",
        "    permission: null,",
      ]
    : [`    permission: ${JSON.stringify(key)},`];
}

export const NEXT_ROUTES: EntityApiEmitter = {
  apiVersion: 1,
  id: "next",
  render(context) {
    return context.entities.flatMap((entity): ApiFile[] => {
      const folder = posix.join(
        context.appDir,
        context.basePath.replace(/^\//, ""),
        entity.path,
      );

      const url = `${context.basePath}/${entity.path}`;

      const has = (operation: EntityApiOperation) =>
        entity.operations.includes(operation);

      const callOf = (operation: EntityApiOperation): string =>
        `db.${entity.client}.${entity.calls[operation] ?? ""}`;

      const ctx = (operation: EntityApiOperation, extra: string): string =>
        `{ db${entity.tenant[operation] === true ? ", tenant" : ""}${extra} }`;

      const options = (operation: EntityApiOperation): string =>
        entity.tenant[operation] === true ? "\n  { requireTenant: true }," : "";

      const handler = (
        method: string,
        operation: EntityApiOperation,
        doc: string,
        body: readonly string[],
        item: boolean,
      ): readonly string[] => {
        const tenant = entity.tenant[operation] === true;

        const generics = item
          ? `<{ id: string }${tenant ? ", true" : ""}>`
          : "";

        const asynchronous = body.some((line) => line.includes("await"));
        const reads = body.some((line) => line.includes("request"));

        return [
          `/** ${doc} */`,
          `export const ${method} = bsb.route${generics}(`,
          `  ${asynchronous ? "async " : ""}(${reads ? "request" : "_request"}, ${ctx(operation, item ? ", params" : "")}) => {`,
          ...(item ? ["    const { id } = params;", ""] : []),
          ...body,
          `    return ${callOf(operation)};`,
          `  },${options(operation)}`,
          ");",
          "",
        ];
      };

      const files: ApiFile[] = [];
      const collection = (["list", "create"] as const).filter(has);
      const items = (["get", "update", "delete"] as const).filter(has);

      if (collection.length > 0) {
        const path = posix.join(folder, "route.ts");
        const schemas = schemaImports(entity, collection);
        const usesList = has("list");

        const core = [
          ...(usesList ? ["dbError", "err"] : []),
          ...(has("create") ? ["validate"] : []),
        ];

        files.push({
          path,
          editable: true,
          contents: [
            editableHeader(entity.entity),
            "",
            `import { ${core.join(", ")} } from "better-supabase";`,
            ...schemas.lines,
            "",
            serverImport(context.server),
            ...(usesList
              ? [
                  "",
                  `import { ${listExport(entity)} } from ${q(relativeImport(path, listModule(context, entity)))};`,
                ]
              : []),
            "",
            ...(schemas.consts.length > 0 ? [...schemas.consts, ""] : []),
            ...(usesList
              ? handler(
                  "GET",
                  "list",
                  `\`GET ${url}\`: one keyset page of \`${entity.entity}\` as the caller, with \`q\`, \`sort\`, \`limit\`, \`after\` and one parameter per filter.`,
                  [
                    `    const query = ${listExport(entity)}.parse(request.nextUrl.searchParams);`,
                    "",
                    "    if (!query.ok) {",
                    '      return err(dbError("validation", "Invalid list query", { issues: query.issues }));',
                    "    }",
                    "",
                  ],
                  false,
                )
              : []),
            ...(has("create")
              ? handler(
                  "POST",
                  "create",
                  `\`POST ${url}\`: creates a \`${entity.entity}\` from the JSON body.`,
                  bodyLines("input", entity.singular),
                  false,
                )
              : []),
          ].join("\n"),
        });
      }

      if (items.length > 0) {
        const path = posix.join(folder, "[id]", "route.ts");
        const schemas = schemaImports(entity, items);

        files.push({
          path,
          editable: true,
          contents: [
            editableHeader(entity.entity),
            "",
            ...(has("update")
              ? ['import { validate } from "better-supabase";']
              : []),
            ...schemas.lines,
            ...(has("update") ? [""] : []),
            serverImport(context.server),
            "",
            ...(schemas.consts.length > 0 ? [...schemas.consts, ""] : []),
            ...(has("get")
              ? handler(
                  "GET",
                  "get",
                  `\`GET ${url}/{id}\`: one \`${entity.entity}\` the caller can read.`,
                  [],
                  true,
                )
              : []),
            ...(has("update")
              ? handler(
                  "PATCH",
                  "update",
                  `\`PATCH ${url}/{id}\`: changes the keys the JSON body sets.`,
                  bodyLines("change", entity.singular),
                  true,
                )
              : []),
            ...(has("delete")
              ? handler(
                  "DELETE",
                  "delete",
                  `\`DELETE ${url}/{id}\`: deletes the \`${entity.entity}\`.`,
                  [],
                  true,
                )
              : []),
          ].join("\n"),
        });
      }

      return files;
    });
  },
};

/** The TypeScript type and field spec of one list argument of a tool. */
function listArgument(
  name: string,
  kind: "string" | "integer" | "array",
  description: string,
): { readonly type: string; readonly field: string } {
  const spec =
    kind === "array"
      ? `{ kind: "string", array: true, optional: true, description: ${q(description)} }`
      : kind === "integer"
        ? `{ kind: "integer", optional: true, minimum: 1, description: ${q(description)} }`
        : `{ kind: "string", optional: true, description: ${q(description)} }`;

  const type =
    kind === "array"
      ? "readonly string[]"
      : kind === "integer"
        ? "number"
        : "string";

  return {
    type: `  readonly ${name}?: ${type};`,
    field: `    ${name}: ${spec},`,
  };
}

/**
 * `<dir>/<name>.mcp.ts`: one MCP tool per operation, for `createMcp(...)
 * .tool(...)`. Each declares an `input` schema, so the server validates the
 * arguments and derives their JSON Schema, and runs the same call as its route,
 * as the MCP caller.
 */
export const MCP_TOOLS: EntityApiEmitter = {
  apiVersion: 1,
  id: "mcp",
  render(context) {
    return context.entities.map((entity): ApiFile => {
      const path = posix.join(context.dir, `${entity.name}.mcp.ts`);

      const prefix = `${entity.instance}_${entity.entityKey}`.replaceAll(
        "-",
        "_",
      );

      const toolsName = `${camelOf(entity.name)}Tools`;

      const has = (operation: EntityApiOperation) =>
        entity.operations.includes(operation);

      const callOf = (operation: EntityApiOperation): string =>
        `db.${entity.client}.${fillCall(entity.templates[operation] ?? "", {
          $id: "args.id",
          $body: operation === "update" ? "args.changes" : "args",
          $query: "query.value",
          $tenant: "tenant",
        })}`;

      const tool = (
        operation: EntityApiOperation,
        description: string,
        input: string,
        annotations: string,
        body: readonly string[],
      ): readonly string[] => {
        const tenant = entity.tenant[operation] === true;

        const usesArgs =
          body.some((line) => line.includes("args")) ||
          callOf(operation).includes("args");

        return [
          `  ${operation}: {`,
          `    name: ${q(`${prefix}_${operation}`)},`,
          `    description: ${q(description)},`,
          input === "input" ? "    input," : `    input: ${input},`,
          `    annotations: ${annotations},`,
          ...permissionLines(entity.permissions[operation]),
          `    run(${usesArgs ? "args" : "_args"}: InputOf<typeof ${input}>, { db${tenant ? ", tenant" : ""} }: Context) {`,
          ...(tenant
            ? [
                "      if (tenant === undefined) {",
                "        return noTenant();",
                "      }",
                "",
              ]
            : []),
          ...body,
          `      return ${callOf(operation)};`,
          "    },",
          "  },",
        ];
      };

      const list = entity.list;

      const listArgs = list
        ? [
            ...(list.search === false
              ? []
              : [listArgument("q", "string", "Free text.")]),
            ...(list.sorts.length === 0
              ? []
              : [
                  listArgument(
                    "sort",
                    "string",
                    `\`key\` or \`key:asc|desc\`. Keys: ${list.sorts.join(", ")}.`,
                  ),
                ]),
            listArgument("limit", "integer", "The most rows to return."),
            listArgument(
              "after",
              "string",
              "The previous page's `nextCursor`, passed back unchanged.",
            ),
            ...list.filters.map((filter) =>
              listArgument(filter, "array", "Any of these values."),
            ),
          ]
        : [];

      const listNames = [
        ...(list?.search === false ? [] : ["q"]),
        ...(list === undefined || list.sorts.length === 0 ? [] : ["sort"]),
        "after",
        ...(list?.filters ?? []),
      ];

      const readOnly = "{ readOnlyHint: true, openWorldHint: false }";

      const tools = [
        ...(has("list")
          ? tool(
              "list",
              `List ${entity.path} the caller can read, one keyset page at a time.`,
              "listInput",
              readOnly,
              [
                `      const query = ${listExport(entity)}.parse({`,
                ...listNames.map((name) => `        ${name}: args.${name},`),
                "        limit: args.limit === undefined ? undefined : String(args.limit),",
                "      });",
                "",
                "      if (!query.ok) {",
                '        return err(dbError("validation", "Invalid list query", { issues: query.issues }));',
                "      }",
                "",
              ],
            )
          : []),
        ...(has("get")
          ? tool(
              "get",
              `One ${entity.singular} by id.`,
              "idInput",
              readOnly,
              [],
            )
          : []),
        ...(has("create")
          ? tool(
              "create",
              `Create a ${entity.singular}.`,
              "input",
              "{ readOnlyHint: false, destructiveHint: false, openWorldHint: false }",
              [],
            )
          : []),
        ...(has("update")
          ? tool(
              "update",
              `Change a ${entity.singular}: only the keys \`changes\` sets.`,
              "updateInput",
              "{ readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false }",
              [],
            )
          : []),
        ...(has("delete")
          ? tool(
              "delete",
              `Delete a ${entity.singular}.`,
              "idInput",
              "{ readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false }",
              [],
            )
          : []),
      ];

      const usesId = has("get") || has("delete");
      const create = has("create") ? entity.input?.export : undefined;
      const change = has("update") ? entity.change?.export : undefined;

      const blockSchemas = [create, change].filter(
        (each): each is string => each !== undefined,
      );

      const blocksImports = [
        ...(has("list") || usesId || change !== undefined
          ? ["entitySchema"]
          : []),
        ...(blockSchemas.length > 0 ? ["entityWireSchema"] : []),
      ];

      const usesTenant = Object.values(entity.tenant).some(Boolean);

      const core = has("list") || usesTenant ? ["dbError", "err"] : [];

      const idSpec =
        'id: { kind: "string", minLength: 1, description: "The record\'s id." }';

      return {
        path,
        editable: true,
        contents: [
          editableHeader(entity.entity),
          "",
          'import type { StandardSchemaV1 } from "better-supabase";',
          'import type { ClientOf } from "better-supabase/blocks";',
          `import type { ${entity.manifest} } from ${q(entity.subpath)};`,
          "",
          ...(core.length > 0
            ? [`import { ${core.join(", ")} } from "better-supabase";`]
            : []),
          ...(blocksImports.length > 0
            ? [
                `import { ${blocksImports.join(", ")} } from "better-supabase/blocks";`,
              ]
            : []),
          ...(blockSchemas.length > 0
            ? [
                `import { ${[...new Set(blockSchemas)].toSorted().join(", ")} } from ${q(entity.subpath)};`,
              ]
            : []),
          ...(has("list")
            ? [
                "",
                `import { ${listExport(entity)} } from ${q(relativeImport(path, listModule(context, entity)))};`,
              ]
            : []),
          "",
          "type InputOf<S extends StandardSchemaV1> = StandardSchemaV1.InferOutput<S>;",
          "",
          "/** What a tool reads from the MCP server's context. */",
          "interface Context {",
          `  readonly db: { readonly ${entity.client}: ClientOf<typeof ${entity.manifest}> };`,
          "  readonly tenant?: string | undefined;",
          "}",
          "",
          ...(has("list")
            ? [
                "/** The list query's parameters, as tool arguments. */",
                "const listInput = entitySchema<{",
                ...listArgs.map((each) => each.type),
                "}>({",
                "  fields: {",
                ...listArgs.map((each) => each.field.replace(/^ {4}/, "    ")),
                "  },",
                "});",
                "",
              ]
            : []),
          ...(usesId
            ? [
                "const idInput = entitySchema<{ readonly id: string }>({",
                `  fields: { ${idSpec} },`,
                "});",
                "",
              ]
            : []),
          ...(create === undefined
            ? []
            : [`const input = entityWireSchema(${create});`, ""]),
          ...(change === undefined
            ? []
            : [
                "const updateInput = entityWireSchema(",
                "  entitySchema<{",
                "    readonly id: string;",
                `    readonly changes: InputOf<typeof ${change}>;`,
                "  }>({",
                "    fields: {",
                `      ${idSpec},`,
                `      changes: { kind: "custom", schema: ${change} },`,
                "    },",
                "  }),",
                ");",
                "",
              ]),
          ...(usesTenant
            ? [
                "const noTenant = () =>",
                '  err(dbError("forbidden", "The caller has no active organization"));',
                "",
              ]
            : []),
          `/** The MCP tools of \`${entity.entity}\` by operation: add each with \`server.tool(...)\`. */`,
          `export const ${toolsName} = {`,
          ...tools,
          "};",
          "",
        ].join("\n"),
      };
    });
  },
};
