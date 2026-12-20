import { describe, expect, it } from "vitest";

import { renderBlocks } from "../app-columns.ts";

describe("block SQL extension option branches", () => {
  it("renders assets with custody, holds, and vehicles", () => {
    const files = renderBlocks(["assets"], {
      modules: {
        assets: {
          options: {
            custody: true,
            holds: true,
            vehicles: { plateFormats: { NL: "^[A-Z0-9-]{6,8}$" } },
          },
        },
      },
    });

    const sql = files.find((f) => f.module === "assets")?.contents ?? "";

    expect(sql).toContain("set_asset_custody");
    expect(sql).toContain("hold_asset");
    expect(sql).toContain("release_asset_hold");
  });

  it("renders catalog with listings and relationKinds", () => {
    const files = renderBlocks(["catalog"], {
      modules: {
        catalog: { options: { listings: true, relationKinds: ["accessory"] } },
      },
    });

    const sql = files.find((f) => f.module === "catalog")?.contents ?? "";

    expect(sql).toContain("publish_listing");
    expect(sql).toContain("public_listings");
    expect(sql).toContain("public_listing");
  });

  it("renders inventory with serialAssets, timeZone string and function, oneAllocationPerLine, and templates", () => {
    const filesStr = renderBlocks(
      ["assets", "templates", "periods", "inventory"],
      {
        modules: {
          inventory: {
            options: {
              serialAssets: true,
              timeZone: "Europe/Amsterdam",
              oneAllocationPerLine: true,
              templates: true,
              incoming: "derived",
              counts: { rounds: true },
            },
          },
        },
      },
    );

    const sqlStr =
      filesStr.find((f) => f.module === "inventory")?.contents ?? "";

    expect(sqlStr).toContain("receive_asset_unit");
    expect(sqlStr).toContain("hand_over_asset_unit");
    expect(sqlStr).toContain("take_back_asset_unit");
    expect(sqlStr).toContain("Europe/Amsterdam");

    const filesFn = renderBlocks(["periods", "inventory"], {
      modules: {
        inventory: { options: { timeZone: { function: "public.org_tz" } } },
      },
    });

    const sqlFn = filesFn.find((f) => f.module === "inventory")?.contents ?? "";

    expect(sqlFn).toContain("public.org_tz");
  });

  it("renders rentals with pricing, dueEvents, and noOverlap", () => {
    const files = renderBlocks(["assets", "rentals"], {
      modules: {
        assets: { options: { holds: true } },
        rentals: {
          options: { pricing: true, dueEvents: true, noOverlap: true },
        },
      },
    });

    const sql = files.find((f) => f.module === "rentals")?.contents ?? "";

    expect(sql).toContain("public_rental_availability");
    expect(sql).toContain("run_rental_due_events");
  });

  it("renders outbox with isolateTenants and keyRetention", () => {
    const files = renderBlocks(["outbox"], {
      modules: {
        outbox: { options: { isolateTenants: true, keyRetention: "30 days" } },
      },
    });

    const sql = files.find((f) => f.module === "outbox")?.contents ?? "";

    expect(sql).toContain("outbox_replay");
    expect(sql).toContain("outbox_consumer_tenants");
  });

  it("renders state-machine actions with oneOf, run, permission, check, risk, and approvals", () => {
    const files = renderBlocks(["approvals", "state-machine"], {
      modules: {
        "state-machine": {
          options: {
            machines: {
              order: {
                table: "public.orders",
                idColumn: "id",
                idType: "uuid",
                tenantColumn: "organization_id",
                column: "status",
                initial: "draft",
                transitions: {
                  draft: ["submitted", "cancelled"],
                  submitted: ["approved", "rejected"],
                  approved: [],
                  rejected: [],
                  cancelled: [],
                },
                actions: {
                  submit: {
                    from: ["draft"],
                    to: "submitted",
                    permission: "orders.submit",
                    check: "public.can_submit",
                    risk: "medium",
                    requiresApproval: true,
                  },
                  decide: {
                    from: ["submitted"],
                    to: { oneOf: ["approved", "rejected"] },
                    run: "public.decide_order",
                    permission: "orders.decide",
                  },
                },
              },
            },
          },
        },
      },
    });

    const sql = files.find((f) => f.module === "state-machine")?.contents ?? "";

    expect(sql).toContain("run_action");
    expect(sql).toContain("public.decide_order");
    expect(sql).toContain("public.can_submit");
    expect(sql).toContain("status_states");

    // Also cover synthesized actions (when no explicit `actions` are declared).
    const synth = renderBlocks(["state-machine"], {
      modules: {
        "state-machine": {
          options: {
            machines: {
              ticket: {
                table: "public.tickets",
                idColumn: "id",
                idType: "uuid",
                tenantColumn: "organization_id",
                column: "status",
                initial: "open",
                transitions: { open: ["closed"], closed: [] },
                guards: { open: { closed: { permission: "tickets.close" } } },
              },
            },
          },
        },
      },
    });

    const synthSql =
      synth.find((f) => f.module === "state-machine")?.contents ?? "";

    expect(synthSql).toContain("tickets.close");
  });

  it("renders disabled/default option branches across extensions", () => {
    const assetsDefault = renderBlocks(["assets"], {});
    const catalogDefault = renderBlocks(["catalog"], {});
    const rentalsDefault = renderBlocks(["rentals"], {});
    const outboxDefault = renderBlocks(["outbox"], {});
    const inventoryDefault = renderBlocks(["inventory"], {});

    expect(assetsDefault.length).toBeGreaterThan(0);
    expect(catalogDefault.length).toBeGreaterThan(0);
    expect(rentalsDefault.length).toBeGreaterThan(0);
    expect(outboxDefault.length).toBeGreaterThan(0);
    expect(inventoryDefault.length).toBeGreaterThan(0);
  });

  it("renders owner-statements, leases, contracts, warranty, subscriptions, tasks, maintenance, and stored-value extensions", () => {
    const files = renderBlocks(
      [
        "assets",
        "contacts",
        "invoices",
        "rentals",
        "leases",
        "contracts",
        "warranty",
        "subscriptions",
        "tasks",
        "maintenance",
        "stored-value",
        "owner-statements",
      ],
      {
        modules: {
          leases: { options: { dueEvents: true } },
          rentals: { options: { dueEvents: true, pricing: true } },
          maintenance: { options: { workItems: "tasks" } },
          "stored-value": { options: { products: true } },
          "owner-statements": { options: {} },
        },
      },
    );

    const byModule = new Map<string, string>();

    for (const file of files) {
      byModule.set(
        file.module,
        `${byModule.get(file.module) ?? ""}\n${file.contents}`,
      );
    }

    expect(byModule.get("owner-statements")).toContain("pay_owner_statement");
    expect(byModule.get("leases")).toContain("index_lease");
    expect(byModule.get("contracts")).toContain("decide_coverage");
    expect(byModule.get("warranty")).toContain("invoice_warranty_claim");
    expect(byModule.get("subscriptions")).toContain(
      "change_subscription_quantity",
    );
    expect(byModule.get("tasks")).toContain("add_task_blocker");
    expect(byModule.get("maintenance")).toContain("maintenance_task_runs");
    expect(byModule.get("stored-value")).toContain(
      "issue_stored_value_for_invoice",
    );

    // Also render with outbox + scope: "none" + alternate inventory/extension options to cover branch pairs.
    const withOutbox = renderBlocks(
      [
        "outbox",
        "assets",
        "catalog",
        "contacts",
        "invoices",
        "inventory",
        "rentals",
        "leases",
        "contracts",
        "warranty",
        "subscriptions",
        "tasks",
        "maintenance",
        "stored-value",
        "owner-statements",
      ],
      {
        modules: {
          assets: { options: { custody: true, holds: true } },
          catalog: { options: { listings: true, relationKinds: ["part"] } },
          inventory: {
            options: {
              serialAssets: true,
              oneAllocationPerLine: false,
              incoming: "stored",
              counts: { rounds: false },
            },
          },
          leases: { options: { dueEvents: false } },
          rentals: { options: { dueEvents: false, pricing: false } },
          maintenance: { options: { workItems: "dispatch" } },
          "stored-value": { options: { products: false } },
          outbox: { options: { isolateTenants: false } },
          "owner-statements": { options: {} },
        },
      },
    );

    expect(withOutbox.length).toBeGreaterThan(10);

    // Render inventory with optional tables disabled to cover false branches in
    // inventory-extensions.ts and inventory-extension-tables.ts.
    const minInventory = renderBlocks(["inventory"], {
      modules: {
        inventory: {
          tables: {
            purchaseOrders: null,
            purchaseOrderLines: null,
            allocations: null,
            counts: null,
            countLines: null,
          },
          columns: {
            levels: {
              homeBin: null,
              maxLevel: null,
              reorderSupplierType: null,
              reorderSupplierId: null,
            },
            serials: { asset: null, unitCost: null },
          },
        },
      },
    });

    expect(minInventory.length).toBeGreaterThan(0);

    // Cover optional-block false branches in subjects record_overview and
    // state-machine-actions.ts action variants.
    const minSubjects = renderBlocks(["subjects"], {});

    expect(minSubjects.length).toBeGreaterThan(0);

    const minStateMachine = renderBlocks(["state-machine"], {});

    expect(minStateMachine.length).toBeGreaterThan(0);

    const actionStateMachine = renderBlocks(["state-machine"], {
      modules: {
        "state-machine": {
          options: {
            machines: {
              ticket: {
                table: "public.tickets",
                column: "status",
                initial: "open",
                tenant: "organization_id",
                transitions: { open: ["closed"], closed: ["open"] },
                actions: {
                  close: {
                    from: ["open"],
                    to: "closed",
                    requires: "tickets.write",
                    run: "public.close_ticket",
                    input: { reason: "text" },
                  },
                  reopen: { from: ["closed"], to: "open" },
                },
              },
              note: {
                table: "public.notes",
                column: "status",
                initial: "draft",
                tenant: "organization_id",
                transitions: { draft: ["published"] },
              },
            },
          },
        },
      },
    });

    expect(actionStateMachine.length).toBeGreaterThan(0);
  });
});
