import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";

const MODULES = ["permissions", "outbox", "webhooks"];

const render = (
  webhooks: object = {},
  layout: Omit<BlockSqlLayout, "modules"> = {},
): string =>
  renderBlocks(MODULES, { ...layout, modules: { webhooks } }).find((file) =>
    file.path.includes("webhooks"),
  )!.contents;

/** The body of one `create or replace function` in `sql`. */
function fn(sql: string, name: string): string {
  const start = sql.indexOf(
    `create or replace function "better_supabase"."${name}"(`,
  );

  expect(start).toBeGreaterThan(-1);

  return sql.slice(start, sql.indexOf("$$;", start));
}

describe("webhook endpoint action keys", () => {
  it("checks the manage key for create, update and delete by default", () => {
    const sql = render();

    for (const name of [
      "create_webhook_endpoint",
      "update_webhook_endpoint",
      "delete_webhook_endpoint",
    ]) {
      expect(fn(sql, name)).toContain("'webhooks.manage'");
    }
  });

  it("checks the key the app names for each action", () => {
    const sql = render({
      permissions: {
        create: "hooks.create",
        update: "hooks.update",
        delete: "hooks.delete",
      },
    });

    expect(fn(sql, "create_webhook_endpoint")).toContain("'hooks.create'");
    expect(fn(sql, "update_webhook_endpoint")).toContain("'hooks.update'");
    expect(fn(sql, "delete_webhook_endpoint")).toContain("'hooks.delete'");
    expect(fn(sql, "create_webhook_endpoint")).not.toContain(
      "'webhooks.manage'",
    );
  });

  it("falls back to the app's manage key for an action it doesn't name", () => {
    const sql = render({
      permissions: { manage: "hooks.manage", delete: "hooks.delete" },
    });

    expect(fn(sql, "create_webhook_endpoint")).toContain("'hooks.manage'");
    expect(fn(sql, "delete_webhook_endpoint")).toContain("'hooks.delete'");
  });
});

describe("webhook endpoint provider actionKeys", () => {
  it("uses the provider's key for an action the app doesn't name", () => {
    const sql = render(
      { permissions: { update: "hooks.update" } },
      {
        providerActionKeys: {
          blocks: {
            webhooks: { create: "vendor.create", update: "vendor.update" },
          },
        },
      },
    );

    expect(fn(sql, "create_webhook_endpoint")).toContain("'vendor.create'");
    expect(fn(sql, "update_webhook_endpoint")).toContain("'hooks.update'");
    expect(fn(sql, "delete_webhook_endpoint")).toContain("'webhooks.manage'");
  });
});

describe("webhooks.options.endpointFields", () => {
  it("adds nothing by default", () => {
    const sql = render();

    expect(sql).not.toContain("record_tables");
    expect(fn(sql, "create_webhook_endpoint")).not.toContain(
      "when 'createdBy' then",
    );
  });

  it("adds record_tables with a GIN index and lets the functions write it", () => {
    const sql = render({ options: { endpointFields: ["recordTables"] } });

    expect(sql).toContain(`"record_tables" text[] not null default '{}'`);
    expect(sql).toContain("webhook_endpoints_record_tables_idx");
    expect(sql).toContain('using gin ("record_tables")');
    expect(fn(sql, "create_webhook_endpoint")).toContain("'recordTables'");
    expect(fn(sql, "update_webhook_endpoint")).toContain("'recordTables'");
    expect(fn(sql, "list_webhook_endpoints")).toContain(
      `'recordTables', d."record_tables"`,
    );
  });

  it("lets only the service role name the creator", () => {
    const create = fn(
      render({ options: { endpointFields: ["createdBy"] } }),
      "create_webhook_endpoint",
    );

    expect(create).toContain("when 'createdBy' then");
    expect(create).toContain(
      "coalesce((create_webhook_endpoint.fields ->> 'createdBy')::uuid, auth.uid())",
    );
    expect(create).toMatch(/when 'createdBy' then .*or not \(/u);
  });

  it("keeps createdBy out when the app maps the column away", () => {
    const create = fn(
      render({
        columns: { endpoints: { createdBy: null } },
        options: { endpointFields: ["createdBy"] },
      }),
      "create_webhook_endpoint",
    );

    expect(create).not.toContain("when 'createdBy' then");
  });

  it("refuses an unknown field", () => {
    expect(() =>
      moduleBody("webhooks", {
        modules: { webhooks: { options: { endpointFields: ["secret"] } } },
      }),
    ).toThrow(/endpointFields/u);
  });
});
