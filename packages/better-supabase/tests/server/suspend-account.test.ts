import type { SupabaseClient } from "@supabase/supabase-js";

import { describe, expect, it, vi } from "vitest";

import type { SqlClient } from "../../src/postgres/executor.ts";

import { DbException, dbError } from "../../src/core/errors.ts";
import {
  endSessions,
  lastSignIns,
  suspendAccount,
} from "../../src/server/suspend-account.ts";

const USER = "6f1f5b8e-2c1d-4a3b-9e7f-0a1b2c3d4e5f";

type UpdateUser = (
  id: string,
  attributes: { ban_duration: string },
) => Promise<{ error: unknown }>;

function setup(
  options: { ended?: number; sqlError?: Error; updateUser?: UpdateUser } = {},
) {
  const order: string[] = [];

  const queryRaw = vi.fn(async (text: string, params?: unknown[]) => {
    order.push("sessions");

    if (options.sqlError) {
      throw options.sqlError;
    }

    expect(params).toEqual([USER]);
    expect(text).toContain(
      "delete from auth.sessions where user_id = $1::uuid",
    );
    expect(text).toContain(
      "delete from auth.refresh_tokens where user_id = $1::text",
    );

    return [{ ended: options.ended ?? 2 }];
  });

  const sql = { queryRaw } as unknown as SqlClient;

  const updateUserById = vi.fn<UpdateUser>(async (_id, attributes) => {
    order.push(`ban:${attributes.ban_duration}`);

    return options.updateUser
      ? options.updateUser(_id, attributes)
      : { error: null };
  });

  const client = {
    auth: { admin: { updateUserById } },
  } as unknown as SupabaseClient;

  return { sql, queryRaw, updateUserById, client, order };
}

describe("endSessions", () => {
  it("deletes the user's sessions and refresh tokens", async () => {
    const { sql } = setup({ ended: 3 });

    expect(await endSessions(sql, USER).orThrow()).toEqual({
      userId: USER,
      ended: 3,
    });
  });

  it("refuses an id that is not a uuid without a query", async () => {
    const { sql, queryRaw } = setup();

    expect(await endSessions(sql, "nope")).toMatchObject({
      ok: false,
      error: { kind: "invalid_request" },
    });
    expect(queryRaw).not.toHaveBeenCalled();
  });

  it("maps a Postgres error", async () => {
    const { sql } = setup({
      sqlError: Object.assign(new Error("permission denied"), {
        code: "42501",
      }),
    });

    expect(await endSessions(sql, USER)).toMatchObject({
      ok: false,
      error: { kind: "forbidden", table: "auth.sessions" },
    });
  });

  it("keeps a database error that is already a DbError", async () => {
    const { sql } = setup({
      sqlError: new DbException(dbError("forbidden", "denied")),
    });

    expect(await endSessions(sql, USER)).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
  });

  it("is exported from the server entry", async () => {
    const server = await import("../../src/server/accounts/index.ts");

    expect(server.endSessions).toBe(endSessions);
    expect(server.suspendAccount).toBe(suspendAccount);
  });
});

describe("suspendAccount", () => {
  it("bans the user and keeps the sessions", async () => {
    const { sql, client, order, queryRaw } = setup({ ended: 1 });

    expect(
      await suspendAccount(client, sql, USER, { suspended: true }).orThrow(),
    ).toEqual({ userId: USER, suspended: true, ended: 0 });
    expect(order).toEqual(["ban:876000h"]);
    expect(queryRaw).not.toHaveBeenCalled();
  });

  it("bans the user, then ends every session with endSessions", async () => {
    const { sql, client, order } = setup({ ended: 1 });

    expect(
      await suspendAccount(client, sql, USER, {
        suspended: true,
        endSessions: true,
      }).orThrow(),
    ).toEqual({ userId: USER, suspended: true, ended: 1 });
    expect(order).toEqual(["ban:876000h", "sessions"]);
  });

  it("takes a ban duration and a client factory", async () => {
    const { sql, client, order } = setup();
    await suspendAccount(() => client, sql, USER, {
      suspended: true,
      duration: "24h",
    }).orThrow();

    expect(order).toEqual(["ban:24h"]);
  });

  it("ends the sessions kept during the ban, then lifts it", async () => {
    const { sql, client, order } = setup({ ended: 2 });

    expect(
      await suspendAccount(client, sql, USER, { suspended: false }).orThrow(),
    ).toEqual({ userId: USER, suspended: false, ended: 2 });
    expect(order).toEqual(["sessions", "ban:none"]);
  });

  it("keeps the sessions when Auth refuses the ban", async () => {
    const { sql, client, queryRaw } = setup({
      updateUser: async () => ({
        error: { message: "User not found", status: 404 },
      }),
    });

    expect(
      await suspendAccount(client, sql, USER, {
        suspended: true,
        endSessions: true,
      }),
    ).toMatchObject({ ok: false, error: { kind: "not_found" } });
    expect(queryRaw).not.toHaveBeenCalled();
  });

  it("keeps the ban when ending sessions fails while resuming", async () => {
    const { sql, client, updateUserById } = setup({
      sqlError: new Error("connection reset"),
    });

    expect(
      await suspendAccount(client, sql, USER, { suspended: false }),
    ).toMatchObject({ ok: false, error: { kind: "unexpected" } });
    expect(updateUserById).not.toHaveBeenCalled();
  });

  it("reports a refused unban after the sessions ended", async () => {
    const { sql, client, order } = setup({
      updateUser: async () => ({
        error: { message: "User not found", status: 404 },
      }),
    });

    expect(
      await suspendAccount(client, sql, USER, { suspended: false }),
    ).toMatchObject({ ok: false, error: { kind: "not_found" } });
    expect(order).toEqual(["sessions", "ban:none"]);
  });

  it("maps a thrown Auth failure", async () => {
    const { sql, client } = setup({
      updateUser: async () => {
        throw Object.assign(new Error("fetch failed"), {
          name: "AuthRetryableFetchError",
        });
      },
    });

    expect(
      await suspendAccount(client, sql, USER, { suspended: true }),
    ).toMatchObject({ ok: false, error: { kind: "network" } });
  });

  it("refuses an id that is not a uuid", async () => {
    const { sql, client, updateUserById } = setup();

    expect(
      await suspendAccount(client, sql, "nope", { suspended: true }),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });
    expect(updateUserById).not.toHaveBeenCalled();
  });
});

describe("lastSignIns", () => {
  const OTHER = "0b9d6a54-3c2e-4f10-8a7b-1c2d3e4f5a6b";

  it("reads every user in one query and keys the result by user id", async () => {
    const queryRaw = vi.fn(async () => [
      { user_id: USER, last_sign_in_at: new Date("2026-05-01T10:00:00Z") },
      { user_id: OTHER, last_sign_in_at: null },
    ]);

    const sql = { queryRaw } as unknown as SqlClient;
    const found = await lastSignIns(sql, [USER, OTHER, USER]).orThrow();

    expect(queryRaw).toHaveBeenCalledExactlyOnceWith(
      expect.stringContaining("better_supabase.last_sign_ins($1::uuid[])"),
      [[USER, OTHER]],
    );
    expect(found.get(USER)?.lastSignInAt?.toString()).toBe(
      "2026-05-01T10:00:00Z",
    );
    expect(found.get(OTHER)).toEqual({ userId: OTHER, lastSignInAt: null });
    expect(found.has("missing")).toBe(false);
  });

  it("accepts timestamps that arrive as strings and skips the query without ids", async () => {
    const queryRaw = vi.fn(async () => [
      { user_id: USER, last_sign_in_at: "2026-05-01T10:00:00.5+00:00" },
    ]);

    const sql = { queryRaw } as unknown as SqlClient;
    const found = await lastSignIns(sql, [USER]).orThrow();

    expect(found.get(USER)?.lastSignInAt?.toString()).toBe(
      "2026-05-01T10:00:00.5Z",
    );

    queryRaw.mockClear();

    expect((await lastSignIns(sql, []).orThrow()).size).toBe(0);
    expect(queryRaw).not.toHaveBeenCalled();
  });

  it("refuses an id that is not a uuid and maps a Postgres error", async () => {
    const queryRaw = vi.fn(async () => {
      throw Object.assign(new Error("permission denied"), { code: "42501" });
    });

    const sql = { queryRaw } as unknown as SqlClient;

    expect(await lastSignIns(sql, [USER, "nope"])).toMatchObject({
      ok: false,
      error: { kind: "invalid_request" },
    });
    expect(queryRaw).not.toHaveBeenCalled();
    expect(await lastSignIns(sql, [USER])).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
  });
});

describe("account helpers over a block transport", () => {
  it("ends sessions through end_sessions", async () => {
    const call = vi.fn(async () => 3);

    const result = await endSessions({ call }, USER);

    expect(result.ok && result.data).toEqual({ userId: USER, ended: 3 });
    expect(call).toHaveBeenCalledWith("better_supabase", "end_sessions", {
      p_user: USER,
    });
  });

  it("reads last sign-ins from the rows the Data API returns", async () => {
    const call = vi.fn(async () => [
      { user_id: USER, last_sign_in_at: "2026-01-02T03:04:05Z" },
    ]);

    const result = await lastSignIns({ call }, [USER, USER]);

    expect(call).toHaveBeenCalledWith("better_supabase", "last_sign_ins", {
      p_users: [USER],
    });

    expect(result.ok && result.data.get(USER)?.lastSignInAt?.toString()).toBe(
      "2026-01-02T03:04:05Z",
    );
  });
});
