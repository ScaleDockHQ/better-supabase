import type { createClient } from "@supabase/supabase-js";

import { describe, expect, it, vi } from "vitest";

import { templateContext } from "../../src/cli/db-reset.ts";

const answers = vi.hoisted(() => ({
  rest: 404,
  authError: null as Error | null,
  storageError: null as Error | null,
}));

vi.mock(import("@supabase/supabase-js"), () => ({
  // SAFETY: the probe only calls from, auth.admin.listUsers and listBuckets.
  createClient: (() => ({
    from: () => ({
      select: () => ({
        limit: () => Promise.resolve({ status: answers.rest }),
      }),
    }),
    auth: {
      admin: { listUsers: () => Promise.resolve({ error: answers.authError }) },
    },
    storage: {
      listBuckets: () => Promise.resolve({ error: answers.storageError }),
    },
  })) as unknown as typeof createClient,
}));

const ctx = templateContext({
  root: "/x",
  env: {},
  log: () => {},
  supabase: () => Promise.resolve({ code: 0, stdout: "", stderr: "" }),
  run: () => Promise.resolve({ code: 0, stdout: "", stderr: "" }),
});

describe("the default service probe", () => {
  it("reads readiness from the official client", async () => {
    const probe = await ctx.probe("http://127.0.0.1:54321", "key");

    expect(await probe.rest()).toBe(true);
    expect(await probe.auth()).toBe(true);
    expect(await probe.storage()).toBe(true);

    answers.rest = 503;
    answers.authError = new Error("down");
    answers.storageError = new Error("down");

    expect(await probe.rest()).toBe(false);
    expect(await probe.auth()).toBe(false);
    expect(await probe.storage()).toBe(false);

    answers.rest = 0;

    expect(await probe.rest()).toBe(false);
  });
});
