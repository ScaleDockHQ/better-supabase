import { describe, expect, it } from "vitest";

import { createShareLinks } from "../../../src/blocks/share-links/index.ts";

const FILE = { type: "files", id: "f1" };

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, unknown][] = [];

  return {
    calls,
    call(schema: string, fn: string, args?: unknown) {
      expect(schema).toBe("app");

      calls.push([fn, args]);

      return Promise.resolve(results[fn]);
    },
  };
}

describe("createShareLinks", () => {
  it("creates a share link, records a view and stores user state", async () => {
    const transport = fakeTransport({
      create_share_link: { id: "s1", token: "once" },
      revoke_share_link: true,
      resolve_share_link: {
        id: "s1",
        organizationId: "org",
        subjectType: "files",
        subjectId: "f1",
        role: "edit",
        versionId: "v1",
        expiresAt: "2026-11-01T00:00:00Z",
      },
      record_view: true,
      list_share_links: [],
      set_user_state: true,
    });

    const links = createShareLinks({ transport, schema: "app", tenant: "org" });

    expect(
      (await links.create({ subject: FILE, options: "edit" }).orThrow()).token,
    ).toBe("once");
    expect(await links.revoke("s1").orThrow()).toBe(true);

    const resolved = await links.resolve({ token: "once" }).orThrow();

    expect(resolved).toMatchObject({
      id: "s1",
      organizationId: "org",
      subject: FILE,
      role: "edit",
      versionId: "v1",
    });
    expect(resolved?.expiresAt?.toString()).toBe("2026-11-01T00:00:00Z");
    expect(
      (
        await links
          .create({ subject: FILE, options: { versionId: "v1" } })
          .orThrow()
      ).id,
    ).toBe("s1");
    expect(
      await links
        .recordView({ subject: FILE, viewerKind: "user", viewer: "u1" })
        .orThrow(),
    ).toBe(true);
    expect(await links.list({ subject: FILE }).orThrow()).toEqual([]);
    expect(
      await links.setState({ subject: FILE, starred: true }).orThrow(),
    ).toBe(true);
    expect(transport.calls).toContainEqual([
      "record_view",
      {
        tenant: "org",
        subject_type: "files",
        subject_id: "f1",
        viewer_kind: "user",
        viewer: "u1",
      },
    ]);
    expect(transport.calls).toContainEqual([
      "set_user_state",
      { subject_type: "files", subject_id: "f1", starred: true },
    ]);
  });

  it("sends a share link's expiry", async () => {
    const transport = fakeTransport({
      create_share_link: { id: "s1", token: "once" },
    });

    const links = createShareLinks({
      transport,
      schema: "app",
      tenant: () => "org",
    });

    await links
      .create({
        subject: FILE,
        options: { expiresAt: Temporal.Instant.from("2026-11-01T00:00:00Z") },
      })
      .orThrow();
    await links.create({ subject: FILE }).orThrow();

    expect(transport.calls.map(([, args]) => args)).toEqual([
      expect.objectContaining({
        tenant: "org",
        subject_type: "files",
        subject_id: "f1",
        expires_at: "2026-11-01T00:00:00Z",
      }),
      expect.objectContaining({ expires_at: null, role: "view" }),
    ]);
  });

  it("fails without a tenant", async () => {
    const transport = fakeTransport({ list_share_links: [] });
    const links = createShareLinks({ transport, schema: "app" });

    for (const result of [
      await links.create({ subject: FILE }),
      await links.recordView({ subject: FILE, viewerKind: "user" }),
    ]) {
      expect(result.error).toMatchObject({
        kind: "invalid_request",
        hint: "TENANT_REQUIRED",
      });
    }

    expect(transport.calls).toEqual([]);
    expect(await links.list({ subject: FILE }).orThrow()).toEqual([]);
  });

  it("creates a link for a caller-made hash, finds it and lists full rows", async () => {
    const fake = fakeTransport({
      create_share_link: { id: "l1", token: null },
      find_share_link: {
        id: "l1",
        organizationId: "org-1",
        subjectType: "thread",
        subjectId: "t1",
        role: "view",
        createdBy: "u1",
      },
      list_share_links: [
        {
          id: "l1",
          role: "view",
          expiresAt: null,
          revokedAt: null,
          organizationId: "org-1",
          subjectType: "thread",
          subjectId: "t1",
          createdBy: "u1",
          createdAt: "2026-01-01T00:00:00Z",
        },
      ],
    });

    const links = createShareLinks({
      transport: fake,
      schema: "app",
      tenant: "org-1",
    });

    const thread = { type: "thread", id: "t1" };

    expect(
      await links
        .createHashed({ subject: thread, tokenHash: "a".repeat(64) })
        .orThrow(),
    ).toEqual({ id: "l1", fields: {} });
    expect(await links.find("a".repeat(64)).orThrow()).toEqual({
      id: "l1",
      organizationId: "org-1",
      subject: thread,
      role: "view",
      downloadAllowed: true,
      passwordRequired: false,
      createdBy: "u1",
    });

    const [row] = await links
      .list({ subject: thread, includeRevoked: false })
      .orThrow();

    expect(row?.subject).toEqual(thread);
    expect(row?.createdBy).toBe("u1");
    expect(row?.createdAt?.toString()).toBe("2026-01-01T00:00:00Z");
    expect(
      fake.calls.map(([fn, args]) => {
        const record = args as Record<string, unknown>;

        return [fn, record["token_hash"] ?? record["include_revoked"]];
      }),
    ).toEqual([
      ["create_share_link", "a".repeat(64)],
      ["find_share_link", "a".repeat(64)],
      ["list_share_links", false],
    ]);
  });

  it("sends a password and the download flag, and reads them back", async () => {
    const transport = fakeTransport({
      create_share_link: { id: "s1", token: "once" },
      resolve_share_link: {
        id: "s1",
        organizationId: "org",
        subjectType: "files",
        subjectId: "f1",
        role: "view",
        downloadAllowed: false,
        passwordRequired: true,
      },
      list_share_links: [
        {
          id: "s1",
          role: "view",
          expiresAt: null,
          revokedAt: null,
          downloadAllowed: false,
          passwordRequired: true,
        },
      ],
    });

    const links = createShareLinks({ transport, schema: "app", tenant: "org" });

    await links
      .create({
        subject: FILE,
        options: { password: "correct horse", downloadAllowed: false },
      })
      .orThrow();
    await links.create({ subject: FILE }).orThrow();

    expect(
      await links
        .resolve({ token: "once", password: "correct horse" })
        .orThrow(),
    ).toMatchObject({ downloadAllowed: false, passwordRequired: true });

    await links.resolve({ token: "once" }).orThrow();

    expect(await links.list({ subject: FILE }).orThrow()).toMatchObject([
      { downloadAllowed: false, passwordRequired: true },
    ]);
    expect(transport.calls.map(([, args]) => args)).toEqual([
      expect.objectContaining({
        password: "correct horse",
        download_allowed: false,
      }),
      expect.objectContaining({ password: null, download_allowed: true }),
      { token: "once", password: "correct horse" },
      { token: "once" },
      expect.anything(),
    ]);
  });

  it("fails a locked link with SHARE_LINK_PASSWORD_REQUIRED", async () => {
    const transport = fakeTransport({
      resolve_share_link: { passwordRequired: true },
    });

    const links = createShareLinks({ transport, schema: "app", tenant: "org" });

    expect((await links.resolve({ token: "once" })).error).toMatchObject({
      kind: "unauthorized",
      code: "28P01",
      hint: "SHARE_LINK_PASSWORD_REQUIRED",
      details: '{"required":true}',
    });
  });
});
