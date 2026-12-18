import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const BLOCKS = [
  "organizations",
  "outbox",
  "audit",
  "subjects",
  "relations",
  "contacts",
  "assets",
  "ledger",
  "rentals",
  "invoices",
  "subscriptions",
];

const render = (module: string): string =>
  renderBlocks(BLOCKS, {
    modules: {
      assets: {
        values: {
          assets: { status: { maintenance: null, retired: "archived" } },
        },
      },
      invoices: {
        values: {
          invoices: {
            status: { issued: ["sent", "overdue"], void: "canceled" },
          },
        },
      },
    },
  })
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

describe("status predicates over mapped values", () => {
  it("lists only rentable assets and never names a label the app lacks", () => {
    const sql = render("rentals");
    const fn = sql.slice(sql.indexOf("list_available_rental_assets"));

    expect(fn).toContain(`a."status" in ('active')`);
    expect(fn).not.toContain("'retired'");
    expect(fn).not.toContain("'archived'");
  });

  it("matches every app value of issued in the subscription runs", () => {
    const sql = render("subscriptions");

    for (const name of [
      "list_subscription_charges_due",
      "close_overdue_subscriptions",
    ]) {
      const fn = sql.slice(
        sql.indexOf(`create or replace function "better_supabase"."${name}"`),
      );

      expect(fn).toContain(
        `i."status" in ('sent', 'overdue', 'partially_paid')`,
      );
    }

    expect(sql).not.toContain("'issued'");
  });
});
