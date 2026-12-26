import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlocksInput } from "../../../src/config/index.ts";

import { runGenApi as runGenApiUnchecked } from "../../../src/cli/commands/gen-api.ts";
import { applyPlan, APP_EDITED } from "../../../src/cli/core/files.ts";
import { sameSource } from "../../../src/cli/core/source-hash.ts";
import { entityApiOpenApi } from "../../../src/cli/gen/entity-api-openapi.ts";
import { resolveApiEntity } from "../../../src/cli/gen/entity-api-shared.ts";
import {
  emitEntityApi,
  entityApiContext,
} from "../../../src/cli/gen/entity-api.ts";
import { validateDocument } from "../../../src/cli/spec/validate.ts";
import { resolveConfig } from "../../../src/config/resolve.ts";
import { dbError } from "../../../src/core/errors.ts";
import { err, ok } from "../../../src/core/result.ts";
import { checkingData } from "../data-validator.ts";

const runGenApi = checkingData("gen api", runGenApiUnchecked);

const INSTALLED: BlocksInput = {
  memberships: {},
  permissions: {},
  contracts: {},
  incidents: {},
};

const config = (entityApi: object, blocks: BlocksInput = INSTALLED) =>
  resolveConfig(
    {
      blocks,
      gen: {
        entityApi: {
          entities: ["contracts.contract"],
          basePath: "/api/blocks",
          appDir: "app",
          ...entityApi,
        },
      },
    },
    "/project",
  );

describe("resolveApiEntity", () => {
  it("reads the calls, schemas and list surface from the block", () => {
    const entity = resolveApiEntity(config({}), "contracts.contract");

    expect(entity.path).toBe("contracts");
    expect(entity.client).toBe("contracts");
    expect(entity.operations).toStrictEqual([
      "list",
      "get",
      "create",
      "update",
    ]);

    expect(entity.calls.create).toBe(
      "create({ organizationId: tenant, input: body.data })",
    );

    expect(entity.tenant).toStrictEqual({
      list: true,
      get: false,
      create: true,
      update: false,
    });

    // The contracts block declares no `entities.contract.permissions`.
    expect(entity.permissions).toStrictEqual({});
    expect(entity.input?.export).toBe("contractInputSchema");
    expect(entity.change?.export).toBe("contractChangesSchema");
    expect(entity.list?.filters).toContain("status");
  });

  it("says what is missing", () => {
    expect(() =>
      resolveApiEntity(
        config({}, { memberships: {}, permissions: {} }),
        "contracts.contract",
      ),
    ).toThrow(/block "contracts" is not installed/);

    expect(() =>
      resolveApiEntity(config({}), "contracts.contract_obligation"),
    ).toThrow(/declares no `api` for "contract_obligation"/);

    expect(() =>
      resolveApiEntity(config({}), {
        entity: "contracts.contract",
        operations: ["delete"],
      }),
    ).toThrow(/declares no delete call/);

    expect(() => resolveApiEntity(config({}), "contracts")).toThrow(
      /is not `<instance>.<entity>`/,
    );
  });

  it("takes a subset of operations and another path", () => {
    const entity = resolveApiEntity(config({}), {
      entity: "contracts.contract",
      operations: ["get"],
      path: "agreements",
    });

    expect(entity.path).toBe("agreements");
    expect(Object.keys(entity.calls)).toStrictEqual(["get"]);
  });
});

describe("emitEntityApi", () => {
  it("writes the routes, the list query, the document and the tools", () => {
    const files = emitEntityApi(entityApiContext(config({})));

    expect(files.map((file) => [file.path, file.editable])).toStrictEqual([
      ["src/lib/supabase/api/contracts.list.ts", false],
      ["app/api/blocks/contracts/route.ts", true],
      ["app/api/blocks/contracts/[id]/route.ts", true],
      ["app/api/blocks/openapi.json/route.ts", true],
      ["src/lib/supabase/api/openapi.ts", false],
      ["src/lib/supabase/api/contracts.mcp.ts", true],
    ]);

    const collection = files[1]?.contents ?? "";

    expect(collection).toMatch(/^\/\/ Written by `better-supabase gen api`/);
    expect(collection).toMatch(/^\/\/ @bsb-hash sha256:[0-9a-f]{64}$/m);
    expect(collection).toContain(
      "return db.contracts.page({ ...query.value, organizationId: tenant });",
    );
    expect(collection).toContain("{ requireTenant: true }");
    expect(collection).not.toContain("service");

    // `createMcp` requires each tool's `permission`; a block that declares no
    // key gets an explicit `null`, so its own checks and RLS decide.
    const tools = files[5]?.contents ?? "";

    expect(tools.match(/^ {4}permission: null,$/gm)).toHaveLength(4);
  });

  it("writes only the emitters the config names", () => {
    const files = emitEntityApi(
      entityApiContext(config({ emitters: ["openapi"] })),
    );

    expect(files.map((file) => file.path)).toStrictEqual([
      "src/lib/supabase/api/openapi.ts",
    ]);

    expect(() =>
      emitEntityApi(entityApiContext(config({ emitters: ["hono"] }))),
    ).toThrow(/"hono" is not one of next, openapi, mcp/);
  });

  it("refuses two entities on one path", () => {
    expect(() =>
      entityApiContext(
        config({
          entities: [
            "contracts.contract",
            { entity: "incidents.incident", path: "contracts" },
          ],
        }),
      ),
    ).toThrow(/two entities are served at "contracts"/);
  });
});

describe("entityApiOpenApi", () => {
  it("validates against the OpenAPI 3.2 schema, with Problem Details errors", async () => {
    const context = entityApiContext(
      config({ entities: ["contracts.contract", "incidents.incident"] }),
    );

    const document = entityApiOpenApi(context);

    expect(await validateDocument("openapi", "3.2", document)).toStrictEqual(
      [],
    );

    expect(Object.keys(document["paths"] ?? {})).toStrictEqual([
      "/api/blocks/contracts",
      "/api/blocks/contracts/{id}",
      "/api/blocks/incidents",
      "/api/blocks/incidents/{id}",
    ]);

    expect(document).toMatchObject({
      paths: {
        "/api/blocks/contracts": {
          post: {
            requestBody: {
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/ContractsInput" },
                },
              },
            },
            responses: {
              "422": { $ref: "#/components/responses/Problem422" },
              "403": { $ref: "#/components/responses/Problem403" },
            },
          },
        },
      },
      components: {
        responses: {
          Problem422: {
            content: { "application/problem+json": { schema: {} } },
          },
          ContractsListResponse: {
            content: {
              "application/json": {
                schema: { $ref: "#/components/schemas/ContractsPage" },
              },
            },
          },
          ContractsGetResponse: {
            content: {
              "application/json": {
                schema: { $ref: "#/components/schemas/ContractsItem" },
              },
            },
          },
          ContractsCreateResponse: {
            content: {
              "application/json": {
                schema: { $ref: "#/components/schemas/ContractsItem" },
              },
            },
          },
          ContractsUpdateResponse: {
            content: {
              "application/json": {
                schema: { $ref: "#/components/schemas/ContractsItem" },
              },
            },
          },
        },
        schemas: {
          ContractsPage: {
            properties: {
              items: {
                type: "array",
                items: { $ref: "#/components/schemas/ContractsItem" },
              },
            },
          },
          ContractsItem: { type: "object", additionalProperties: false },
        },
      },
    });

    // No generic untyped Page schema remains.
    const schemas = (
      document["components"] as { schemas: Record<string, unknown> }
    ).schemas;

    expect(schemas["Page"]).toBeUndefined();

    // Comma-separated filters and sort use form/explode:false array encoding.
    const listOp = (
      document["paths"] as Record<string, Record<string, unknown>>
    )["/api/blocks/contracts"]!["get"] as {
      parameters: {
        name: string;
        style?: string;
        explode?: boolean;
        schema: Record<string, unknown>;
      }[];
      responses: Record<string, unknown>;
    };

    expect(listOp.responses["200"]).toEqual({
      $ref: "#/components/responses/ContractsListResponse",
    });

    const filterParams = listOp.parameters.filter(
      (param) => !["q", "limit", "after"].includes(param.name),
    );

    expect(filterParams.length).toBeGreaterThan(0);

    for (const param of filterParams) {
      expect(param.style).toBe("form");
      expect(param.explode).toBe(false);
      expect(param.schema).toEqual({
        type: "array",
        items: { type: "string" },
      });
    }
  });

  it("derives item schemas from an explicit public output projection", async () => {
    const context = entityApiContext(
      config({ entities: ["contracts.contract"] }),
    );

    const projected = {
      ...context,
      entities: context.entities.map((entity) => ({
        ...entity,
        output: {
          title: "ContractPublic",
          fields: {
            id: { kind: "string" as const },
            title: { kind: "string" as const },
          },
          jsonSchema: {
            type: "object",
            properties: { id: { type: "string" }, title: { type: "string" } },
            required: ["id", "title"],
            additionalProperties: false,
          },
        },
      })),
    };

    const document = entityApiOpenApi(projected);

    expect(await validateDocument("openapi", "3.2", document)).toStrictEqual(
      [],
    );

    const schemas = (
      document["components"] as { schemas: Record<string, unknown> }
    ).schemas;

    expect(schemas["ContractsItem"]).toEqual({
      type: "object",
      properties: { id: { type: "string" }, title: { type: "string" } },
      required: ["id", "title"],
      additionalProperties: false,
    });
  });
});

describe("the editable files", () => {
  let root: string;

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-gen-api-"));
  });

  afterAll(async () => {
    await rm(root, { recursive: true, force: true });
  });

  it("keeps a file the app edited and treats formatting as no edit", async () => {
    const [, route] = emitEntityApi(entityApiContext(config({})));

    if (route === undefined) {
      throw new Error("no route");
    }

    const plan = (contents: string) => ({
      root,
      regenerate: "better-supabase gen api",
      files: [
        {
          path: route.path,
          contents,
          policy: "editable" as const,
          same: sameSource,
        },
      ],
    });

    await applyPlan(plan(route.contents), {});

    const reformatted = route.contents
      .replaceAll("  ", "    ")
      .replaceAll(" }", ", }");

    await writeFile(join(root, route.path), reformatted);

    const formatted = await applyPlan(plan(route.contents), {});

    expect(formatted.changes[0]?.outcome).toBe("unchanged");

    await writeFile(
      join(root, route.path),
      `${route.contents}\nexport const dynamic = "force-dynamic";\n`,
    );

    const edited = await applyPlan(plan(`${route.contents}\n// next\n`), {});

    expect(edited.changes[0]).toMatchObject({
      outcome: "skip",
      reason: APP_EDITED,
    });

    await writeFile(join(root, route.path), "export {};\n");

    const foreign = await applyPlan(plan(route.contents), {});

    expect(foreign.changes[0]?.outcome).toBe("skip");
    expect(foreign.changes[0]?.reason).not.toBe(APP_EDITED);
  });
});

const SRC = fileURLToPath(new URL("../../../src/", import.meta.url));

/** A route file's imports pointed at the source and a stub `bsb`. */
function linked(contents: string, list: string): string {
  return contents
    .replaceAll('"better-supabase"', JSON.stringify(join(SRC, "index.ts")))
    .replaceAll(
      '"better-supabase/blocks"',
      JSON.stringify(join(SRC, "blocks/index.ts")),
    )
    .replaceAll(
      '"better-supabase/blocks/contracts"',
      JSON.stringify(join(SRC, "blocks/contracts/index.ts")),
    )
    .replaceAll(
      '"better-supabase/list"',
      JSON.stringify(join(SRC, "list/index.ts")),
    )
    .replaceAll('"@/lib/supabase/server"', '"./stub-server.ts"')
    .replaceAll(/"[./]+(?:src\/)?lib\/supabase\/api\/contracts\.list"/g, list);
}

const STUB = `
import { respond } from ${JSON.stringify(join(SRC, "server/respond.ts"))};

export const state = { db: undefined, tenant: "org-1" };

export const bsb = {
  route: (handler) => async (request, segment) =>
    respond(async () =>
      handler(request, { ...state, params: await segment?.params }),
    ),
};
`;

interface RouteModule {
  readonly GET: (request: Request, segment?: unknown) => Promise<Response>;
  readonly POST: (request: Request) => Promise<Response>;
  readonly PATCH: (
    request: Request,
    segment: { readonly params: Promise<{ id: string }> },
  ) => Promise<Response>;
}

describe("a generated route", () => {
  let root: string;
  let collection: RouteModule;
  let item: RouteModule;
  let state: { db: unknown; tenant: string };
  const calls: unknown[] = [];

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-gen-api-run-"));

    const files = emitEntityApi(
      entityApiContext(config({ emitters: ["next"] })),
    );

    const listFile = join(root, "contracts.list.ts");

    for (const file of files) {
      const target = file.path.endsWith(".list.ts")
        ? listFile
        : join(root, file.path.includes("[id]") ? "item.ts" : "collection.ts");

      await mkdir(dirname(target), { recursive: true });
      await writeFile(target, linked(file.contents, '"./contracts.list.ts"'));
    }

    await writeFile(join(root, "stub-server.ts"), STUB);

    collection = (await import(join(root, "collection.ts"))) as RouteModule;
    item = (await import(join(root, "item.ts"))) as RouteModule;
    ({ state } = (await import(join(root, "stub-server.ts"))) as {
      state: { db: unknown; tenant: string };
    });

    state.db = {
      contracts: {
        page: (options: unknown) => {
          calls.push(["page", options]);

          return ok({ items: [], nextCursor: null });
        },
        create: (input: unknown) => {
          calls.push(["create", input]);

          return ok({ id: "c-1", value: { amount: 5n, currency: "EUR" } });
        },
        update: () =>
          err(
            dbError("forbidden", "Needs contracts.write", {
              code: "CONTRACTS_FORBIDDEN",
            }),
          ),
      },
    };
  });

  afterAll(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const post = (body: string) =>
    Object.assign(
      new Request("https://app.test/api/blocks/contracts", {
        method: "POST",
        body,
        headers: { "content-type": "application/json" },
      }),
      { nextUrl: new URL("https://app.test/api/blocks/contracts") },
    );

  it("answers a validation error with application/problem+json", async () => {
    const response = await collection.POST(
      post(JSON.stringify({ startsOn: "tomorrow" })),
    );

    expect(response.status).toBe(422);
    expect(response.headers.get("content-type")).toBe(
      "application/problem+json",
    );

    expect(await response.json()).toMatchObject({ status: 422 });
    expect(calls).toStrictEqual([]);

    const notJson = await collection.POST(post("{"));

    expect(notJson.status).toBe(422);
  });

  it("creates through the block client with the decoded body and the tenant", async () => {
    const response = await collection.POST(
      post(
        JSON.stringify({
          title: "Support",
          startsOn: "2027-01-01",
          value: { amount: "5", currency: "EUR" },
        }),
      ),
    );

    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ id: "c-1" });

    const [[, input]] = calls.splice(0) as [[string, Record<string, never>]];

    expect(input).toMatchObject({
      organizationId: "org-1",
      input: { title: "Support", value: { amount: 5n } },
    });
  });

  it("answers a denied write with application/problem+json", async () => {
    const response = await item.PATCH(
      Object.assign(
        new Request("https://app.test/api/blocks/contracts/c-1", {
          method: "PATCH",
          body: JSON.stringify({ title: "New" }),
        }),
        { nextUrl: new URL("https://app.test/api/blocks/contracts/c-1") },
      ),
      { params: Promise.resolve({ id: "c-1" }) },
    );

    expect(response.status).toBe(403);
    expect(response.headers.get("content-type")).toBe(
      "application/problem+json",
    );

    expect(await response.json()).toMatchObject({
      status: 403,
      code: "CONTRACTS_FORBIDDEN",
    });
  });

  it("parses the list query and refuses an unknown sort", async () => {
    const url = (query: string) =>
      Object.assign(
        new Request(`https://app.test/api/blocks/contracts${query}`),
        { nextUrl: new URL(`https://app.test/api/blocks/contracts${query}`) },
      );

    const listed = await collection.GET(url("?status=draft,active&limit=5"));

    expect(listed.status).toBe(200);
    expect(calls.splice(0)).toStrictEqual([
      [
        "page",
        {
          filters: { status: ["draft", "active"] },
          limit: 5,
          organizationId: "org-1",
        },
      ],
    ]);

    const refused = await collection.GET(url("?sort=nope"));

    expect(refused.status).toBe(422);
    expect(refused.headers.get("content-type")).toBe(
      "application/problem+json",
    );
  });
});

describe("runGenApi", () => {
  let root: string;

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-gen-api-cmd-"));
  });

  afterAll(async () => {
    await rm(root, { recursive: true, force: true });
  });

  const configAt = () =>
    resolveConfig(
      {
        blocks: INSTALLED,
        gen: { entityApi: { entities: ["contracts.contract"] } },
      },
      root,
    );

  it("writes, checks and keeps the files the app edited", async () => {
    const written = await runGenApi(configAt(), {});

    expect(written.code).toBe(0);
    expect(written.data).toMatchObject({
      entities: [{ entity: "contracts.contract", path: "/api/contracts" }],
    });

    const route = join(root, "src/app/api/contracts/route.ts");

    await writeFile(route, `${await readFile(route, "utf-8")}\n// mine\n`);

    const kept = await runGenApi(configAt(), {});

    expect(kept.output).toContain("Kept 1 file the app edited");

    const checked = await runGenApi(configAt(), { check: true });

    expect(checked.code).toBe(0);
  });

  it("needs gen.entityApi", async () => {
    await expect(
      runGenApi(resolveConfig({ blocks: INSTALLED }, root), {}),
    ).rejects.toThrow(/gen api needs `gen.entityApi`/);
  });
});
