import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (
  options: Record<string, unknown> = {},
  extra: BlockSqlLayout = {},
): string =>
  renderBlocks(["metrics"], {
    ...extra,
    modules: {
      ...extra.modules,
      metrics: { ...extra.modules?.["metrics"], options },
    },
  })
    .filter((file) => file.module === "metrics")
    .map((file) => file.contents)
    .join("\n");

const orders = {
  key: "orders",
  table: "shop.orders",
  measure: "count",
  timeColumn: "placed_at",
  dimensions: ["channel"],
  tz: "Europe/Amsterdam",
  rollup: ["hour", "day"],
};

describe("metrics module", () => {
  it("rolls each stored grain up in the metric's time zone", () => {
    const sql = sqlOf({ metrics: [orders] });

    expect(sql).toContain(`create table "better_supabase"."metric_points"`);
    expect(sql).toContain(
      `v_from := date_trunc('hour', v_since, 'Europe/Amsterdam');`,
    );
    expect(sql).toContain(
      `v_to := ((date_trunc('day', v_until - interval '1 microsecond', 'Europe/Amsterdam')) at time zone 'Europe/Amsterdam' + interval '1 day') at time zone 'Europe/Amsterdam';`,
    );
    expect(sql).toContain(
      `jsonb_build_object('channel', t."channel") as dims, 1::numeric as value, 1::bigint as count\n        from "shop"."orders" t`,
    );
    expect(sql).toContain("when 'day' then 'day'");
    expect(sql).toContain("when 'week' then 'day'");
    expect(sql).toContain("when 'hour' then 'hour'");
    expect(sql).toContain("v_source := 'hour';");
    expect(sql).toContain(
      "perform pg_advisory_xact_lock(hashtext('better_supabase.metrics_rollup'), hashtext('orders'));",
    );
    expect(sql).not.toContain(
      "pg_advisory_xact_lock(hashtext('better_supabase.metrics_rollup'));",
    );
    expect(sql).toContain("now() - interval '3 days'");
  });

  it("skips a subject's soft-deleted rows unless the metric opts out", () => {
    const layout: BlockSqlLayout = {
      subjects: { order: { table: "shop.orders", deletedAt: "archived_at" } },
    };

    expect(sqlOf({ metrics: [orders] }, layout)).toContain(
      `from "shop"."orders" t\n        where t."archived_at" is null`,
    );
    expect(
      sqlOf({ metrics: [{ ...orders, includeDeleted: true }] }, layout),
    ).not.toContain(`t."archived_at"`);
    expect(
      sqlOf({ metrics: [{ ...orders, where: { archived_at: "x" } }] }, layout),
    ).not.toContain(`t."archived_at" is null`);
  });

  it("reads small tables directly and filters rows with where", () => {
    const sql = sqlOf({
      metrics: {
        api_calls: {
          table: "better_supabase.usage_events",
          measure: { sum: "quantity" },
          timeColumn: "recorded_at",
          where: { meter: "api_calls", voided: false, deleted_at: null, n: 1 },
          rollup: false,
          permission: "metrics.manage",
        },
      },
      window: "12 hours",
    });

    expect(sql).toContain(
      `coalesce(t."quantity", 0)::numeric as value, 1::bigint as count`,
    );
    expect(sql).toContain(
      `where t."meter" = 'api_calls'\n          and t."voided" = false\n          and t."deleted_at" is null\n          and t."n" = 1`,
    );
    expect(sql).toContain("v_source := null;");
    expect(sql).not.toContain('from "better_supabase"."metric_points" p');
    expect(sql).toContain(`'metrics.manage'`);
    expect(sql).toContain("now() - interval '12 hours'");
  });

  it("averages over the rows with a value", () => {
    const sql = sqlOf({
      metrics: [
        {
          key: "basket",
          table: "orders",
          measure: { avg: "total" },
          timeColumn: "placed_at",
        },
      ],
    });

    expect(sql).toContain(
      `t."total"::numeric as value, (t."total" is not null)::int::bigint as count`,
    );
    expect(sql).toContain("round(p.value / nullif(p.count, 0), 6)");
    expect(sql).toContain(`from "public"."orders" t`);
  });

  it("renders the functions without metrics", () => {
    const sql = sqlOf();

    expect(sql).toContain("p_metric <> all (array[]::text[])");
    expect(sql).toContain("METRIC_UNKNOWN");
    expect(sql).toContain(`select '[]'::jsonb`);
  });

  it("rejects a bad window and bad definitions", () => {
    expect(() => sqlOf({ window: "forever" })).toThrow(
      "options.window must be an interval",
    );
    expect(() =>
      sqlOf({ metrics: [{ ...orders, tz: "Nowhere/Here" }] }),
    ).toThrow("is not an IANA time zone");
  });

  it("renders nothing in custom mode, and runs over the app's points table", () => {
    expect(
      sqlOf({}, { modules: { metrics: { mode: "custom" } } }),
    ).not.toContain("metric_series");

    const overApp = sqlOf(
      { metrics: [orders] },
      {
        modules: { metrics: { tables: { points: "analytics.points" } } },
        ownTables: { "analytics.points": "app.sql" },
      },
    );

    expect(overApp).not.toContain('"better_supabase"."metric_points"');
    expect(overApp).toContain(`delete from "analytics"."points"`);
  });

  it("backfills a metric's history in chunks and on its first rollup", () => {
    const sql = sqlOf({ metrics: [orders], backfillChunk: "2 weeks" });

    expect(sql).toContain(
      "v_lo := greatest(v_hi - interval '2 weeks', v_oldest);",
    );
    expect(sql).toContain(
      `and not exists (select 1 from "better_supabase"."metric_points" p where p."metric" = 'orders') then`,
    );
    expect(sql).toContain(
      `v_total := v_total + ("better_supabase"."metrics_backfill"('orders', null, v_until, null) ->> 'rows')::integer;`,
    );
    expect(sql).toContain("and (p_tenant is null or s.tenant = p_tenant)");
    expect(() =>
      sqlOf({ metrics: [orders], backfillChunk: "forever" }),
    ).toThrow(/backfillChunk/);
  });

  it("reports a metric without stored grains as never pending", () => {
    const sql = sqlOf({ metrics: [{ ...orders, rollup: false }] });

    expect(sql).toContain("'rolledUp', false");
    expect(sql).toContain("'pending', false");
  });
});
