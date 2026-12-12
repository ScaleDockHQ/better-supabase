import { describe, expect, it } from "vitest";

import {
  SyncProviderError,
  backoffSeconds,
  resolveConflict,
} from "../../../src/blocks/sync/provider.ts";

describe("SyncProviderError", () => {
  it("carries how the call failed", () => {
    const cause = new Error("socket");

    const error = new SyncProviderError("slow down", {
      kind: "rate_limited",
      code: "429",
      retryAfterSeconds: 30,
      scope: "connection",
      remote: { id: "R-1" },
      cause,
    });

    expect(error.name).toBe("SyncProviderError");
    expect(error.kind).toBe("rate_limited");
    expect(error.code).toBe("429");
    expect(error.retryAfterSeconds).toBe(30);
    expect(error.scope).toBe("connection");
    expect(error.remote).toEqual({ id: "R-1" });
    expect(error.cause).toBe(cause);
  });

  it("scopes to the record by default", () => {
    const error = new SyncProviderError("down", { kind: "transient" });

    expect(error.scope).toBe("record");
    expect(error.cause).toBeUndefined();
  });
});

describe("resolveConflict", () => {
  it("follows local_wins and remote_wins", () => {
    expect(resolveConflict("local_wins", {}, {})).toBe("push_local");
    expect(resolveConflict("remote_wins", {}, {})).toBe("accept_remote");
  });

  it("compares change times for last_write_wins", () => {
    const older = "2026-01-01T00:00:00Z";
    const newer = "2026-02-01T00:00:00Z";

    expect(
      resolveConflict(
        "last_write_wins",
        { updatedAt: newer },
        { updatedAt: older },
      ),
    ).toBe("push_local");
    expect(
      resolveConflict(
        "last_write_wins",
        { updatedAt: older },
        { updatedAt: newer },
      ),
    ).toBe("accept_remote");
    expect(
      resolveConflict(
        "last_write_wins",
        { updatedAt: older },
        { updatedAt: older },
      ),
    ).toBe("push_local");
    expect(resolveConflict("last_write_wins", {}, { updatedAt: newer })).toBe(
      "push_local",
    );
  });
});

describe("backoffSeconds", () => {
  it("doubles per try up to the cap", () => {
    expect(backoffSeconds(1)).toBe(30);
    expect(backoffSeconds(2)).toBe(60);
    expect(backoffSeconds(3, { baseSeconds: 10 })).toBe(40);
    expect(backoffSeconds(30)).toBe(3600);
    expect(backoffSeconds(0, { baseSeconds: 5 })).toBe(5);
    expect(backoffSeconds(6, { maxSeconds: 100 })).toBe(100);
  });

  it("prefers the provider's delay within bounds", () => {
    expect(backoffSeconds(1, { retryAfterSeconds: 12.2 })).toBe(13);
    expect(backoffSeconds(1, { retryAfterSeconds: 0 })).toBe(1);
    expect(backoffSeconds(1, { retryAfterSeconds: 10_000_000 })).toBe(86_400);
  });
});
