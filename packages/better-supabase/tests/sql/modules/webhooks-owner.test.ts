import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const MODULES = ["permissions", "outbox", "webhooks"];

const render = (webhooks: object = {}): string =>
  renderBlocks(MODULES, { modules: { webhooks } }).find((file) =>
    file.path.includes("webhooks"),
  )!.contents;

function fn(sql: string, name: string): string {
  const start = sql.indexOf(
    `create or replace function "better_supabase"."${name}"(`,
  );

  expect(start).toBeGreaterThan(-1);

  return sql.slice(start, sql.indexOf("$$;", start));
}

describe("webhook endpoint owner", () => {
  it("turns an endpoint off when its owner goes away, before the service shortcut", () => {
    const own = fn(render(), "own_webhook_endpoint");

    const orphaned = own.indexOf(
      'if tg_op = \'UPDATE\' and old."created_by" is not null and new."created_by" is null then',
    );

    expect(orphaned).toBeGreaterThan(-1);
    expect(orphaned).toBeLessThan(own.indexOf("or auth.uid() is null then"));
    expect(own.slice(orphaned)).toMatch(
      /new\."enabled" := false;[\s\S]*new\."disabled_reason" := 'owner_removed';[\s\S]*set "status" = 'dead'/,
    );
  });

  it("makes whoever points the endpoint its owner, after the actor stamp", () => {
    const sql = render({ options: { endpointFields: ["recordTables"] } });
    const own = fn(sql, "own_webhook_endpoint");

    expect(sql).toContain(
      'create trigger "bsb_webhook_endpoint_owner" before insert or update on "better_supabase"."webhook_endpoints"',
    );
    expect(own).toContain('new."url" is distinct from old."url"');
    expect(own).toContain(
      'new."event_types" is distinct from old."event_types"',
    );
    expect(own).toContain(
      'new."record_tables" is distinct from old."record_tables"',
    );
    expect(own).toContain('(new."enabled" and not old."enabled")');
    expect(own).not.toContain('new."name" is distinct from');
    expect(own).toContain('new."created_by" := auth.uid();');
    expect(own).toContain('new."owner_changed_at" := clock_timestamp();');
    expect(own).toContain(
      `set "status" = 'dead', "lease_expires_at" = null, "last_error" = 'The endpoint changed owner'`,
    );
    expect(own).toMatch(/if \(coalesce\(nullif\(\(select auth\.jwt\(\)\)/u);
  });

  it("stamps the owner change on update only, so a new endpoint keeps it empty", () => {
    const own = fn(render(), "own_webhook_endpoint");

    const insert = own.slice(
      own.indexOf("if tg_op = 'INSERT' then"),
      own.indexOf("end if;", own.indexOf("if tg_op = 'INSERT' then")),
    );

    expect(insert).toContain('new."created_by" := auth.uid();');
    expect(insert).not.toContain("owner_changed_at");
    expect(
      own.match(/"owner_changed_at" := clock_timestamp\(\)/gu),
    ).toHaveLength(1);
  });

  it("refuses to redeliver what was queued before the owner changed", () => {
    expect(fn(render(), "redeliver_webhook")).toContain(
      `d."owner_changed_at" > v_created`,
    );
  });

  it("writes no owner trigger when the endpoints table has no creator", () => {
    const sql = render({ columns: { endpoints: { createdBy: null } } });

    expect(sql).not.toContain('create trigger "bsb_webhook_endpoint_owner"');
    expect(sql).not.toContain("owner_changed_at");
  });
});

describe("webhook delivery payload", () => {
  it("keeps the payload column out of the member's select grant", () => {
    const sql = render();

    const grant =
      /grant select \(([^)]*)\) on "better_supabase"\."webhook_deliveries" to authenticated;/u.exec(
        sql,
      );

    expect(grant?.[1]).toContain('"status"');
    expect(grant?.[1]).toContain('"read_permission"');
    expect(grant?.[1]).not.toContain('"payload"');
  });

  it("stores the event's read permission and reads the payload back only with it", () => {
    const sql = render();

    expect(fn(sql, "publish_webhook_event")).toContain(
      '"subject", "read_permission")',
    );
    expect(fn(sql, "get_webhook_delivery")).toContain(
      `coalesce(v."read_permission", 'webhooks.read')`,
    );
    expect(fn(sql, "get_webhook_delivery")).toContain(
      "jsonb_build_object('payload', v.\"payload\")",
    );
  });
});
