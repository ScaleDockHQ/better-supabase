import { describe, expect, it } from "vitest";

import { createPermissions } from "../../../src/blocks/permissions/index.ts";

function fakeTransport(result: unknown) {
  const calls: [string, string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([schema, fn, { ...args }]);

        return Promise.resolve(result);
      },
    },
  };
}

describe("createPermissions", () => {
  it("calls my_permissions in the block's tenant with the unique keys", async () => {
    const fake = fakeTransport(["customers.read"]);

    const access = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    const set = await access
      .permissions({
        keys: ["customers.read", "customers.write", "customers.read"],
      })
      .orThrow();

    expect(set).toEqual({ tenant: "org-1", keys: ["customers.read"] });
    expect(fake.calls).toEqual([
      [
        "better_supabase",
        "my_permissions",
        { tenant: "org-1", keys: ["customers.read", "customers.write"] },
      ],
    ]);
  });

  it("lists every key without a list, and skips the call for an empty one", async () => {
    const fake = fakeTransport(["*"]);

    const access = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect(await access.permissions().orThrow()).toEqual({
      tenant: "org-1",
      keys: ["*"],
    });
    expect(await access.permissions({ keys: [] }).orThrow()).toEqual({
      tenant: "org-1",
      keys: [],
    });
    expect(fake.calls.map(([, , args]) => args)).toEqual([
      { tenant: "org-1", keys: null },
    ]);
  });

  it("answers can and flags, and takes a tenant per call", async () => {
    const fake = fakeTransport(["invoices.write"]);
    const access = createPermissions({ transport: fake.transport });

    expect(
      await access.can({ key: "invoices.write", tenant: "org-2" }).orThrow(),
    ).toBe(true);
    expect(
      await access
        .flags({
          flags: { edit: "invoices.write", void: "invoices.void" },
          tenant: "org-2",
        })
        .orThrow(),
    ).toEqual({ canEdit: true, canVoid: false });
  });

  it("fails with TENANT_REQUIRED without a tenant", async () => {
    const fake = fakeTransport([]);

    const result = await createPermissions({ transport: fake.transport }).can({
      key: "x",
    });

    expect(result.ok).toBe(false);
    expect(result.ok ? undefined : result.error.hint).toBe("TENANT_REQUIRED");
    expect(fake.calls).toEqual([]);
  });

  it("lists catalog roles with their keys in the tenant", async () => {
    const fake = fakeTransport([
      {
        id: "r-1",
        key: "admin",
        members: 2,
        default_permissions: ["members.read", "roles.manage"],
        permissions: ["members.read"],
        overrides: [{ permission: "roles.manage", granted: false }],
      },
    ]);

    const access = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    await expect(access.roles().orThrow()).resolves.toEqual([
      {
        id: "r-1",
        key: "admin",
        members: 2,
        defaultPermissions: ["members.read", "roles.manage"],
        permissions: ["members.read"],
        overrides: [{ permission: "roles.manage", granted: false }],
      },
    ]);
    expect(fake.calls).toEqual([
      ["better_supabase", "list_roles", { tenant: "org-1" }],
    ]);
  });

  it("sets and clears an override in the call's tenant", async () => {
    const fake = fakeTransport({
      id: "r-1",
      key: "member",
      members: 1,
      default_permissions: [],
      permissions: ["teams.manage"],
      overrides: [{ permission: "teams.manage", granted: true }],
    });

    const access = createPermissions({ transport: fake.transport });

    const role = await access
      .setOverride({
        role: "member",
        permission: "teams.manage",
        granted: true,
        tenant: "org-2",
      })
      .orThrow();

    expect(role.permissions).toEqual(["teams.manage"]);

    await access
      .setOverride({
        role: "member",
        permission: "teams.manage",
        granted: null,
        tenant: "org-2",
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "better_supabase",
        "set_permission_override",
        {
          tenant: "org-2",
          role: "member",
          permission: "teams.manage",
          granted: true,
        },
      ],
      [
        "better_supabase",
        "set_permission_override",
        {
          tenant: "org-2",
          role: "member",
          permission: "teams.manage",
          granted: null,
        },
      ],
    ]);
  });

  it("explains a member's verdict in the call's tenant", async () => {
    const fake = fakeTransport({
      permission: "tasks.write",
      userId: "u-2",
      organizationId: "org-1",
      allowed: true,
      reason: "granted_by_override",
      roles: ["admin"],
      matchedBy: ["tasks.*"],
      override: true,
    });

    const access = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    await expect(
      access.explain({ userId: "u-2", key: "tasks.write" }).orThrow(),
    ).resolves.toEqual({
      permission: "tasks.write",
      userId: "u-2",
      organizationId: "org-1",
      allowed: true,
      reason: "granted_by_override",
      roles: ["admin"],
      matchedBy: ["tasks.*"],
      override: true,
    });
    expect(fake.calls).toEqual([
      [
        "better_supabase",
        "explain_permission",
        { tenant: "org-1", member: "u-2", permission: "tasks.write" },
      ],
    ]);
  });

  it("reads a missing override as null and refuses an unknown reason", async () => {
    const row = {
      permission: "tasks.write",
      userId: "u-2",
      organizationId: "org-1",
      allowed: false,
      reason: "role_lacks_key",
      roles: [],
      matchedBy: [],
    };

    const denied = await createPermissions({
      transport: fakeTransport(row).transport,
    })
      .explain({ userId: "u-2", key: "tasks.write", tenant: "org-2" })
      .orThrow();

    expect(denied).toMatchObject({ allowed: false, override: null });

    const unknown = await createPermissions({
      transport: fakeTransport({ ...row, reason: "vibes" }).transport,
      tenant: "org-1",
    }).explain({ userId: "u-2", key: "tasks.write" });

    expect(unknown.ok).toBe(false);
  });
});
