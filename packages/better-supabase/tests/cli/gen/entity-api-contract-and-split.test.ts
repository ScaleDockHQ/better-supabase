import addFormats from "ajv-formats";
import Ajv2020 from "ajv/dist/2020.js";
import { execFileSync } from "node:child_process";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlocksInput, Snapshot } from "../../../src/config/index.ts";

import { entityApiOpenApi } from "../../../src/cli/gen/entity-api-openapi.ts";
import {
  emitEntityApi,
  entityApiContext,
} from "../../../src/cli/gen/entity-api.ts";
import { render } from "../../../src/cli/gen/render.ts";
import { validateDocument } from "../../../src/cli/spec/validate.ts";
import { resolveConfig } from "../../../src/config/resolve.ts";
import { dbError } from "../../../src/core/errors.ts";
import { err, ok } from "../../../src/core/result.ts";
import { valibot } from "../../../src/generators/valibot.ts";
import { zod } from "../../../src/generators/zod.ts";

const SRC = fileURLToPath(new URL("../../../src/", import.meta.url));
const REPO_ROOT = fileURLToPath(new URL("../../../../../", import.meta.url));

const INSTALLED: BlocksInput = {
  memberships: {},
  permissions: {},
  contracts: {},
  incidents: {},
};

const apiConfig = (entityApi: object) =>
  resolveConfig(
    {
      blocks: INSTALLED,
      gen: {
        entityApi: {
          entities: ["contracts.contract", "incidents.incident"],
          basePath: "/api/blocks",
          appDir: "app",
          ...entityApi,
        },
      },
    },
    "/project",
  );

function linkModule(
  contents: string,
  listImports: Record<string, string>,
): string {
  let code = contents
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
      '"better-supabase/blocks/incidents"',
      JSON.stringify(join(SRC, "blocks/incidents/index.ts")),
    )
    .replaceAll(
      '"better-supabase/list"',
      JSON.stringify(join(SRC, "list/index.ts")),
    )
    .replaceAll('"@/lib/supabase/server"', '"./stub-server.ts"');

  for (const [pattern, replacement] of Object.entries(listImports)) {
    code = code.replaceAll(new RegExp(pattern, "g"), replacement);
  }

  return code;
}

const STUB_SERVER = `
import { respond } from ${JSON.stringify(join(SRC, "server/respond.ts"))};

export const state = { db: undefined, tenant: "00000000-0000-4000-8000-000000000099" };

export const bsb = {
  route: (handler) => async (request, segment) =>
    respond(async () =>
      handler(request, { ...state, params: await segment?.params }),
    ),
};
`;

function compileOpenApiValidator(document: Record<string, unknown>) {
  const ajv = new Ajv2020({ strict: false, allErrors: true });
  addFormats(ajv);
  ajv.addSchema(document, "openapi.json");

  return (
    schemaName: string,
    payload: unknown,
  ): { valid: boolean; errors: unknown } => {
    const validate = ajv.compile({
      $ref: `openapi.json#/components/schemas/${schemaName}`,
    });

    const valid = validate(payload);

    return { valid, errors: validate.errors };
  };
}

/**
 * Generates a strict TypeScript client from an OpenAPI 3.2 document's component
 * schemas and path operations so we can verify `tsc --noEmit` compiles typed
 * callers against the emitted contract.
 */
function generateTypedClientFromOpenApi(
  document: Record<string, unknown>,
): string {
  const components = document["components"] as {
    schemas: Record<string, Record<string, unknown>>;
    responses: Record<
      string,
      { content?: Record<string, { schema?: { $ref?: string } }> }
    >;
  };

  const tsType = (schema: Record<string, unknown> | undefined): string => {
    if (schema === undefined) {
      return "unknown";
    }

    if (typeof schema["$ref"] === "string") {
      return schema["$ref"].split("/").at(-1) ?? "unknown";
    }

    if (Array.isArray(schema["enum"])) {
      return schema["enum"].map((v) => JSON.stringify(v)).join(" | ");
    }

    const type = schema["type"];

    if (Array.isArray(type)) {
      return type
        .map((t) => (t === "null" ? "null" : tsType({ ...schema, type: t })))
        .join(" | ");
    }

    if (type === "string") {
      return "string";
    }

    if (type === "integer" || type === "number") {
      return "number";
    }

    if (type === "boolean") {
      return "boolean";
    }

    if (type === "array") {
      return `readonly (${tsType(schema["items"] as Record<string, unknown> | undefined)})[]`;
    }

    if (
      type === "object" &&
      typeof schema["properties"] === "object" &&
      schema["properties"] !== null
    ) {
      const required = new Set(
        Array.isArray(schema["required"])
          ? (schema["required"] as string[])
          : [],
      );

      const props = Object.entries(
        schema["properties"] as Record<string, Record<string, unknown>>,
      )
        .map(
          ([key, value]) =>
            `  readonly ${JSON.stringify(key)}${required.has(key) ? "" : "?"}: ${tsType(value)};`,
        )
        .join("\n");

      return `{\n${props}\n}`;
    }

    return "Record<string, unknown>";
  };

  const lines: string[] = [
    "// Generated strict client types from OpenAPI 3.2 entityApiDocument",
  ];

  for (const [name, schema] of Object.entries(components.schemas)) {
    lines.push(`export type ${name} = ${tsType(schema)};`);
  }

  lines.push(
    "",
    "export interface TypedApiClient {",
    "  listContracts(params: { q?: string; sort?: readonly string[]; status?: readonly string[]; limit?: number; after?: string }): Promise<ContractsPage>;",
    "  createContract(body: ContractsInput): Promise<ContractsItem>;",
    "  getContract(id: string): Promise<ContractsItem>;",
    "  updateContract(id: string, body: ContractsChange): Promise<ContractsItem>;",
    "  listIncidents(params: { q?: string; sort?: readonly string[]; status?: readonly string[]; severity?: readonly string[]; componentId?: readonly string[]; limit?: number; after?: string }): Promise<IncidentsPage>;",
    "  createIncident(body: IncidentsInput): Promise<IncidentsItem>;",
    "  getIncident(id: string): Promise<IncidentsItem>;",
    "  updateIncident(id: string, body: IncidentsChange): Promise<IncidentsItem>;",
    "}",
    "",
    "export async function checkClientTypes(client: TypedApiClient): Promise<{ contractStatus: ContractsItem['status']; incidentSeverity: IncidentsItem['severity']; nextCursor: ContractsPage['nextCursor'] }> {",
    "  const page = await client.listContracts({ status: ['draft', 'active'], sort: ['startsOn:desc'], limit: 5 });",
    "  const created = await client.createContract({ title: 'Support', value: { amount: '5000', currency: 'EUR' } });",
    "  const detail = await client.getIncident(created.id);",
    "  return { contractStatus: created.status, incidentSeverity: detail.severity, nextCursor: page.nextCursor };",
    "}",
  );

  return lines.join("\n");
}

describe("public API output projections, route payload validation and REST/MCP parity", () => {
  let root: string;

  beforeAll(async () => {
    root = await mkdtemp(join(tmpdir(), "bsb-api-contract-"));
  });

  afterAll(async () => {
    await rm(root, { recursive: true, force: true });
  });

  it("refuses entities without a declared public output projection instead of inferring from write inputs", () => {
    const context = entityApiContext(
      apiConfig({ entities: ["contracts.contract"] }),
    );

    const withoutOutput = {
      ...context,
      entities: context.entities.map(({ output: _dropped, ...rest }) => rest),
    };

    expect(() => entityApiOpenApi(withoutOutput)).toThrow(
      /declared public output projection/,
    );
  });

  it("keeps the Next.js example OpenAPI document valid and free of generic Page schemas", async () => {
    const mod = (await import(
      join(REPO_ROOT, "apps/examples/nextjs/src/lib/supabase/api/openapi.ts")
    )) as { entityApiDocument: Record<string, unknown> };

    expect(
      await validateDocument("openapi", "3.2", mod.entityApiDocument),
    ).toStrictEqual([]);

    const schemas = (
      mod.entityApiDocument["components"] as {
        schemas: Record<string, Record<string, unknown>>;
      }
    ).schemas;

    expect(schemas["Page"]).toBeUndefined();
    expect(schemas["ContractsPage"]).toBeDefined();
    expect(schemas["IncidentsPage"]).toBeDefined();

    // Server-returned fields come from explicit output projections, not write inputs.
    const contractProps = schemas["ContractsItem"]?.["properties"] as Record<
      string,
      unknown
    >;

    const incidentProps = schemas["IncidentsItem"]?.["properties"] as Record<
      string,
      unknown
    >;

    expect(contractProps).toMatchObject({
      id: { type: "string", format: "uuid" },
      organizationId: { type: "string", format: "uuid" },
      status: { type: "string" },
      renewedCount: { type: "integer" },
      createdAt: { type: "string", format: "date-time" },
      updatedAt: { type: "string", format: "date-time" },
    });
    expect(incidentProps).toMatchObject({
      id: { type: "string", format: "uuid" },
      organizationId: { type: "string", format: "uuid" },
      severity: { type: "string" },
      status: { type: "string" },
      startedAt: { type: "string", format: "date-time" },
      impacts: { type: "array" },
      updates: { type: "array" },
      postmortem: { type: "object" },
    });
  });

  it("validates real generated route payloads against OpenAPI components, compiles a typed client, and matches REST and MCP filters", async () => {
    const context = entityApiContext(apiConfig({}));
    const files = emitEntityApi(context);
    const document = entityApiOpenApi(context);

    expect(await validateDocument("openapi", "3.2", document)).toStrictEqual(
      [],
    );

    const validateSchema = compileOpenApiValidator(document);

    // Compile a generated strict TypeScript client against the emitted OpenAPI document.
    const clientDir = join(root, "client");
    await mkdir(clientDir, { recursive: true });
    const clientCode = generateTypedClientFromOpenApi(document);
    await writeFile(join(clientDir, "client.ts"), clientCode);
    await writeFile(
      join(clientDir, "tsconfig.json"),
      JSON.stringify({
        compilerOptions: {
          strict: true,
          noEmit: true,
          target: "ES2023",
          module: "NodeNext",
          moduleResolution: "NodeNext",
        },
        include: ["client.ts"],
      }),
    );

    execFileSync(
      join(REPO_ROOT, "node_modules/.bin/tsc"),
      ["-p", join(clientDir, "tsconfig.json")],
      { stdio: "pipe" },
    );

    // Materialize generated routes, list queries, and MCP tools for both contracts and incidents.
    const runDir = join(root, "runtime");
    await mkdir(runDir, { recursive: true });
    await writeFile(join(runDir, "stub-server.ts"), STUB_SERVER);

    const listReplacements = {
      '"[./]+(?:src/)?lib/supabase/api/contracts\\.list"':
        '"./contracts.list.ts"',
      '"[./]+(?:src/)?lib/supabase/api/incidents\\.list"':
        '"./incidents.list.ts"',
    };

    for (const file of files) {
      let target: string | undefined;

      if (file.path.endsWith("contracts.list.ts")) {
        target = join(runDir, "contracts.list.ts");
      } else if (file.path.endsWith("incidents.list.ts")) {
        target = join(runDir, "incidents.list.ts");
      } else if (file.path.endsWith("contracts.mcp.ts")) {
        target = join(runDir, "contracts.mcp.ts");
      } else if (file.path.endsWith("incidents.mcp.ts")) {
        target = join(runDir, "incidents.mcp.ts");
      } else if (file.path.endsWith("contracts/route.ts")) {
        target = join(runDir, "contracts.collection.ts");
      } else if (file.path.endsWith("contracts/[id]/route.ts")) {
        target = join(runDir, "contracts.item.ts");
      } else if (file.path.endsWith("incidents/route.ts")) {
        target = join(runDir, "incidents.collection.ts");
      } else if (file.path.endsWith("incidents/[id]/route.ts")) {
        target = join(runDir, "incidents.item.ts");
      }

      if (target !== undefined) {
        await mkdir(dirname(target), { recursive: true });
        await writeFile(target, linkModule(file.contents, listReplacements));
      }
    }

    const { state } = (await import(join(runDir, "stub-server.ts"))) as {
      state: { db: unknown; tenant: string };
    };

    const contractRow = {
      id: "00000000-0000-4000-8000-000000000001",
      organizationId: "00000000-0000-4000-8000-000000000099",
      title: "Support Agreement",
      description: "24/7 SLA",
      counterparty: {
        type: "customer",
        id: "00000000-0000-4000-8000-000000000002",
      },
      ownerId: "00000000-0000-4000-8000-000000000003",
      status: "active",
      value: { amount: 250_000n, currency: "EUR" },
      startsOn: "2027-01-01",
      endsOn: "2028-01-01",
      autoRenew: true,
      renewalMonths: 12,
      noticeDays: 30,
      noticeDeadline: "2027-12-02",
      renewedCount: 1,
      createdAt: "2026-12-01T10:00:00Z",
      updatedAt: "2026-12-01T10:00:00Z",
      fields: { tier: "enterprise" },
    };

    const incidentRow = {
      id: "00000000-0000-4000-8000-000000000010",
      organizationId: "00000000-0000-4000-8000-000000000099",
      title: "API latency spike",
      severity: "sev2",
      status: "investigating",
      public: true,
      startedAt: "2026-12-10T08:00:00Z",
      createdAt: "2026-12-10T08:00:00Z",
      updatedAt: "2026-12-10T08:05:00Z",
      impacts: [
        {
          componentId: "00000000-0000-4000-8000-000000000011",
          name: "REST API",
          impact: "degraded",
        },
      ],
      fields: {},
    };

    const incidentDetail = {
      ...incidentRow,
      updates: [
        {
          id: "00000000-0000-4000-8000-000000000012",
          incidentId: incidentRow.id,
          status: "investigating",
          body: "Investigating elevated p95 latency.",
          public: true,
          createdAt: "2026-12-10T08:05:00Z",
        },
      ],
    };

    const contractCalls: unknown[] = [];
    const incidentCalls: unknown[] = [];

    const db = {
      contracts: {
        page: (opts: unknown) => {
          contractCalls.push(opts);

          return ok({ items: [contractRow], nextCursor: "cur_1" });
        },
        get: () => ok(contractRow),
        create: () => ok(contractRow),
        update: () =>
          err(dbError("forbidden", "Denied", { code: "CONTRACTS_FORBIDDEN" })),
      },
      incidents: {
        page: (opts: unknown) => {
          incidentCalls.push(opts);

          return ok({ items: [incidentRow], nextCursor: null });
        },
        getIncident: () => ok(incidentDetail),
        open: () => ok(incidentRow),
        update: () => ok(incidentRow),
      },
    };

    state.db = db;

    const contractsCol = (await import(
      join(runDir, "contracts.collection.ts")
    )) as {
      GET: (req: Request) => Promise<Response>;
      POST: (req: Request) => Promise<Response>;
    };

    const contractsItem = (await import(join(runDir, "contracts.item.ts"))) as {
      GET: (
        req: Request,
        seg: { params: Promise<{ id: string }> },
      ) => Promise<Response>;
      PATCH: (
        req: Request,
        seg: { params: Promise<{ id: string }> },
      ) => Promise<Response>;
    };

    const incidentsCol = (await import(
      join(runDir, "incidents.collection.ts")
    )) as {
      GET: (req: Request) => Promise<Response>;
      POST: (req: Request) => Promise<Response>;
    };

    const incidentsItem = (await import(join(runDir, "incidents.item.ts"))) as {
      GET: (
        req: Request,
        seg: { params: Promise<{ id: string }> },
      ) => Promise<Response>;
    };

    const { contractsTools } = (await import(
      join(runDir, "contracts.mcp.ts")
    )) as {
      contractsTools: {
        list: {
          run: (
            args: Record<string, unknown>,
            ctx: { db: unknown; tenant: string },
          ) => unknown;
        };
      };
    };

    const { incidentsTools } = (await import(
      join(runDir, "incidents.mcp.ts")
    )) as {
      incidentsTools: {
        list: {
          run: (
            args: Record<string, unknown>,
            ctx: { db: unknown; tenant: string },
          ) => unknown;
        };
      };
    };

    const makeReq = (path: string, init?: RequestInit) =>
      Object.assign(new Request(`https://app.test${path}`, init), {
        nextUrl: new URL(`https://app.test${path}`),
      });

    // 1. Validate real HTTP responses against OpenAPI response components.
    const cListRes = await contractsCol.GET(
      makeReq(
        "/api/blocks/contracts?q=support&sort=startsOn:desc&status=draft,active&ownerId=00000000-0000-4000-8000-000000000003&limit=10&after=cur_0",
      ),
    );

    expect(cListRes.status).toBe(200);
    expect(validateSchema("ContractsPage", await cListRes.json())).toEqual({
      valid: true,
      errors: null,
    });

    const cGetRes = await contractsItem.GET(
      makeReq(`/api/blocks/contracts/${contractRow.id}`),
      { params: Promise.resolve({ id: contractRow.id }) },
    );

    expect(cGetRes.status).toBe(200);
    expect(validateSchema("ContractsItem", await cGetRes.json())).toEqual({
      valid: true,
      errors: null,
    });

    const cCreateRes = await contractsCol.POST(
      makeReq("/api/blocks/contracts", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          title: "Support Agreement",
          value: { amount: "250000", currency: "EUR" },
        }),
      }),
    );

    expect(cCreateRes.status).toBe(200);
    expect(validateSchema("ContractsItem", await cCreateRes.json())).toEqual({
      valid: true,
      errors: null,
    });

    const cErrRes = await contractsItem.PATCH(
      makeReq(`/api/blocks/contracts/${contractRow.id}`, {
        method: "PATCH",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ title: "Updated" }),
      }),
      { params: Promise.resolve({ id: contractRow.id }) },
    );

    expect(cErrRes.status).toBe(403);
    expect(validateSchema("Problem", await cErrRes.json())).toEqual({
      valid: true,
      errors: null,
    });

    const iListRes = await incidentsCol.GET(
      makeReq(
        "/api/blocks/incidents?q=latency&sort=startedAt:desc&status=investigating,identified&severity=sev1,sev2&limit=5&after=cur_i",
      ),
    );

    expect(iListRes.status).toBe(200);
    expect(validateSchema("IncidentsPage", await iListRes.json())).toEqual({
      valid: true,
      errors: null,
    });

    const iGetRes = await incidentsItem.GET(
      makeReq(`/api/blocks/incidents/${incidentRow.id}`),
      { params: Promise.resolve({ id: incidentRow.id }) },
    );

    expect(iGetRes.status).toBe(200);
    expect(validateSchema("IncidentsItem", await iGetRes.json())).toEqual({
      valid: true,
      errors: null,
    });

    // 2. Verify equivalent REST query parameters and MCP tool arguments invoke identical `page()` calls.
    contractsTools.list.run(
      {
        q: "support",
        sort: "startsOn:desc",
        status: ["draft", "active"],
        ownerId: ["00000000-0000-4000-8000-000000000003"],
        limit: 10,
        after: "cur_0",
      },
      { db, tenant: state.tenant },
    );

    incidentsTools.list.run(
      {
        q: "latency",
        sort: "startedAt:desc",
        status: ["investigating", "identified"],
        severity: ["sev1", "sev2"],
        limit: 5,
        after: "cur_i",
      },
      { db, tenant: state.tenant },
    );

    expect(contractCalls).toHaveLength(2);
    expect(contractCalls[1]).toStrictEqual(contractCalls[0]);

    expect(incidentCalls).toHaveLength(2);
    expect(incidentCalls[1]).toStrictEqual(incidentCalls[0]);
  });
});

describe("split vs aggregate validator output measurement", () => {
  it("keeps split opt-in and verifies files changed by one schema edit drop from aggregate to targeted per-table module", async () => {
    const rawSnapshot = JSON.parse(
      await readFile(join(REPO_ROOT, "supabase/snapshot.json"), "utf-8"),
    ) as Snapshot;

    // Default remains aggregate (opt-in splitting).
    const defaultRendered = await render(
      resolveConfig(
        {
          gen: {
            casing: "camel",
            generators: [
              zod({ output: "src/zod.ts" }),
              valibot({ output: "src/valibot.ts", validators: false }),
            ],
          },
        },
        "/project",
      ),
      rawSnapshot,
      { source: "snapshot" },
    );

    const splitRendered = await render(
      resolveConfig(
        {
          gen: {
            casing: "camel",
            generators: [
              zod({ output: "src/zod.ts", split: true }),
              valibot({
                output: "src/valibot.ts",
                split: true,
                validators: false,
              }),
            ],
          },
        },
        "/project",
      ),
      rawSnapshot,
      { source: "snapshot" },
    );

    const aggZodFiles = defaultRendered.files.filter((f) =>
      f.path.startsWith("src/zod"),
    );

    const splitZodFiles = splitRendered.files.filter((f) =>
      f.path.startsWith("src/zod"),
    );

    const aggValibotFiles = defaultRendered.files.filter((f) =>
      f.path.startsWith("src/valibot"),
    );

    const splitValibotFiles = splitRendered.files.filter((f) =>
      f.path.startsWith("src/valibot"),
    );

    // Aggregate emits 1 file per generator; split emits 1 barrel + 1 module per table.
    expect(aggZodFiles).toHaveLength(1);
    expect(aggValibotFiles).toHaveLength(1);
    expect(splitZodFiles.length).toBeGreaterThan(aggZodFiles.length);
    expect(splitValibotFiles.length).toBeGreaterThan(aggValibotFiles.length);

    // Single-table import cost: importing one split table file loads a fraction of aggregate bytes.
    const aggBytes = aggZodFiles[0]!.contents.length;

    const perTableBytes = splitZodFiles
      .filter((f) => f.path !== "src/zod.ts")
      .map((f) => f.contents.length);

    const avgTableBytes =
      perTableBytes.reduce((sum, n) => sum + n, 0) / perTableBytes.length;

    expect(avgTableBytes).toBeLessThan(aggBytes / 5);

    // Edit one column on one table and count how many validator files actually change.
    const editedSnapshot: Snapshot = structuredClone(rawSnapshot);

    const targetCol = editedSnapshot.generator.columns.find(
      (col) => col.schema === "public" && col.data_type === "text",
    );

    expect(targetCol).toBeDefined();

    if (targetCol !== undefined) {
      targetCol.is_nullable = !targetCol.is_nullable;
    }

    const editedSplit = await render(
      resolveConfig(
        {
          gen: {
            casing: "camel",
            generators: [zod({ output: "src/zod.ts", split: true })],
          },
        },
        "/project",
      ),
      editedSnapshot,
      { source: "snapshot" },
    );

    const beforeByPath = new Map(
      splitZodFiles.map((f) => [f.path, f.contents]),
    );

    const changedSplitFiles = editedSplit.files.filter(
      (f) =>
        f.path.startsWith("src/zod") && beforeByPath.get(f.path) !== f.contents,
    );

    // Only the single edited table's validator file changes; the barrel and all other tables stay byte-identical.
    expect(changedSplitFiles).toHaveLength(1);
    expect(changedSplitFiles[0]?.path).not.toBe("src/zod.ts");
  });
});
