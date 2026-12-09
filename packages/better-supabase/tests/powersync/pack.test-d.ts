import { describe, expectTypeOf, it } from "vitest";

import type { PackColumn, PackTableName } from "../../src/powersync/index.ts";

import { definePack, packRoutes } from "../../src/powersync/index.ts";

describe("definePack types", () => {
  it("names block tables and their logical columns", () => {
    expectTypeOf<"dispatch.workOrders">().toExtend<PackTableName>();
    expectTypeOf<"dispatch.nope">().not.toExtend<PackTableName>();
    expectTypeOf<"technician">().toExtend<PackColumn<"dispatch.workOrders">>();
    expectTypeOf<"technicianId">().not.toExtend<
      PackColumn<"dispatch.workOrders">
    >();
  });

  it("checks tables, columns, joins and conflict columns", () => {
    const pack = definePack({
      apiVersion: 1,
      name: "p",
      tables: {
        jobs: {
          table: "dispatch.workOrders",
          where: { technician: "user" },
          conflict: { rule: "last-writer-wins", by: "updatedAt" },
        },
        parts: {
          table: "dispatch.parts",
          via: { pack: "jobs", on: { workOrder: "id" } },
        },
      },
    });

    definePack({
      apiVersion: 1,
      name: "p",
      // @ts-expect-error: dispatch has no table `orders`
      tables: { jobs: { table: "dispatch.orders" } },
    });

    definePack({
      apiVersion: 1,
      name: "p",
      tables: {
        // @ts-expect-error: work orders have no column `technicianId`
        jobs: { table: "dispatch.workOrders", where: { technicianId: "user" } },
      },
    });

    definePack({
      apiVersion: 1,
      name: "p",
      tables: {
        jobs: { table: "dispatch.workOrders" },
        parts: {
          table: "dispatch.parts",
          // @ts-expect-error: work orders have no column `workOrder`
          via: { pack: "jobs", on: { workOrder: "workOrder" } },
        },
      },
    });

    definePack({
      apiVersion: 1,
      name: "p",
      tables: {
        jobs: { table: "dispatch.workOrders" },
        parts: {
          table: "dispatch.parts",
          // @ts-expect-error: parts have no column `job`
          via: { pack: "jobs", on: { job: "id" } },
        },
      },
    });

    definePack({
      apiVersion: 1,
      name: "p",
      tables: {
        jobs: {
          table: "dispatch.workOrders",
          // @ts-expect-error: work orders have no column `modifiedAt`
          conflict: { rule: "last-writer-wins", by: "modifiedAt" },
        },
      },
    });

    const local = {
      jobs: { table: "work_orders", columns: {} },
      parts: { table: "work_order_parts", columns: {} },
    };

    const write = () =>
      Promise.resolve({ ok: true, data: null, error: null } as const);

    packRoutes(pack, local, { jobs: { write } });

    // @ts-expect-error: parts is read-only, so it takes no route
    packRoutes(pack, local, { jobs: { write }, parts: { write } });

    // @ts-expect-error: jobs is writable and needs a route
    packRoutes(pack, local, {});
  });
});
