import { describe, expect, it } from "vitest";

import type { ResolvedApiEntity } from "../../../src/cli/gen/entity-api-shared.ts";

import {
  sameSource,
  sourceFileState,
  withSourceHash,
} from "../../../src/cli/core/source-hash.ts";
import { entityApiOpenApi } from "../../../src/cli/gen/entity-api-openapi.ts";
import { resolveApiEntity } from "../../../src/cli/gen/entity-api-shared.ts";
import {
  emitEntityApi,
  entityApiContext,
} from "../../../src/cli/gen/entity-api.ts";
import { validateDocument } from "../../../src/cli/spec/validate.ts";
import { resolveConfig } from "../../../src/config/resolve.ts";

const config = (entityApi: object) =>
  resolveConfig(
    {
      blocks: { memberships: {}, permissions: {}, contracts: {} },
      gen: { entityApi: { entities: ["contracts.contract"], ...entityApi } },
    },
    "/project",
  );

const base = resolveApiEntity(config({}), "contracts.contract");

/**
 * An entity with every operation, a delete, no tenant on any call and a list
 * without search or sorts: the shapes contracts does not declare.
 */
const notes: ResolvedApiEntity = {
  ...base,
  entity: "notes.note",
  instance: "notes",
  entityKey: "note",
  singular: "note",
  path: "notes",
  name: "notes",
  client: "notes",
  operations: ["list", "get", "create", "update", "delete"],
  templates: {
    list: "page($query)",
    get: "get($id)",
    create: "create($body)",
    update: "update($id, $body)",
    delete: "remove($id)",
  },
  calls: {
    list: "page(query.value)",
    get: "get(id)",
    create: "create(body.data)",
    update: "update(id, body.data)",
    delete: "remove(id)",
  },
  tenant: {},
  list: { sorts: [], facets: [], filters: ["status"], search: false },
};

const contextWith = (entity: ResolvedApiEntity, settings: object = {}) => ({
  ...entityApiContext(config(settings)),
  entities: [entity],
});

describe("the emitters on other entity shapes", () => {
  it("writes delete, a tenant-free call and another server export", () => {
    const files = emitEntityApi(
      contextWith(notes, {
        server: { module: "@/server", export: "bsbCore" },
        appDir: "app",
        dir: "lib/api",
      }),
    );

    const byPath = new Map(files.map((file) => [file.path, file.contents]));
    const item = byPath.get("app/api/notes/[id]/route.ts") ?? "";
    const collection = byPath.get("app/api/notes/route.ts") ?? "";
    const tools = byPath.get("lib/api/notes.mcp.ts") ?? "";

    expect(item).toContain('import { bsbCore as bsb } from "@/server";');
    expect(item).toContain("export const DELETE = bsb.route<{ id: string }>(");
    expect(item).toContain("return db.notes.remove(id);");
    expect(item).not.toContain("requireTenant");
    expect(collection).not.toContain("tenant");
    expect(tools).toContain('name: "notes_note_delete",');
    expect(tools).not.toContain("noTenant");
    expect(tools).not.toContain("args.q");
    expect(tools).toContain("args.status");
  });

  it("writes only the item route for an item operation, and the reverse", () => {
    const getOnly = emitEntityApi(
      contextWith({ ...notes, operations: ["get"] }, { emitters: ["next"] }),
    ).map((file) => file.path);

    expect(getOnly).toStrictEqual(["src/app/api/notes/[id]/route.ts"]);

    const createOnly = emitEntityApi(
      contextWith({ ...notes, operations: ["create"] }, { emitters: ["mcp"] }),
    );

    expect(createOnly.map((file) => file.path)).toStrictEqual([
      "src/lib/supabase/api/notes.mcp.ts",
    ]);

    expect(createOnly[0]?.contents).not.toContain("notes.list");
  });

  it("documents a delete and a list without search, as valid OpenAPI 3.2", async () => {
    const document = entityApiOpenApi({
      entities: [notes],
      basePath: "/v2",
      info: { title: "Notes", version: "2.0.0" },
    });

    expect(await validateDocument("openapi", "3.2", document)).toStrictEqual(
      [],
    );

    expect(document).toMatchObject({
      paths: {
        "/v2/notes/{id}": { delete: { operationId: "notes.note.delete" } },
      },
    });

    const list = JSON.stringify(document["paths"]);

    expect(list).not.toContain('"name":"q"');
    expect(list).not.toContain('"name":"sort"');
  });

  it("checks the call templates of an entity", () => {
    expect(() =>
      emitEntityApi(
        entityApiContext(
          config({
            entities: [{ entity: "contracts.contract", operations: ["get"] }],
            basePath: "/api/",
          }),
        ),
      ),
    ).not.toThrow();
  });
});

describe("the source hash", () => {
  it("hashes a file with no body and leaves a hashed one alone", () => {
    const hashed = withSourceHash("// header");

    expect(hashed).toMatch(/^\/\/ header\n\/\/ @bsb-hash sha256:/);
    expect(withSourceHash(hashed)).toBe(hashed);
    expect(sourceFileState(hashed)).toBe("clean");
    expect(sourceFileState("export {};")).toBe("missing");
    expect(sourceFileState(`${hashed}export const a = 1;\n`)).toBe("edited");
    expect(sameSource("a(1, 2);", "a(1,2)")).toBe(true);
  });
});
