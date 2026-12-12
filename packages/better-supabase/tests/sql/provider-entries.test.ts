import { describe, expect, it } from "vitest";

import { moduleContext } from "../../src/sql/module-context.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { moduleProvider } from "../fixtures/authorization-provider.ts";

describe("provider entries in the module context", () => {
  it("runs with the module registry bound", () => {
    expect(Object.keys(SQL_MODULES)).not.toHaveLength(0);
  });

  it("answers fieldWrites by table, qualified or not", () => {
    const ctx = moduleContext("comments", {
      accessProvider: {
        ...moduleProvider,
        fieldWrites: { "public.orders": { columns: ["status"] } },
      },
    });

    expect(ctx.fieldWrites("orders")).toStrictEqual({ columns: ["status"] });
    expect(ctx.fieldWrites("public.orders")).toStrictEqual({
      columns: ["status"],
    });
    expect(ctx.fieldWrites("invoices")).toBeUndefined();
  });

  it("answers fieldViews by table, qualified or not", () => {
    const ctx = moduleContext("comments", {
      accessProvider: {
        ...moduleProvider,
        fieldViews: {
          orders: { view: "app.orders_masked", fieldsColumn: "fields" },
        },
      },
    });

    expect(ctx.fieldViews("public.orders")).toStrictEqual({
      view: "app.orders_masked",
      fieldsColumn: "fields",
    });
    expect(ctx.fieldViews("orders")?.view).toBe("app.orders_masked");
    expect(ctx.fieldViews("invoices")).toBeUndefined();
  });

  it("answers nothing without entries", () => {
    const ctx = moduleContext("comments", { accessProvider: moduleProvider });

    expect(ctx.fieldViews("orders")).toBeUndefined();
    expect(ctx.fieldWrites("orders")).toBeUndefined();
    expect(ctx.planTenants("pro")).toBeUndefined();
  });

  it("fills tenantsWithPlan with the plan literal and the scope", () => {
    const ctx = moduleContext("comments", {
      accessProvider: {
        ...moduleProvider,
        functions: {
          ...moduleProvider.functions,
          tenantsWithPlan: "authz.tenants_with_plan({plan})",
        },
      },
    });

    expect(ctx.planTenants("pro")).toBe(
      "select t.id from authz.tenants_with_plan('pro') as t(id)",
    );
  });
});
