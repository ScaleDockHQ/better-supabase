import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const BLOCKS = [
  "memberships",
  "permissions",
  "organizations",
  "queue",
  "audit",
  "sync",
] as const;

const sqlOf = (options: Record<string, unknown> = {}): string =>
  renderBlocks([...BLOCKS], {
    modules: { queue: { options: { backend: "table" } }, sync: { options } },
  })
    .filter((file) => file.module === "sync")
    .map((file) => file.contents)
    .join("\n");

describe("sync module", () => {
  it("renders the tables, policies and functions", () => {
    const sql = sqlOf();

    for (const table of [
      "sync_connections",
      "sync_id_maps",
      "sync_states",
      "sync_connection_cursors",
      "sync_connection_webhook_keys",
    ]) {
      expect(sql).toContain(`create table "better_supabase"."${table}"`);
      expect(sql).toContain(
        `alter table "better_supabase"."${table}" enable row level security`,
      );
    }

    for (const name of [
      "connect_sync",
      "request_sync",
      "claim_sync_states",
      "complete_sync_state",
      "fail_sync_state",
      "resolve_sync_state",
      "lookup_sync_id",
      "link_sync_id",
      "get_sync_cursor",
      "advance_sync_cursor",
      "record_sync_webhook",
      "due_sync_connections",
      "get_sync_credential",
    ]) {
      expect(sql).toContain(`"better_supabase"."${name}"`);
    }
  });

  it("never grants the service work to users", () => {
    const sql = sqlOf();

    expect(sql).toMatch(
      /grant execute on function "better_supabase"\."claim_sync_states"[^;]*to service_role/,
    );
    expect(sql).not.toMatch(
      /grant execute on function "better_supabase"\."claim_sync_states"[^;]*to authenticated/,
    );
  });

  it("takes the retry settings as options", () => {
    const sql = sqlOf({
      maxAttempts: 3,
      retryBaseSeconds: 5,
      retryMaxSeconds: 50,
      leaseSeconds: 60,
    });

    expect(sql).toContain("5::numeric");
    expect(sql).toContain("60");
  });

  it("refuses bad options", () => {
    expect(() => sqlOf({ maxAttempts: 0 })).toThrow("maxAttempts");
    expect(() => sqlOf({ retryBaseSeconds: 1.5 })).toThrow("retryBaseSeconds");
    expect(() => sqlOf({ leaseSeconds: 1 })).toThrow("leaseSeconds");
    expect(() => sqlOf({ retryBaseSeconds: 100, retryMaxSeconds: 10 })).toThrow(
      "must not exceed",
    );
  });
});
