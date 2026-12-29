import { describe, expect, it, vi } from "vitest";

const getHookByToken = vi.fn(async (_token: string) => ({
  token: "t",
  runId: "wrun_1",
  metadata: Promise.resolve<unknown>({}),
}));

// SAFETY: structural stand-ins for the members the module imports.
vi.mock(
  import("workflow/api"),
  () => ({ start: vi.fn(), getRun: vi.fn(), getHookByToken }) as never,
);

vi.mock(
  import("workflow/runtime"),
  () => ({ getWorld: async () => ({}) }) as never,
);

const { authorizeHook, HookForbiddenError, hookMetadata, protectWebHandler } =
  await import("../../src/workflow-sdk/authorize.ts");

const user = { actor: { id: "u1", kind: "user" as const }, tenant: "t1" };

describe("hookMetadata", () => {
  it("carries the context's attributes and the permission", () => {
    expect(hookMetadata(user, "invoice.approve")).toEqual({
      "bsb.tenant": "t1",
      "bsb.actor": "u1",
      "bsb.permission": "invoice.approve",
    });
    expect(hookMetadata({})).toEqual({});
  });
});

describe("authorizeHook", () => {
  it("lets the actor resume their own hook", async () => {
    getHookByToken.mockResolvedValueOnce({
      token: "t",
      runId: "wrun_1",
      metadata: Promise.resolve(hookMetadata(user)),
    });

    expect((await authorizeHook("t", user)).runId).toBe("wrun_1");
  });

  it("lets a member with the permission resume it, and refuses others", async () => {
    const metadata = hookMetadata(
      { actor: { id: "owner", kind: "user" }, tenant: "t1" },
      "invoice.approve",
    );

    const hook = () => ({
      token: "t",
      runId: "wrun_1",
      metadata: Promise.resolve<unknown>(metadata),
    });

    const can = vi.fn(
      async (tenant: string, permission: string) =>
        tenant === "t1" && permission === "invoice.approve",
    );

    getHookByToken.mockResolvedValueOnce(hook());

    await expect(authorizeHook("t", user, { can })).resolves.toBeDefined();
    expect(can).toHaveBeenCalledWith("t1", "invoice.approve");

    getHookByToken.mockResolvedValueOnce(hook());

    await expect(authorizeHook("t", user)).rejects.toBeInstanceOf(
      HookForbiddenError,
    );

    getHookByToken.mockResolvedValueOnce(hook());

    await expect(authorizeHook("t", {}, { can })).rejects.toThrow(
      "may not resume",
    );

    getHookByToken.mockResolvedValueOnce({
      token: "t",
      runId: "wrun_1",
      metadata: Promise.resolve<unknown>("not an object"),
    });

    const error = await authorizeHook("t", user, { can }).catch(
      (cause: unknown) => cause,
    );

    expect(error).toMatchObject({ status: 403, name: "HookForbiddenError" });
  });
});

describe("protectWebHandler", () => {
  it("answers 401 without a session and 403 without the permission", async () => {
    const handler = vi.fn(async () => new Response("ok"));
    const answers: (boolean | undefined)[] = [undefined, false, true];

    const protectedHandler = protectWebHandler(handler, "workflows.read", {
      can: (_request, permission) => {
        expect(permission).toBe("workflows.read");

        return answers.shift();
      },
    });

    const request = new Request("https://app.test/_workflow");
    const unauthorized = await protectedHandler(request);

    expect(unauthorized.status).toBe(401);
    expect(unauthorized.headers.get("content-type")).toBe(
      "application/problem+json",
    );
    expect(await unauthorized.json()).toMatchObject({ title: "Unauthorized" });
    expect((await protectedHandler(request)).status).toBe(403);
    expect(await (await protectedHandler(request)).text()).toBe("ok");
    expect(handler).toHaveBeenCalledOnce();
  });
});
