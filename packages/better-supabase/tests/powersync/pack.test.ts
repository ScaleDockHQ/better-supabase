import { describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type {
  CrudEntryLike,
  OfflinePack,
  PackConflict,
  PackResolution,
  PackTableRoute,
} from "../../src/powersync/index.ts";

import { dbError } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import {
  definePack,
  isOfflinePack,
  packRoutes,
} from "../../src/powersync/index.ts";

type Row = Record<string, unknown>;

function route(server: Row | null | Result<Row | null>) {
  const writes: CrudEntryLike[] = [];

  const answer: Result<Row | null> =
    server !== null && "ok" in server && typeof server.ok === "boolean"
      ? (server as Result<Row | null>)
      : ok(server);

  const tableRoute: PackTableRoute = {
    write: (entry) => {
      writes.push(entry);

      return Promise.resolve(ok(undefined));
    },
    read: () => Promise.resolve(answer),
  };

  return { writes, tableRoute };
}

function single(
  conflict: PackConflict,
  tableRoute: PackTableRoute,
  resolutions: PackResolution[] = [],
) {
  const pack: OfflinePack = {
    apiVersion: 1,
    name: "p",
    tables: { jobs: { table: "dispatch.workOrders", conflict } },
  };

  const routes = packRoutes(
    pack,
    {
      jobs: {
        table: "work_orders",
        columns: { updatedAt: "updated_at", status: "status" },
      },
    },
    { jobs: tableRoute },
    { onResolved: (resolution) => resolutions.push(resolution) },
  );

  return routes["work_orders"]!;
}

const patch = (opData: Row, previousValues?: Row): CrudEntryLike => ({
  op: "PATCH",
  table: "work_orders",
  id: "j",
  opData,
  ...(previousValues === undefined ? {} : { previousValues }),
});

describe("last-writer-wins", () => {
  const rule: PackConflict = { rule: "last-writer-wins", by: "updatedAt" };

  it("writes the device's change when it is later, Postgres timestamps included", async () => {
    const { writes, tableRoute } = route({
      updated_at: "2026-12-09 10:00:00+00",
    });

    await single(
      rule,
      tableRoute,
    )(patch({ updated_at: "2026-12-09T10:30:00.000Z" }));

    expect(writes).toHaveLength(1);
  });

  it("drops it when the server's row is later and reports the server as winner", async () => {
    const { writes, tableRoute } = route({
      updated_at: "2026-12-09T11:00:00Z",
    });

    const resolutions: PackResolution[] = [];

    const result = await single(
      rule,
      tableRoute,
      resolutions,
    )(patch({ updated_at: "2026-12-09T10:30:00Z" }));

    expect(result.ok).toBe(true);
    expect(writes).toHaveLength(0);
    expect(resolutions.map((each) => each.winner)).toStrictEqual(["server"]);
  });

  it("replays inserts and deletes without reading the server", async () => {
    const { writes, tableRoute } = route(err(dbError("network", "down")));
    const replay = single(rule, tableRoute);

    await replay({ op: "PUT", table: "work_orders", id: "j", opData: {} });
    await replay({ op: "DELETE", table: "work_orders", id: "j" });

    expect(writes.map((entry) => entry.op)).toStrictEqual(["PUT", "DELETE"]);
  });

  it("passes a failed read on, so the connector retries", async () => {
    const { tableRoute } = route(err(dbError("network", "down")));

    expect(
      await single(rule, tableRoute)(patch({ updated_at: "x" })),
    ).toMatchObject({ ok: false, error: { kind: "network" } });
  });

  it("reports a row the server deleted as not found", async () => {
    const { tableRoute } = route(null);

    expect(
      await single(rule, tableRoute)(patch({ updated_at: "x" })),
    ).toMatchObject({ ok: false, error: { kind: "not_found" } });
  });
});

describe("server-wins", () => {
  const rule: PackConflict = { rule: "server-wins", by: "updatedAt" };

  it("drops the change when the server row moved on from the synced one", async () => {
    const { writes, tableRoute } = route({
      updated_at: "2026-12-09T08:00:00Z",
    });

    await single(
      rule,
      tableRoute,
    )(
      patch(
        { status: "done", updated_at: "2026-12-09T09:00:00Z" },
        { updated_at: "2026-12-09T07:00:00Z" },
      ),
    );

    expect(writes).toHaveLength(0);
  });

  it("writes it when the server row is still the synced one", async () => {
    const { writes, tableRoute } = route({
      updated_at: "2026-12-09T07:00:00Z",
    });

    await single(
      rule,
      tableRoute,
    )(
      patch(
        { status: "done", updated_at: "2026-12-09T09:00:00Z" },
        { updated_at: "2026-12-09T07:00:00.000Z" },
      ),
    );

    expect(writes).toHaveLength(1);
  });

  it("compares with the device's stamp when the table keeps no previous values", async () => {
    const { writes, tableRoute } = route({
      updated_at: "2026-12-09T08:00:00Z",
    });

    const replay = single(rule, tableRoute);

    await replay(patch({ updated_at: "2026-12-09T09:00:00Z" }));
    await replay(patch({ updated_at: "2026-12-09T07:30:00Z" }));

    expect(writes).toHaveLength(1);
  });
});

describe("merge", () => {
  it("writes the merged patch, or nothing when merge keeps the server row", async () => {
    const { writes, tableRoute } = route({
      status: "on_site",
      updated_at: "2026-12-09T08:00:00Z",
    });

    const seen: unknown[] = [];

    const replay = single(
      {
        rule: "merge",
        by: "updatedAt",
        merge: (input) => {
          seen.push(input);

          return input.local["status"] === "done"
            ? { status: "done" }
            : undefined;
        },
      },
      tableRoute,
    );

    const base = { status: "scheduled", updated_at: "2026-12-09T07:00:00Z" };

    await replay(patch({ status: "done", note: "x" }, base));
    await replay(patch({ status: "en_route" }, base));

    expect(writes.map((entry) => entry.opData)).toStrictEqual([
      { status: "done" },
    ]);
    expect(seen[0]).toStrictEqual({
      base,
      local: { status: "done", note: "x" },
      server: { status: "on_site", updated_at: "2026-12-09T08:00:00Z" },
    });
  });
});

describe("append-only", () => {
  it("counts a repeated insert as applied and refuses any change without `after`", async () => {
    const writes: string[] = [];

    const replay = single(
      { rule: "append-only" },
      {
        write: (entry) => {
          writes.push(entry.op);

          return Promise.resolve(err(dbError("conflict", "exists")));
        },
      },
    );

    expect(
      await replay({ op: "PUT", table: "work_orders", id: "j" }),
    ).toStrictEqual(ok(undefined));
    expect(await replay(patch({ status: "x" }))).toMatchObject({
      ok: false,
      error: { kind: "invalid_request" },
    });
    expect(writes).toStrictEqual(["PUT"]);
  });

  it("needs a read route to check `after`", async () => {
    const replay = single(
      { rule: "append-only", after: { column: "status", in: ["done"] } },
      { write: () => Promise.resolve(ok(undefined)) },
    );

    expect(await replay(patch({ status: "x" }))).toMatchObject({
      ok: false,
      error: { kind: "unsupported" },
    });
  });
});

describe("definePack", () => {
  const tables = { jobs: { table: "dispatch.workOrders" } } as const;

  it("refuses another apiVersion, a name that isn't snake case and a bad join", () => {
    expect(() => definePack({ apiVersion: 2 as 1, name: "p", tables })).toThrow(
      "apiVersion 2 is not supported",
    );
    expect(() => definePack({ apiVersion: 1, name: "Pack", tables })).toThrow(
      'offline pack name "Pack" is not snake case',
    );
    expect(() =>
      definePack({
        apiVersion: 1,
        name: "p",
        tables: {
          jobs: { table: "dispatch.workOrders" },
          parts: {
            table: "dispatch.parts",
            via: { pack: "jobs", on: { workOrder: "id", id: "id" } },
          },
        },
      }),
    ).toThrow("joins on 2 columns; name one pair");
  });

  it("is recognized by the config check", () => {
    expect(
      isOfflinePack(definePack({ apiVersion: 1, name: "p", tables })),
    ).toBe(true);
    expect(isOfflinePack({ name: "p", tables })).toBe(false);
  });
});

describe("packRoutes", () => {
  it("needs every pack table on the device and a route for each writable one", () => {
    const pack: OfflinePack = {
      apiVersion: 1,
      name: "p",
      tables: {
        jobs: {
          table: "dispatch.workOrders",
          conflict: { rule: "append-only" },
        },
      },
    };

    expect(() => packRoutes(pack, {}, {})).toThrow("packTables has no p.jobs");
    expect(() =>
      packRoutes(pack, { jobs: { table: "work_orders", columns: {} } }, {}),
    ).toThrow("p.jobs has a conflict rule and no route");
  });
});
