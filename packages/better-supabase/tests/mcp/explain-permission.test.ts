import { describe, expect, it, vi } from "vitest";

import type { Permissions } from "../../src/blocks/permissions/permissions.ts";

import { AsyncResult } from "../../src/core/result.ts";
import { explainPermissionTool } from "../../src/mcp/explain-permission.ts";

const explanation = { allowed: true, roles: ["owner"], reason: "role" };

function tool(name?: string) {
  const explain = vi.fn(() => AsyncResult.ok(explanation));

  // SAFETY: the tool calls only `explain`.
  const permissions = { explain } as unknown as Permissions;

  return {
    explain,
    tool: explainPermissionTool({
      permissions,
      ...(name === undefined ? {} : { name }),
    }),
  };
}

// SAFETY: the tool reads only `ctx.auth`.
const ctxOf = (auth: unknown) => ({ auth }) as never;

const user = ctxOf({ kind: "user", user: { id: "u1" } });

describe("explainPermissionTool", () => {
  it("is a read-only tool named explain_permission by default", () => {
    expect(tool().tool.info).toMatchObject({
      name: "explain_permission",
      annotations: { readOnlyHint: true, idempotentHint: true },
    });
    expect(tool("why").tool.info.name).toBe("why");
  });

  it("explains the caller without a userId", async () => {
    const { explain, tool: t } = tool();

    await expect(t.run({ key: "tasks.write" } as never, user)).resolves.toBe(
      explanation,
    );
    expect(explain).toHaveBeenCalledWith({ userId: "u1", key: "tasks.write" });
  });

  it("explains the given member", async () => {
    const { explain, tool: t } = tool();

    await t.run({ key: "tasks.write", userId: "u2" } as never, user);
    expect(explain).toHaveBeenCalledWith({ userId: "u2", key: "tasks.write" });
  });

  it("needs a key, and a userId when the caller is not a user", () => {
    const { explain, tool: t } = tool();

    expect(() => t.run({ key: "" } as never, user)).toThrow(/needs a key/);
    expect(() => t.run(null as never, user)).toThrow(/needs a key/);
    expect(() =>
      t.run({ key: "tasks.write" } as never, ctxOf({ kind: "anonymous" })),
    ).toThrow(/needs a userId/);
    expect(explain).not.toHaveBeenCalled();
  });

  it("asks an explain function when one is given", async () => {
    const explain = vi.fn((userId: string, key: string) =>
      Promise.resolve({ allowed: false, userId, key, reason: "no grant" }),
    );

    const t = explainPermissionTool({ explain });

    await expect(t.run({ key: "tasks.write" } as never, user)).resolves.toEqual(
      { allowed: false, userId: "u1", key: "tasks.write", reason: "no grant" },
    );
    expect(explain).toHaveBeenCalledWith("u1", "tasks.write");

    await t.run({ key: "tasks.read", userId: "u2" } as never, user);
    expect(explain).toHaveBeenLastCalledWith("u2", "tasks.read");
  });

  it("prefers the explain function over the permissions client", async () => {
    const { explain: fromBlock } = tool();
    const explain = vi.fn(() => AsyncResult.ok({ allowed: true }));

    // SAFETY: the tool calls only `explain`.
    const permissions = { explain: fromBlock } as unknown as Permissions;
    const t = explainPermissionTool({ permissions, explain });

    await t.run({ key: "tasks.write" } as never, user);
    expect(explain).toHaveBeenCalledOnce();
    expect(fromBlock).not.toHaveBeenCalled();
  });

  it("checks the arguments before it asks the explain function", () => {
    const explain = vi.fn();
    const t = explainPermissionTool({ explain });

    expect(() =>
      t.run({ key: "tasks.write" } as never, ctxOf({ kind: "anonymous" })),
    ).toThrow(/needs a userId/);
    expect(explain).not.toHaveBeenCalled();
  });
});
