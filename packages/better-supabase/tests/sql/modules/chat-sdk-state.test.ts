import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/render.ts";

const body = () => moduleBody("chat-sdk-state", { modules: {} })!;

describe("chat-sdk-state module", () => {
  it("keeps every table and function for the service role", () => {
    const sql = body();

    for (const table of [
      "chat_state_subscriptions",
      "chat_state_locks",
      "chat_state_cache",
      "chat_state_lists",
      "chat_state_queues",
      "chat_installations",
    ]) {
      expect(sql).toContain(
        `alter table "better_supabase"."${table}" enable row level security;`,
      );
    }

    const grants = [
      ...sql.matchAll(/grant execute on function [^;]+ to ([^;]+);/g),
    ];

    expect(grants.length).toBeGreaterThan(20);

    for (const grant of grants) {
      expect(grant[1]).toBe("service_role");
    }
  });

  it("reads the wall clock so TTLs pass inside one transaction", () => {
    const sql = body();

    expect(sql).toContain("clock_timestamp()");
    expect(sql).toContain("for update skip locked");
  });

  it("writes nothing in custom mode", () => {
    expect(
      moduleBody("chat-sdk-state", {
        modules: { "chat-sdk-state": { mode: "custom" } },
      }),
    ).toBeUndefined();
  });
});

describe("chat-sdk-state storage", () => {
  const statePg = () =>
    moduleBody("chat-sdk-state", {
      modules: {
        "chat-sdk-state": {
          options: { storage: "state-pg" },
          columns: { lists: { id: "seq" }, queues: { id: "seq" } },
        },
      },
    })!;

  it("shapes the tables like @chat-adapter/state-pg", () => {
    const sql = statePg();

    expect(sql).toContain('"seq" bigserial not null');
    expect(sql).toContain('primary key ("key_prefix", "list_key", "seq")');
    expect(sql).toContain('primary key ("key_prefix", "thread_id", "seq")');
    expect(sql).toContain('"value" text not null');
    expect(sql).not.toContain('"value" jsonb not null');
  });

  it("stores JSON text and reads it back as jsonb", () => {
    const sql = statePg();

    expect(sql).toContain("(value)::text");
    expect(sql).toContain("(entry)::text");
    expect(sql).toContain(`jsonb_build_object('value', (c."value")::jsonb)`);
    expect(sql).toContain(`returning (q."value")::jsonb into v_value`);
  });

  it("refuses an unknown shape", () => {
    expect(() =>
      moduleBody("chat-sdk-state", {
        modules: { "chat-sdk-state": { options: { storage: "redis" } } },
      }),
    ).toThrow(/storage must be "block" or "state-pg"/u);
  });

  it("leaves out the installations when the table is null", () => {
    const sql = moduleBody("chat-sdk-state", {
      modules: { "chat-sdk-state": { tables: { installations: null } } },
    })!;

    expect(sql).not.toContain("chat_installations");
    expect(sql).not.toContain("chat_install");
    expect(sql).toContain("chat_state_subscriptions");
  });
});
