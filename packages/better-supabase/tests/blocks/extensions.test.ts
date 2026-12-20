import { describe, expect, it } from "vitest";

import type { StandardSchemaV1 } from "../../src/core/standard.ts";
import type {
  Database,
  Functions,
  Models,
} from "../fixtures/generated-camel.ts";

import { createdByExtension } from "../../src/blocks/created-by/index.ts";
import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { trashExtension } from "../../src/blocks/trash/index.ts";
import { updatedAtExtension } from "../../src/blocks/updated-at/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { allTenantsContext } from "../../src/core/plugin.ts";
import { validation } from "../../src/core/validation.ts";
import { defineSchema } from "../../src/schema/define.ts";
import { capturingClient, query } from "../fixtures/client.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { validators } from "../fixtures/generated-camel.zod.ts";

const NOW = Temporal.Instant.from("2026-09-24T10:00:00Z");
const ORG = "00000000-0000-4000-8000-000000000001";
const USER = "00000000-0000-4000-8000-0000000000aa";

const base = createSupabase(schema, { now: () => NOW });

describe("timestamps", () => {
  const betterSupabase = base.use(updatedAtExtension());

  it("stamps inserts and updates, keeping explicit values only with override", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const db = betterSupabase.connect(client);

    const refused = await db.customers.create({
      organizationId: ORG,
      name: "A",
      createdAt: "2020-01-01T00:00:00Z",
    });

    expect(refused.error).toMatchObject({
      kind: "invalid_request",
      message: expect.stringContaining("override: true"),
    });
    expect(requests).toHaveLength(0);

    await db.customers.create(
      { organizationId: ORG, name: "A", createdAt: "2020-01-01T00:00:00Z" },
      { select: ["id"], override: true },
    );
    await db.customers.update("c", { name: "B" }, { select: ["id"] });

    expect(requests[0]?.body).toEqual({
      organization_id: ORG,
      name: "A",
      created_at: "2020-01-01T00:00:00Z",
      updated_at: NOW.toString(),
    });
    expect(requests[1]?.body).toEqual({
      name: "B",
      updated_at: NOW.toString(),
    });
  });

  it("leaves createdAt alone on upserts that may update", async () => {
    const { client, last } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    await betterSupabase
      .connect(client)
      .customers.upsert(
        { organizationId: ORG, name: "A", kvk: "1" },
        { onConflict: "customers_organization_id_kvk_key", select: ["id"] },
      );

    expect(last().body).toEqual({
      organization_id: ORG,
      name: "A",
      kvk: "1",
      updated_at: NOW.toString(),
    });
  });

  it("leaves the columns to the database when the runtime has no Temporal", async () => {
    const { client, last } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const clockless = createSupabase(schema, {
      now: () => {
        throw new TypeError("Temporal is not available");
      },
    }).use(updatedAtExtension());

    await clockless
      .connect(client)
      .customers.create({ organizationId: ORG, name: "A" }, { select: ["id"] });

    expect(last().body).toEqual({ organization_id: ORG, name: "A" });
  });
});

describe("trigger stamps", () => {
  it("leaves timestamps and actors to the triggers with stamp trigger, still guarding them", async () => {
    const db = base
      .use(updatedAtExtension({ stamp: "trigger" }))
      .use(createdByExtension({ stamp: "trigger" }));

    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const connected = db.connect(client, { actor: { id: USER, kind: "user" } });

    await connected.customers.create(
      { organizationId: ORG, name: "A" },
      { select: ["id"] },
    );
    await connected.customers.update("c", { name: "B" }, { select: ["id"] });

    expect(requests[0]?.body).toEqual({ organization_id: ORG, name: "A" });
    expect(requests[1]?.body).toEqual({ name: "B" });

    const forged = await connected.customers.update("c", {
      updatedAt: NOW.toString(),
    });

    expect(forged.error?.message).toContain("override: true");

    const actor = await connected.customers.update("c", {
      updatedBy: "someone",
    });

    expect(actor.error?.message).toContain("actor()");
    expect(requests).toHaveLength(2);

    await connected.customers.update(
      "c",
      { updatedBy: USER },
      { select: ["id"], override: true },
    );

    expect(requests[2]?.body).toEqual({ updated_by: USER });
  });
});

describe("softDelete", () => {
  const betterSupabase = base.use(trashExtension());

  it("hides deleted rows, with opt-outs for the root table", async () => {
    const { client, requests } = capturingClient();
    const db = betterSupabase.connect(client);
    await db.customers.list({ select: ["id"] });
    await db.customers.list({ select: ["id"], withDeleted: true });
    await db.customers.list({ select: ["id"], onlyDeleted: true });

    expect(requests.map(query)).toEqual([
      ["select=id", "archived_at=is.null", "order=id.asc"],
      ["select=id", "order=id.asc"],
      ["select=id", "archived_at=not.is.null", "order=id.asc"],
    ]);
  });

  it("scopes includes and relation filters, keeping every() correct", async () => {
    const { client, last } = capturingClient();
    const db = betterSupabase.connect(client);
    await db.organizations.list({
      select: ["id"],
      where: { customers: { every: { status: "active" } } },
      include: { customers: { select: ["id"] } },
    });

    expect(query(last())).toEqual([
      "select=id,customers:customers!customers_organization_id_fkey(id),_bs1:customers!customers_organization_id_fkey()",
      "customers.archived_at=is.null",
      "_bs1.archived_at=is.null",
      "_bs1.status=not.eq.active",
      "_bs1=is.null",
      "order=id.asc",
    ]);
  });

  it("turns delete into an update without RETURNING", async () => {
    const { client, last } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    const result = await betterSupabase.connect(client).customers.delete("c");

    expect(result.ok).toBe(true);
    expect(last().method).toBe("PATCH");
    expect(last().body).toEqual({ archived_at: NOW.toString() });
    expect(query(last())).toEqual(["id=eq.c", "archived_at=is.null"]);
    expect(last().headers.get("prefer")).not.toContain("return=representation");
  });

  it("stamps a soft delete with the system clock when the runtime has no Temporal", async () => {
    const { client, last } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    const clockless = createSupabase(schema, {
      now: () => {
        throw new TypeError("Temporal is not available");
      },
    }).use(trashExtension());

    const result = await clockless.connect(client).customers.delete("c");

    expect(result.ok).toBe(true);
    expect(last().body).toEqual({
      archived_at: expect.stringMatching(/^\d{4}-\d{2}-\d{2}T[\d:.]+Z$/),
    });
  });

  it("keeps RETURNING for deleteMany with returning: true", async () => {
    const { client, last } = capturingClient(() => ({ body: [{ id: "c" }] }));

    const rows = await betterSupabase
      .connect(client)
      .customers.delete(
        { where: { status: "lead" } },
        { returning: true, select: ["id"] },
      )
      .orThrow();

    expect(rows).toEqual([{ id: "c" }]);
    expect(last().method).toBe("PATCH");
    expect(query(last())).toEqual([
      "status=eq.lead",
      "archived_at=is.null",
      "select=id",
    ]);
  });

  it("deletes for real with hard: true and restores", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    const db = betterSupabase.connect(client);
    await db.customers.delete("c", { hard: true });
    await db.customers.restore("c");

    expect(requests[0]?.method).toBe("DELETE");
    expect(query(requests[0] ?? (undefined as never))).toEqual([
      "id=eq.c",
      "select=id",
    ]);
    expect(requests[1]?.method).toBe("PATCH");
    expect(requests[1]?.body).toEqual({ archived_at: null });
    expect(query(requests[1] ?? (undefined as never))).toEqual(["id=eq.c"]);
  });

  it("restores a soft-deleted row that an upsert updates", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const db = betterSupabase.connect(client);
    await db.customers.upsert(
      { organizationId: ORG, name: "A", kvk: "1" },
      { onConflict: "customers_organization_id_kvk_key", select: ["id"] },
    );
    await db.customers.upsert(
      { organizationId: ORG, name: "A", kvk: "1" },
      {
        onConflict: "customers_organization_id_kvk_key",
        ignoreDuplicates: true,
        select: ["id"],
      },
    );
    await db.customers.create(
      { organizationId: ORG, name: "A" },
      { select: ["id"] },
    );

    expect(requests.map((request) => request.body)).toEqual([
      { organization_id: ORG, name: "A", kvk: "1", archived_at: null },
      { organization_id: ORG, name: "A", kvk: "1" },
      { organization_id: ORG, name: "A" },
    ]);
  });

  it("leaves tables without the flag alone", async () => {
    const { client, last } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    await betterSupabase.connect(client).tags.delete("t");

    expect(last().method).toBe("DELETE");
  });
});

describe("tenant", () => {
  const betterSupabase = base.use(membershipsExtension({ onMissing: "error" }));

  it("fails closed without a tenant and sends nothing", async () => {
    const { client, requests } = capturingClient();
    const result = await betterSupabase.connect(client).customers.list();

    expect(result.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(0);
  });

  it("fails with forbidden without a tenant by default, and skips when opted in", async () => {
    const { client, requests } = capturingClient();

    const denied = await base
      .use(membershipsExtension())
      .connect(client)
      .customers.list({ select: ["id"] });

    expect(denied.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(0);

    const skipped = await base
      .use(membershipsExtension({ onMissing: "skip" }))
      .connect(client)
      .customers.list({ select: ["id"] });

    expect(skipped.error).toBeNull();
    expect(query(requests[0] ?? (undefined as never))).toEqual([
      "select=id",
      "order=id.asc",
    ]);
  });

  it("scopes reads to the tenant from context or claims", async () => {
    const { client, requests } = capturingClient();
    await betterSupabase
      .connect(client, { tenant: ORG })
      .customers.list({ select: ["id"] });
    await betterSupabase
      .connect(client, { claims: { tenant_id: ORG } })
      .tags.list({ select: ["id"] });

    expect(query(requests[0] ?? (undefined as never))).toEqual([
      "select=id",
      `organization_id=eq.${ORG}`,
      "order=id.asc",
    ]);
    expect(query(requests[1] ?? (undefined as never))).toEqual([
      "select=id",
      `organization_id=eq.${ORG}`,
      "order=id.asc",
    ]);
  });

  it("never reads the tenant from user_metadata", async () => {
    const { client, requests } = capturingClient();

    const result = await betterSupabase
      .connect(client, {
        claims: { sub: ORG, user_metadata: { tenant_id: ORG } },
      })
      .customers.list();

    expect(result.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(0);
  });

  it("fills the tenant on insert and rejects other tenants", async () => {
    const { client, last, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "t" }],
    }));

    const db = betterSupabase.connect(client, { tenant: ORG });
    await db.tags.create({ name: "vip" } as never, { select: ["id"] });

    expect(last().body).toEqual({ name: "vip", organization_id: ORG });

    const other = await db.tags.create({ organizationId: "other", name: "x" });

    expect(other.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(1);
  });

  it("refuses upserts that update on a conflict target without the tenant column", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const db = betterSupabase.connect(client, { tenant: ORG });

    const crossing = await db.customers.upsert(
      { id: "c", name: "A" } as never,
      { onConflict: ["id"] },
    );

    expect(crossing.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(0);

    const ignoring = await db.customers.upsert(
      { id: "c", name: "A" } as never,
      { onConflict: ["id"], ignoreDuplicates: true, select: ["id"] },
    );

    expect(ignoring.ok).toBe(true);

    const scoped = await db.customers.upsert({ name: "A", kvk: "1" } as never, {
      onConflict: "customers_organization_id_kvk_key",
      select: ["id"],
    });

    expect(scoped.ok).toBe(true);
    expect(requests).toHaveLength(2);
  });

  it("fails closed when an include reaches a tenant table", async () => {
    const { client, requests } = capturingClient();

    const result = await betterSupabase
      .connect(client)
      .organizations.list({
        select: ["id"],
        include: { customers: { select: ["id"] } },
      } as never);

    expect(result.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(0);
  });

  it("accepts a numeric tenant value that matches the resolved tenant", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "t" }],
    }));

    const db = betterSupabase.connect(client, { tenant: "42" });

    const same = await db.tags.create({
      organizationId: 42,
      name: "x",
    } as never);

    expect(same.ok).toBe(true);

    const other = await db.tags.create({
      organizationId: 7,
      name: "x",
    } as never);

    expect(other.error?.kind).toBe("forbidden");
    expect(requests).toHaveLength(1);
  });

  it("skips the filter with allTenants", async () => {
    const { client, last } = capturingClient();
    await betterSupabase
      .connect(client)
      .customers.list({ select: ["id"], allTenants: true });

    expect(query(last())).toEqual(["select=id", "order=id.asc"]);
  });

  it("skips the scope for an all-tenants context, including after $with", async () => {
    const { client, last, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const db = betterSupabase
      .connect(client, allTenantsContext({}))
      .$with({ actor: { id: USER, kind: "service" } });

    await db.customers.list({ select: ["id"] });

    expect(query(last())).toEqual(["select=id", "order=id.asc"]);

    await db.customers.create(
      { organizationId: ORG, name: "A" },
      { select: ["id"] },
    );

    expect(requests.at(-1)?.body).toEqual({ organization_id: ORG, name: "A" });

    const spoofed = await betterSupabase
      .connect(client, JSON.parse('{"allTenants":true}'))
      .customers.list({ select: ["id"] });

    expect(spoofed.error).toMatchObject({ kind: "forbidden" });
  });
});

describe("actor", () => {
  it("stamps createdBy and updatedBy from the context actor", async () => {
    const betterSupabase = base.use(createdByExtension());

    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const db = betterSupabase.connect(client, {
      actor: { id: USER, kind: "user" },
    });

    await db.customers.create(
      { organizationId: ORG, name: "A" },
      { select: ["id"] },
    );
    await db.customers.update("c", { name: "B" }, { select: ["id"] });

    expect(requests[0]?.body).toEqual({
      organization_id: ORG,
      name: "A",
      created_by: USER,
      updated_by: USER,
    });
    expect(requests[1]?.body).toEqual({ name: "B", updated_by: USER });
  });

  it("stamps impersonatedBy from the impersonator, and leaves it alone otherwise", async () => {
    const customers = schema.meta.tables["customers"]!;

    const impersonation = createSupabase(
      defineSchema<Models, Database, Functions>({
        ...schema.meta,
        tables: {
          ...schema.meta.tables,
          customers: {
            ...customers,
            columns: {
              ...customers.columns,
              impersonatedBy: {
                db: "impersonated_by",
                type: "uuid",
                nullable: true,
                hasDefault: true,
              },
            },
            flags: {
              ...customers.flags,
              actor: {
                ...customers.flags.actor,
                impersonatedBy: "impersonatedBy",
              },
            },
          },
        },
      }),
      { now: () => NOW },
    ).use(createdByExtension());

    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const ADMIN = "00000000-0000-4000-8000-0000000000ad";

    const impersonated = impersonation.connect(client, {
      actor: { id: USER, kind: "user", impersonator: ADMIN },
    });

    await impersonated.customers.create(
      { organizationId: ORG, name: "A" },
      { select: ["id"] },
    );
    await impersonation
      .connect(client, { actor: { id: USER, kind: "user" } })
      .customers.update("c", { name: "B" }, { select: ["id"] });

    expect(requests[0]?.body).toMatchObject({
      created_by: USER,
      updated_by: USER,
      impersonated_by: ADMIN,
    });
    expect(requests[1]?.body).toEqual({ name: "B", updated_by: USER });

    const forged = await impersonated.customers.update("c", {
      // @ts-expect-error -- the fixture models have no impersonatedBy column
      impersonatedBy: USER,
    });

    expect(forged.error?.message).toContain("actor()");
  });

  it("refuses caller-supplied actor and soft-delete columns without override", async () => {
    const betterSupabase = base.use(createdByExtension()).use(trashExtension());

    const { client, requests } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    const db = betterSupabase.connect(client, {
      actor: { id: USER, kind: "user" },
    });

    const forged = await db.customers.update("c", { updatedBy: "someone" });

    expect(forged.error?.message).toContain("actor()");

    const archived = await db.customers.update("c", {
      archivedAt: NOW.toString(),
    });

    expect(archived.error?.message).toContain("softDelete()");
    expect(requests).toHaveLength(0);
    expect((await db.customers.restore("c")).ok).toBe(true);
    expect(requests).toHaveLength(1);
  });

  it("records who soft-deleted a row", async () => {
    const betterSupabase = base.use(createdByExtension()).use(trashExtension());

    const { client, last } = capturingClient(() => ({
      status: 204,
      headers: { "content-range": "*/1" },
    }));

    await betterSupabase
      .connect(client, { actor: { id: USER, kind: "user" } })
      .customers.delete("c");

    expect(last().body).toEqual({
      archived_at: NOW.toString(),
      updated_by: USER,
    });
  });
});

describe("validation", () => {
  const betterSupabase = base
    .use(validation({ schemas: validators }))
    .use(membershipsExtension());

  it("rejects invalid writes before sending them", async () => {
    const { client, requests } = capturingClient();
    const db = betterSupabase.connect(client, { tenant: ORG });

    const result = await db.customers.create({
      name: "A",
      status: "deleted",
    } as never);

    expect(result.error).toMatchObject({ kind: "validation", status: 422 });
    expect(
      result.error?.kind === "validation" && result.error.issues[0]?.path,
    ).toEqual(["status"]);
    expect(requests).toHaveLength(0);
  });

  it("validates codec columns as app values and sends them as text", async () => {
    const customers = schema.meta.tables["customers"]!;

    const withCodec = {
      ...schema,
      meta: {
        ...schema.meta,
        tables: {
          ...schema.meta.tables,
          customers: {
            ...customers,
            columns: {
              ...customers.columns,
              createdAt: {
                ...customers.columns["createdAt"]!,
                codec: "instant" as const,
              },
            },
          },
        },
      },
    };

    const seen: unknown[] = [];

    const insert: StandardSchemaV1 = {
      "~standard": {
        version: 1,
        vendor: "test",
        validate: (value) => {
          const row = value as Record<string, unknown>;
          seen.push(row["createdAt"]);

          return row["createdAt"] instanceof Temporal.Instant
            ? { value: row }
            : { issues: [{ message: "not an instant", path: ["createdAt"] }] };
        },
      },
    };

    const { client, last } = capturingClient(() => ({
      status: 201,
      body: [{ id: "c" }],
    }));

    const result = await createSupabase(withCodec as typeof schema)
      .use(validation({ schemas: { customers: { insert } } }))
      .connect(client)
      .customers.create(
        { organizationId: ORG, name: "A", createdAt: NOW } as never,
        { select: ["id"] },
      );

    expect(result.error).toBeNull();
    expect(seen[0]).toBeInstanceOf(Temporal.Instant);
    expect(last().body).toMatchObject({ created_at: NOW.toString() });
  });

  it("keeps columns other plugins filled when the schema strips unknown keys", async () => {
    const strip: StandardSchemaV1 = {
      "~standard": {
        version: 1,
        vendor: "test",
        validate: (value) => {
          const { name } = value as { name: string };

          return { value: { name: name.trim() } };
        },
      },
    };

    const { client, last } = capturingClient(() => ({ status: 201, body: [] }));

    const result = await base
      .use(validation({ schemas: { customers: { insert: strip } } }))
      .use(membershipsExtension())
      .connect(client, { tenant: ORG })
      .customers.create({ name: " A " } as never, { returning: false });

    expect(result.error).toBeNull();
    expect(last().body).toEqual({ name: "A", organization_id: ORG });
  });

  it("runs after other plugins and prefixes bulk issues with the row index", async () => {
    const { client, requests } = capturingClient(() => ({
      status: 201,
      body: [],
    }));

    const db = betterSupabase.connect(client, { tenant: ORG });

    expect(
      (await db.customers.create({ name: "A" } as never, { returning: false }))
        .ok,
    ).toBe(true);

    const bulk = await db.tags.create([
      { name: "a" },
      { name: "b", color: "pink" },
    ] as never);

    expect(
      bulk.error?.kind === "validation" && bulk.error.issues[0]?.path,
    ).toEqual([1, "color"]);
    expect(requests).toHaveLength(1);
  });
});
