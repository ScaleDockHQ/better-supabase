import { describe, expect, it } from "vitest";

import type { DriveNode } from "../../../src/blocks/drive/index.ts";

import { createAttachments } from "../../../src/blocks/attachments/attachments.ts";
import {
  createDrive,
  createDrivePreviews,
  driveSubject,
  vercelBlobStore,
} from "../../../src/blocks/drive/index.ts";
import { DbException, dbError } from "../../../src/core/errors.ts";
import { fakeBlobModule } from "../../fixtures/file-stores.ts";

function transport(results: Record<string, (args: unknown) => unknown>) {
  const calls: [string, string, unknown][] = [];

  return {
    calls,
    call(schema: string, fn: string, args: unknown) {
      calls.push([schema, fn, args]);
      const result = results[fn];

      if (!result) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(result(args));
    },
  };
}

const FOLDER = {
  id: "f1",
  organizationId: "o",
  parentId: null,
  kind: "folder",
  name: "Projects",
  rank: "a0",
  createdBy: "u1",
  createdAt: "2026-10-01T00:00:00Z",
  updatedAt: "2026-10-01T00:00:00Z",
  deletedAt: null,
  role: "owner",
};

const FILE = {
  ...FOLDER,
  id: "n1",
  parentId: "f1",
  kind: "file",
  name: "plan.pdf",
  rank: null,
  createdBy: null,
  updatedAt: null,
  role: undefined,
  attachmentId: "a1",
  file: {
    mimeType: "application/pdf",
    size: 10,
    status: "clean",
    uploadedAt: "2026-10-01T00:00:01Z",
  },
  fields: { drive_id: "d1" },
};

const ATTACHMENT = {
  id: "a2",
  organization_id: "o",
  subject_type: "drive_node",
  subject_id: "n1",
  bucket: "attachments",
  object_path: "o/attachments/a2",
  name: "plan.pdf",
  mime_type: "application/pdf",
  size: 12,
  status: "pending",
  scan_detail: null,
  metadata: {},
  uploaded_by: "u1",
  created_at: "2026-10-02T00:00:00Z",
  uploaded_at: null,
  scanned_at: null,
};

const GRANT = {
  id: "g1",
  nodeId: "f1",
  principalType: "team",
  principalId: "t1",
  role: "editor",
  expiresAt: "2026-11-01T00:00:00Z",
  inherited: true,
};

interface Bucket {
  readonly name: string;
  readonly removed: string[][];
}

function storage(fail?: "url" | "remove") {
  const buckets: Bucket[] = [];

  return {
    buckets,
    from(name: string) {
      const bucket: Bucket = { name, removed: [] };
      buckets.push(bucket);

      return {
        createSignedUploadUrl: (path: string) =>
          Promise.resolve(
            fail === "url"
              ? { data: null, error: { message: "denied", statusCode: "403" } }
              : {
                  data: { signedUrl: `https://up/${path}`, token: "tok" },
                  error: null,
                },
          ),
        createSignedUrl: (path: string) =>
          Promise.resolve({
            data: { signedUrl: `https://down/${path}` },
            error: null,
          }),
        download: () => Promise.resolve({ data: new Blob(["x"]), error: null }),
        remove: (paths: string[]) => {
          bucket.removed.push(paths);

          return Promise.resolve(
            fail === "remove"
              ? { data: null, error: { message: "gone", statusCode: "500" } }
              : { data: paths, error: null },
          );
        },
      };
    },
  };
}

describe("drive client", () => {
  it("creates, lists, moves, renames and shares nodes", async () => {
    const fake = transport({
      drive_create_folder: () => FOLDER,
      drive_get: () => FILE,
      drive_list: () => [FOLDER, FILE],
      drive_shared: () => [FILE],
      drive_path: () => [{ id: "f1", name: "Projects", kind: "folder" }],
      drive_rename: () => ({ ...FILE, name: "plan (2).pdf" }),
      drive_move: () => ({ ...FILE, parentId: null }),
      drive_delete: () => true,
      drive_share: () => ({ ...GRANT, inherited: false, expiresAt: null }),
      drive_unshare: () => true,
      drive_grants: () => [GRANT],
    });

    const drive = createDrive({ transport: fake, schema: "app" });

    const folder = await drive
      .createFolder({
        organizationId: "o",
        folder: { name: "Projects", conflict: "rename" },
      })
      .orThrow();

    expect(folder).toMatchObject({
      id: "f1",
      parentId: null,
      kind: "folder",
      rank: "a0",
      role: "owner",
      attachmentId: undefined,
      file: undefined,
      fields: {},
    });

    const file = await drive.get("n1").orThrow();

    expect(file.file?.mimeType).toBe("application/pdf");
    expect(file.file?.uploadedAt?.toString()).toBe("2026-10-01T00:00:01Z");
    expect(file.fields).toEqual({ drive_id: "d1" });
    expect(file.createdBy).toBeUndefined();
    expect(
      await drive
        .list({
          organizationId: "o",
          options: { parentId: "f1", pageSize: 5, after: "n0" },
        })
        .orThrow(),
    ).toHaveLength(2);
    expect(await drive.shared({ organizationId: "o" }).orThrow()).toHaveLength(
      1,
    );
    expect(await drive.path("n1").orThrow()).toEqual([
      { id: "f1", name: "Projects", kind: "folder" },
    ]);
    expect(
      (await drive.rename({ id: "n1", name: "plan.pdf" }).orThrow()).name,
    ).toBe("plan (2).pdf");
    expect(
      (
        await drive
          .move({
            id: "n1",
            parentId: null,
            options: { rank: "a1", conflict: "fail" },
          })
          .orThrow()
      ).parentId,
    ).toBeNull();
    expect(await drive.delete("n1").orThrow()).toBe(true);

    const shared = await drive
      .share({
        id: "f1",
        principal: { type: "team", id: "t1" },
        role: "editor",
        expiresAt: Temporal.Instant.from("2026-11-01T00:00:00Z"),
      })
      .orThrow();

    expect(shared).toMatchObject({
      principal: { type: "team", id: "t1" },
      inherited: false,
      expiresAt: undefined,
    });
    expect(
      await drive
        .unshare({ id: "f1", principal: { type: "team", id: "t1" } })
        .orThrow(),
    ).toBe(true);

    const [grant] = await drive.grants("n1").orThrow();

    expect(grant?.inherited).toBe(true);
    expect(grant?.expiresAt?.toString()).toBe("2026-11-01T00:00:00Z");

    expect(fake.calls.map(([schema]) => schema)).toEqual(
      fake.calls.map(() => "app"),
    );
    expect(fake.calls.find(([, fn]) => fn === "drive_list")?.[2]).toEqual({
      tenant: "o",
      parent: "f1",
      page_size: 5,
      after: "n0",
      drive: null,
    });
    expect(fake.calls.find(([, fn]) => fn === "drive_move")?.[2]).toEqual({
      node: "n1",
      parent: null,
      rank: "a1",
      conflict: "fail",
      drive: null,
    });
    expect(fake.calls.find(([, fn]) => fn === "drive_share")?.[2]).toEqual({
      node: "f1",
      principal_type: "team",
      principal_id: "t1",
      role: "editor",
      expires_at: "2026-11-01T00:00:00Z",
    });
  });

  it("uploads, commits and downloads files through storage", async () => {
    const fake = transport({
      drive_create_file: () => ({ node: FILE, attachment: ATTACHMENT }),
      drive_upload_revision: () => ({ node: FILE, attachment: ATTACHMENT }),
      drive_commit: () => ({ ...FILE, attachmentId: "a2" }),
      drive_get: () => FILE,
      get_attachment: () => ({ ...ATTACHMENT, id: "a1", status: "clean" }),
    });

    const files = storage();

    const drive = createDrive({
      transport: fake,
      storage: files,
      attachments: createAttachments({ transport: fake, storage: files }),
    });

    const upload = await drive
      .upload({
        organizationId: "o",
        file: {
          parentId: "f1",
          name: "plan.pdf",
          mimeType: "application/pdf",
          size: 12,
        },
      })
      .orThrow();

    expect(upload.signedUrl).toBe("https://up/o/attachments/a2");
    expect(upload.token).toBe("tok");
    expect(upload.attachment.path).toBe("o/attachments/a2");

    const revision = await drive
      .uploadRevision({
        id: "n1",
        file: { mimeType: "application/pdf", size: 12 },
      })
      .orThrow();

    expect(revision.node.id).toBe("n1");
    expect(
      (await drive.commit({ id: "n1", attachmentId: "a2" }).orThrow())
        .attachmentId,
    ).toBe("a2");

    const download = await drive
      .download({ id: "n1", options: { as: "plan.pdf" } })
      .orThrow();

    expect(download.signedUrl).toBe("https://down/o/attachments/a2");
    expect(fake.calls[0]?.[0]).toBe("better_supabase");
  });

  it("claims a signed upload before it commits it", async () => {
    const claimed: string[] = [];

    const claiming = (
      attachment: Record<string, unknown> | null,
      error: Record<string, unknown> | null = null,
    ) => {
      const fake = transport({
        drive_commit: () => ({ ...FILE, attachmentId: "a2" }),
        get_attachment: () => attachment,
      });

      const files = storage();

      const drive = createDrive({
        transport: fake,
        storage: {
          from: (name: string) => files.from(name),
          claimSignedUpload: (bucket: string, path: string) => {
            claimed.push(`${bucket}/${path}`);

            return Promise.resolve(
              error ? { data: null, error } : { data: { path }, error: null },
            );
          },
        },
      });

      return { drive, calls: fake.calls };
    };

    const fresh = claiming(ATTACHMENT);

    expect(
      (await fresh.drive.commit({ id: "n1", attachmentId: "a2" }).orThrow())
        .attachmentId,
    ).toBe("a2");
    expect(claimed).toEqual(["attachments/o/attachments/a2"]);
    expect(fresh.calls.map(([, fn]) => fn)).toEqual([
      "get_attachment",
      "drive_commit",
    ]);

    await claiming({
      ...ATTACHMENT,
      uploaded_at: "2026-10-02T00:00:01Z",
    }).drive.commit({ id: "n1", attachmentId: "a2" });
    await claiming(null).drive.commit({ id: "n1", attachmentId: "a2" });

    expect(claimed).toHaveLength(1);

    const refused = claiming(ATTACHMENT, {
      name: "StorageApiError",
      message: "The object belongs to another user",
      status: 403,
      statusCode: "403",
      code: "AccessDenied",
    });

    expect(
      await refused.drive.commit({ id: "n1", attachmentId: "a2" }),
    ).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "DRIVE_FORBIDDEN" },
    });
    expect(refused.calls.map(([, fn]) => fn)).toEqual(["get_attachment"]);
  });

  it("refuses file calls without storage and a download of a folder", async () => {
    const fake = transport({ drive_get: () => FOLDER });
    const drive = createDrive({ transport: fake });

    const upload = await drive.upload({
      organizationId: "o",
      file: { name: "a.txt", mimeType: "text/plain", size: 1 },
    });

    expect(!upload.ok && upload.error.hint).toBe("DRIVE_STORAGE_CLIENT");
    expect(fake.calls).toEqual([]);

    const download = await drive.download({ id: "f1" });

    expect(!download.ok && download.error.hint).toBe(
      "DRIVE_ATTACHMENTS_CLIENT",
    );

    const files = storage();

    const withStorage = createDrive({
      transport: fake,
      storage: files,
      attachments: createAttachments({
        transport: fake,
        storage: files,
        schema: "files",
        requireScan: false,
        downloadTtl: 60,
      }),
      mappers: [],
    });

    const folder = await withStorage.download({ id: "f1" });

    expect(!folder.ok && folder.error.hint).toBe("DRIVE_NOT_A_FILE");
  });

  it("returns the storage error when the upload URL is refused", async () => {
    const fake = transport({
      drive_create_file: () => ({ node: FILE, attachment: ATTACHMENT }),
    });

    const drive = createDrive({ transport: fake, storage: storage("url") });

    const upload = await drive.upload({
      organizationId: "o",
      file: { name: "plan.pdf", mimeType: "application/pdf", size: 12 },
    });

    expect(upload.ok).toBe(false);
  });

  it("keeps revisions, a bin, stars, recent items and links", async () => {
    const fake = transport({
      drive_revisions: () => [
        {
          id: "v2",
          number: 2,
          label: null,
          source: "manual",
          attachmentId: "a2",
          name: "plan.pdf",
          mimeType: "application/pdf",
          size: "12",
          current: true,
          createdBy: "u1",
          createdAt: "2026-10-02T00:00:00Z",
        },
      ],
      drive_restore_revision: () => FILE,
      drive_trash: () => ({ id: "t1", batchId: "b1", count: 2 }),
      drive_restore: () => ({
        id: "t1",
        batchId: "b1",
        count: 2,
        node: FOLDER,
      }),
      drive_bin: () => [
        {
          id: "t1",
          batchId: "b1",
          count: 2,
          trashedBy: "u1",
          trashedAt: "2026-10-03T00:00:00Z",
          purgeAfter: null,
          node: { ...FOLDER, deletedAt: "2026-10-03T00:00:00Z" },
        },
      ],
      drive_purge: () => 2,
      drive_star: (args) => (args as { starred: boolean }).starred,
      drive_open: () => FILE,
      drive_marked: (args) => [
        {
          ...FILE,
          starredAt: (args as { recent: boolean }).recent
            ? null
            : "2026-10-04T00:00:00Z",
          openedAt: "2026-10-05T00:00:00Z",
        },
      ],
      drive_link: (args) => ({
        link: { id: "l1", role: "viewer", nodeId: "f1", expiresAt: null },
        node: (args as { node: string | null }).node === null ? FOLDER : FILE,
        children:
          (args as { node: string | null }).node === null ? [FILE] : null,
        object:
          (args as { node: string | null }).node === null
            ? null
            : {
                bucket: "attachments",
                path: "o/attachments/a1",
                mimeType: "application/pdf",
                status: "clean",
              },
      }),
    });

    const drive = createDrive({ transport: fake });
    const [revision] = await drive.revisions("n1").orThrow();

    expect(revision).toMatchObject({ number: 2, size: 12, current: true });
    expect(revision?.label).toBeUndefined();
    expect(
      (await drive.restoreRevision({ id: "n1", revisionId: "v1" }).orThrow())
        .id,
    ).toBe("n1");
    expect(await drive.trash("f1").orThrow()).toEqual({
      id: "t1",
      batchId: "b1",
      count: 2,
    });
    expect(
      (await drive.restore({ binId: "t1", conflict: "rename" }).orThrow()).node
        .id,
    ).toBe("f1");

    const [entry] = await drive
      .bin({
        organizationId: "o",
        options: {
          pageSize: 10,
          before: Temporal.Instant.from("2026-10-04T00:00:00Z"),
        },
      })
      .orThrow();

    expect(entry?.node.deletedAt?.toString()).toBe("2026-10-03T00:00:00Z");
    expect(entry?.purgeAfter).toBeUndefined();
    expect(await drive.purge("t1").orThrow()).toBe(2);
    expect(await drive.star({ id: "n1" }).orThrow()).toBe(true);
    expect(await drive.star({ id: "n1", starred: false }).orThrow()).toBe(
      false,
    );
    expect((await drive.open("n1").orThrow()).id).toBe("n1");

    const [starred] = await drive.starred({ organizationId: "o" }).orThrow();

    expect(starred?.starredAt?.toString()).toBe("2026-10-04T00:00:00Z");

    const [recent] = await drive
      .recent({ organizationId: "o", pageSize: 3 })
      .orThrow();

    expect(recent?.starredAt).toBeUndefined();
    expect(recent?.openedAt?.toString()).toBe("2026-10-05T00:00:00Z");

    const folder = await drive.link({ token: "token" }).orThrow();

    expect(folder.children?.map((node: DriveNode) => node.id)).toEqual(["n1"]);
    expect(folder.object).toBeUndefined();

    const file = await drive.link({ token: "token", nodeId: "n1" }).orThrow();

    expect(file.children).toBeUndefined();
    expect(file.object?.path).toBe("o/attachments/a1");
  });

  it("prunes and removes the objects per bucket", async () => {
    const objects = [
      { bucket: "attachments", path: "o/1" },
      { bucket: "attachments", path: "o/2" },
      { bucket: "archive", path: "o/3" },
    ];

    const fake = transport({ drive_prune: () => objects });
    const files = storage();

    const drive = createDrive({
      transport: fake,
      storage: files,
      attachments: createAttachments({ transport: fake, storage: files }),
    });

    expect(await drive.prune({ maxObjects: 10 }).orThrow()).toEqual(objects);
    expect(
      files.buckets.map((bucket) => [bucket.name, bucket.removed]),
    ).toEqual([
      ["attachments", [["o/1", "o/2"]]],
      ["archive", [["o/3"]]],
    ]);
    expect(
      await createDrive({ transport: fake }).prune().orThrow(),
    ).toHaveLength(3);

    const failing = createDrive({
      transport: fake,
      storage: storage("remove"),
    });

    expect((await failing.prune()).ok).toBe(false);

    const none = createDrive({
      transport: transport({ drive_prune: () => [] }),
      storage: files,
    });

    expect(await none.prune().orThrow()).toEqual([]);
  });

  it("sends null for every option left out", async () => {
    const fake = transport({
      drive_create_folder: () => FOLDER,
      drive_list: () => [],
      drive_move: () => FOLDER,
      drive_share: () => GRANT,
      drive_restore: () => ({
        id: "t1",
        batchId: "b1",
        count: 1,
        node: FOLDER,
      }),
      drive_bin: () => [],
      drive_marked: () => [],
    });

    const events: string[] = [];

    const drive = createDrive({
      transport: fake,
      logger: {
        debug: () => undefined,
        info: () => undefined,
        warn: () => undefined,
        error: () => undefined,
      },
      hooks: {
        createFolder: {
          after: () => {
            events.push("created");
          },
        },
      },
    });

    await drive
      .createFolder({ organizationId: "o", folder: { name: "Root" } })
      .orThrow();
    await drive.list({ organizationId: "o" }).orThrow();
    await drive.move({ id: "f1", parentId: null }).orThrow();
    await drive
      .share({
        id: "f1",
        principal: { type: "user", id: "u1" },
        role: "viewer",
      })
      .orThrow();
    await drive.restore({ binId: "t1" }).orThrow();
    await drive.bin({ organizationId: "o" }).orThrow();
    await drive.recent({ organizationId: "o" }).orThrow();

    expect(events).toEqual(["created"]);
    expect(fake.calls.map(([, fn, args]) => [fn, args])).toEqual([
      [
        "drive_create_folder",
        {
          tenant: "o",
          parent: null,
          name: "Root",
          conflict: null,
          fields: null,
          drive: null,
        },
      ],
      [
        "drive_list",
        {
          tenant: "o",
          parent: null,
          page_size: null,
          after: null,
          drive: null,
        },
      ],
      [
        "drive_move",
        { node: "f1", parent: null, rank: null, conflict: null, drive: null },
      ],
      [
        "drive_share",
        {
          node: "f1",
          principal_type: "user",
          principal_id: "u1",
          role: "viewer",
          expires_at: null,
        },
      ],
      ["drive_restore", { item: "t1", conflict: null }],
      [
        "drive_bin",
        { tenant: "o", page_size: null, before: null, before_id: null },
      ],
      ["drive_marked", { tenant: "o", recent: true, page_size: null }],
    ]);
  });

  it("labels nodes and files approvals for one version", async () => {
    const approval = {
      id: "r1",
      status: "pending",
      step: 0,
      reason: "Sign off",
      requestedBy: "u1",
      createdAt: "2026-10-03T00:00:00Z",
      decidedAt: null,
      attachmentId: "a1",
      revision: 1,
      current: false,
    };

    const labeled = {
      ...FILE,
      labels: [
        { id: "t1", name: "Final", color: "green" },
        { id: "t2", name: "Draft", color: null },
      ],
      approval: {
        ...approval,
        status: "approved",
        decidedAt: approval.createdAt,
      },
    };

    const fake = transport({
      drive_label: () => labeled,
      drive_labeled: () => [labeled],
      drive_request_approval: () => approval,
      drive_approvals: () => [
        { ...approval, revision: null, current: true },
        approval,
      ],
    });

    const drive = createDrive({ transport: fake });
    const node = await drive.label({ id: "n1", tagId: "t1" }).orThrow();

    expect(node.labels?.map((label) => label.name)).toEqual(["Final", "Draft"]);
    expect(node.labels?.[1]?.color).toBeUndefined();
    expect(node.approval?.status).toBe("approved");
    expect(node.approval?.decidedAt?.toString()).toBe("2026-10-03T00:00:00Z");

    await drive.label({ id: "n1", tagId: "t1", applied: false }).orThrow();

    expect(
      await drive.labeled({ organizationId: "o", tagId: "t1" }).orThrow(),
    ).toHaveLength(1);

    const requested = await drive
      .requestApproval({ id: "n1", attachmentId: "a1", reason: "Sign off" })
      .orThrow();

    expect(requested).toMatchObject({
      attachmentId: "a1",
      revision: 1,
      current: false,
      step: 0,
    });

    await drive.requestApproval({ id: "n1" }).orThrow();

    const [latest, first] = await drive.approvals("n1").orThrow();

    expect(latest?.revision).toBeUndefined();
    expect(latest?.current).toBe(true);
    expect(first?.reason).toBe("Sign off");
    expect(fake.calls.map(([, fn, args]) => [fn, args])).toEqual([
      ["drive_label", { node: "n1", tag: "t1", applied: true }],
      ["drive_label", { node: "n1", tag: "t1", applied: false }],
      ["drive_labeled", { tenant: "o", tag: "t1", page_size: null }],
      [
        "drive_request_approval",
        { node: "n1", attachment: "a1", reason: "Sign off" },
      ],
      [
        "drive_request_approval",
        { node: "n1", attachment: null, reason: null },
      ],
      ["drive_approvals", { node: "n1" }],
    ]);

    const plain = createDrive({
      transport: transport({ drive_get: () => FILE }),
    });

    const file = await plain.get("n1").orThrow();

    expect(file.labels).toBeUndefined();
    expect(file.approval).toBeUndefined();
  });

  it("rejects a node of an unknown kind", async () => {
    const drive = createDrive({
      transport: transport({ drive_get: () => ({ ...FILE, kind: "link" }) }),
    });

    expect((await drive.get("n1")).ok).toBe(false);
  });

  it("describes the managed table as a subject", () => {
    expect(driveSubject()).toMatchObject({
      table: "better_supabase.drive_nodes",
      tenant: "tenant_id",
      permissions: {
        read: {
          key: "drive.read",
          check: "better_supabase.drive_node_readable",
        },
        write: "drive.manage",
        comment: { check: "better_supabase.drive_can_comment" },
        fields: { check: "better_supabase.drive_node_writable" },
      },
      readAccess: "record",
      search: { title: "name" },
    });
    expect(driveSubject({ schema: "app" })).toMatchObject({
      table: "app.drive_nodes",
      permissions: { fields: { check: "app.drive_node_writable" } },
    });
    expect(driveSubject()).not.toHaveProperty("team");
    expect(driveSubject({ accessRequests: true }).team).toEqual({
      actions: ["read"],
    });
    expect(driveSubject({ accessRequests: ["read", "comment"] }).team).toEqual({
      actions: ["read", "comment"],
    });
  });
});

describe("createDrive on another file store", () => {
  const notUploadedYet = () =>
    new DbException(
      dbError("not_found", "The file was not uploaded yet", {
        hint: "ATTACHMENT_NOT_UPLOADED",
      }),
    );

  const PATH = "attachments/o/attachments/a2";

  it("signs uploads and contributions with the store", async () => {
    const blob = fakeBlobModule();

    const drive = createDrive({
      transport: transport({
        drive_create_file: () => ({ node: FILE, attachment: ATTACHMENT }),
      }),
      files: vercelBlobStore(blob.module),
    });

    const upload = await drive
      .upload({
        organizationId: "o",
        file: { name: "plan.pdf", mimeType: "application/pdf", size: 12 },
      })
      .orThrow();

    expect(upload).toMatchObject({
      signedUrl: `https://store.private.blob.vercel-storage.com/${PATH}?vercel-blob-operation=put`,
      token: "",
      method: "PUT",
      headers: { "x-content-type": "application/pdf" },
    });

    const contribution = await drive
      .contribute({
        organizationId: "o",
        file: {
          parentId: "f1",
          name: "plan.pdf",
          mimeType: "application/pdf",
          size: 12,
        },
      })
      .orThrow();

    expect(contribution).toMatchObject({ id: "n1", method: "PUT" });
    expect(blob.calls.filter(([name]) => name === "issueSignedToken")).toEqual([
      ["issueSignedToken", expect.objectContaining({ maximumSizeInBytes: 12 })],
      ["issueSignedToken", expect.objectContaining({ maximumSizeInBytes: 12 })],
    ]);
  });

  it("commits after the service confirms the upload from head", async () => {
    const blob = fakeBlobModule();
    const files = vercelBlobStore(blob.module);
    await files
      .put("attachments", "o/attachments/a2", new Blob(["twelve bytes"]), {
        contentType: "application/pdf",
      })
      .orThrow();

    let commits = 0;

    const caller = transport({
      drive_commit: () => {
        commits += 1;

        if (commits === 1) {
          throw notUploadedYet();
        }

        return FILE;
      },
    });

    const service = transport({
      get_attachment: () => ATTACHMENT,
      confirm_attachment: () => ({ ...ATTACHMENT, uploaded_at: "now" }),
    });

    const node = await createDrive({ transport: caller, service, files })
      .commit({ id: "n1", attachmentId: "a2" })
      .orThrow();

    expect(node.id).toBe("n1");
    expect(caller.calls.map(([, fn]) => fn)).toEqual([
      "drive_commit",
      "drive_commit",
    ]);
    expect(service.calls.map(([, fn, args]) => [fn, args])).toEqual([
      ["get_attachment", { id: "a2" }],
      [
        "confirm_attachment",
        { id: "a2", object: { size: 12, mimetype: "application/pdf" } },
      ],
    ]);

    const refused = await createDrive({
      transport: transport({
        drive_commit: () => {
          throw new DbException(
            dbError("forbidden", "not allowed to change this file", {
              hint: "DRIVE_FORBIDDEN",
            }),
          );
        },
      }),
      service,
      files,
    }).commit({ id: "n1", attachmentId: "a2" });

    expect(refused.ok ? undefined : refused.error.hint).toBe("DRIVE_FORBIDDEN");
    expect(service.calls).toHaveLength(2);
  });

  it("puts, signs previews and prunes through the store", async () => {
    const blob = fakeBlobModule();
    const files = vercelBlobStore(blob.module);

    const fake = transport({
      drive_link_upload: () => ({ nodeId: "n1", attachment: ATTACHMENT }),
      drive_commit: () => ({ id: "n1", attachmentId: "a2", committed: true }),
      drive_get: () => FILE,
      drive_previews: () => ({
        attachmentId: "a2",
        bucket: "attachments",
        pages: 1,
        prefix: "_previews/o/n1/a2",
        paths: ["_previews/o/n1/a2/1"],
      }),
      drive_prune: () => [{ bucket: "attachments", path: "o/attachments/a2" }],
    });

    const drive = createDrive({ transport: fake, files });

    expect(
      await drive
        .uploadToRequest({
          token: "tok",
          file: new Blob(["pdf"], { type: "application/pdf" }),
          options: { name: "scan.pdf" },
        })
        .orThrow(),
    ).toEqual({ passwordRequired: false, id: "n1", attachmentId: "a2" });
    expect(blob.blobs.get(PATH)?.contentType).toBe("application/pdf");

    expect(
      await drive.previewUrls({ id: "n1", expiresIn: 60 }).orThrow(),
    ).toEqual([
      "https://store.private.blob.vercel-storage.com/attachments/_previews/o/n1/a2/1?vercel-blob-operation=get",
    ]);

    await drive.prune().orThrow();

    expect(blob.blobs.has(PATH)).toBe(false);
  });

  it("renders previews from the store and writes the pages to it", async () => {
    const blob = fakeBlobModule();
    const files = vercelBlobStore(blob.module);
    await files
      .put("attachments", "o/attachments/a2", new Blob(["pdf"]))
      .orThrow();

    const previews = {
      attachmentId: "a2",
      bucket: "attachments",
      pages: 1,
      prefix: "_previews/o/n1/a2",
      paths: ["_previews/o/n1/a2/1"],
    };

    const read: string[] = [];

    const rendered = await createDrivePreviews({
      transport: transport({
        drive_get: () => ({ ...FILE, attachmentId: "a2" }),
        get_attachment: () => ({
          ...ATTACHMENT,
          status: "clean",
          uploaded_at: "2026-10-02T00:00:01Z",
        }),
        drive_previews: () => previews,
        drive_set_previews: () => previews,
      }),
      files,
      renderer: {
        apiVersion: 1,
        name: "test",
        render: async (file) => {
          read.push(await file.text());

          return [{ body: new Blob(["page"]), contentType: "image/webp" }];
        },
      },
    })
      .render({ nodeId: "n1" })
      .orThrow();

    expect(rendered?.pages).toBe(1);
    expect(read).toEqual(["pdf"]);
    expect(blob.blobs.get("attachments/_previews/o/n1/a2/1")?.contentType).toBe(
      "image/webp",
    );
  });
});
