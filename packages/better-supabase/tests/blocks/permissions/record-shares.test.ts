import { describe, expect, it } from "vitest";

import { createPermissions } from "../../../src/blocks/permissions/index.ts";

const AT = "2026-10-22T10:00:00Z";
const LATER = "2026-11-22T10:00:00Z";

const SHARE = {
  id: "s1",
  organizationId: "org-1",
  subjectType: "task",
  subjectId: "t1",
  userId: "u2",
  level: "write",
  grantedBy: "u1",
  expiresAt: LATER,
  createdAt: AT,
};

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

describe("record shares on createPermissions", () => {
  it("shares a record with a member and maps the share", async () => {
    const fake = fakeTransport({ share_record: SHARE });

    const permissions = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    const share = await permissions
      .shareRecord({
        record: { type: "task", id: "t1" },
        userId: "u2",
        level: "write",
        expiresAt: Temporal.Instant.from(LATER),
      })
      .orThrow();

    expect(share).toMatchObject({
      id: "s1",
      record: { type: "task", id: "t1" },
      userId: "u2",
      level: "write",
      grantedBy: "u1",
    });
    expect(share.expiresAt?.toString()).toBe("2026-11-22T10:00:00Z");
    expect(fake.calls[0]).toEqual([
      "share_record",
      {
        tenant: "org-1",
        subject_type: "task",
        subject_id: "t1",
        grantee: "u2",
        level: "write",
        expires_at: "2026-11-22T10:00:00Z",
      },
    ]);
  });

  it("defaults the level to read and leaves the expiry open", async () => {
    const fake = fakeTransport({
      share_record: {
        ...SHARE,
        level: "read",
        expiresAt: null,
        grantedBy: null,
      },
    });

    const permissions = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    const share = await permissions
      .shareRecord({ record: { type: "task", id: "t1" }, userId: "u2" })
      .orThrow();

    expect(share.level).toBe("read");
    expect(share.expiresAt).toBeUndefined();
    expect(share.grantedBy).toBeUndefined();
    expect(fake.calls[0]?.[1]).toMatchObject({
      level: "read",
      expires_at: undefined,
    });
  });

  it("lists, revokes and lists the caller's own", async () => {
    const fake = fakeTransport({
      list_record_shares: [SHARE],
      revoke_record_share: true,
      list_shared_with_me: [SHARE],
    });

    const permissions = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect(
      await permissions.recordShares({ type: "task", id: "t1" }).orThrow(),
    ).toHaveLength(1);
    expect(await permissions.revokeRecordShare("s1").orThrow()).toBe(true);
    expect(
      await permissions.sharedWithMe({ type: "task" }).orThrow(),
    ).toHaveLength(1);
    expect(fake.calls.map(([fn]) => fn)).toEqual([
      "list_record_shares",
      "revoke_record_share",
      "list_shared_with_me",
    ]);
  });

  it("refuses a share level the module does not know", async () => {
    const fake = fakeTransport({ share_record: { ...SHARE, level: "admin" } });

    const permissions = createPermissions({
      transport: fake.transport,
      tenant: "org-1",
    });

    await expect(
      permissions
        .shareRecord({ record: { type: "task", id: "t1" }, userId: "u2" })
        .orThrow(),
    ).rejects.toThrow("share level");
  });
});
