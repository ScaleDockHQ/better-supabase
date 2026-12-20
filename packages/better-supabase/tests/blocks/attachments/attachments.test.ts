import type { SupabaseClient } from "@supabase/supabase-js";

import { describe, expect, expectTypeOf, it, vi } from "vitest";

import type {
  AttachmentStorage,
  ScanVerdict,
} from "../../../src/blocks/attachments/index.ts";

import { attachmentOf } from "../../../src/blocks/attachments/attachments.ts";
import {
  createAttachments,
  createAttachmentScanner,
  createAttachmentSweeper,
  createObjectScanner,
  vercelBlobStore,
} from "../../../src/blocks/attachments/index.ts";
import { DbException, dbError } from "../../../src/core/errors.ts";
import { fakeBlobModule } from "../../fixtures/file-stores.ts";

const row = (overrides: Record<string, unknown> = {}) => ({
  id: "a1",
  organization_id: "org-1",
  subject_type: "project",
  subject_id: "p1",
  bucket: "attachments",
  object_path: "org-1/attachments/a1",
  name: "plan.pdf",
  mime_type: "application/pdf",
  size: "2048",
  status: "clean",
  scan_detail: null,
  uploaded_by: "u1",
  created_at: "2026-10-06T12:00:00Z",
  uploaded_at: "2026-10-06T12:00:05Z",
  scanned_at: null,
  ...overrides,
});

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
        const reply = results[fn];
        const result = typeof reply === "function" ? reply(args) : reply;

        return result instanceof Error
          ? Promise.reject(result)
          : Promise.resolve(result);
      },
    },
  };
}

interface Reply {
  data: unknown;
  error: unknown;
}

function fakeStorage(
  replies: Partial<
    Record<string, Reply | Error | ((...args: unknown[]) => Reply)>
  > = {},
) {
  const calls: unknown[][] = [];

  const reply = (method: string, fallback: unknown, ...args: unknown[]) => {
    calls.push([method, ...args]);
    const found = replies[method];
    const value = typeof found === "function" ? found(...args) : found;

    if (value instanceof Error) {
      return Promise.reject(value);
    }

    return Promise.resolve(value ?? { data: fallback, error: null });
  };

  const storage = {
    from: (bucket: string) => ({
      createSignedUploadUrl: (path: string) =>
        reply(
          "createSignedUploadUrl",
          { signedUrl: `https://s/upload/${path}`, token: "tok" },
          bucket,
          path,
        ),
      createSignedUrl: (path: string, ttl: number, options?: unknown) =>
        reply(
          "createSignedUrl",
          { signedUrl: `https://s/sign/${path}` },
          path,
          ttl,
          options,
        ),
      download: (path: string) => reply("download", new Blob(["hello"]), path),
      remove: (paths: string[]) => reply("remove", [], paths),
      upload: (path: string, _body: unknown, options?: unknown) =>
        reply("upload", { path }, path, options),
    }),
    // SAFETY: each reply has the shape the structural type names.
  } as AttachmentStorage;

  return { calls, storage };
}

describe("createAttachments", () => {
  it("accepts supabase-js storage", () => {
    expectTypeOf<SupabaseClient["storage"]>().toExtend<AttachmentStorage>();
  });

  it("creates the record, then a signed upload URL for its path", async () => {
    const { transport, calls } = fakeTransport({
      create_attachment: row({
        status: "pending",
        uploaded_at: null,
        metadata: { caption: "Floor plan" },
      }),
    });

    const storage = fakeStorage();

    const attachments = createAttachments({
      transport,
      storage: storage.storage,
      tenant: "org-1",
    });

    const upload = await attachments
      .upload({
        subject: null,
        attachment: {
          name: "plan.pdf",
          mimeType: "application/pdf",
          size: 2048,
          metadata: { caption: "Floor plan" },
        },
      })
      .orThrow();

    expect(calls[0]).toEqual([
      "create_attachment",
      {
        tenant: "org-1",
        name: "plan.pdf",
        mime_type: "application/pdf",
        size: 2048,
        subject_type: undefined,
        subject_id: undefined,
        metadata: { caption: "Floor plan" },
      },
    ]);
    expect(upload.attachment.metadata).toEqual({ caption: "Floor plan" });
    expect(storage.calls[0]).toEqual([
      "createSignedUploadUrl",
      "attachments",
      "org-1/attachments/a1",
    ]);
    expect(upload).toMatchObject({
      signedUrl: "https://s/upload/org-1/attachments/a1",
      token: "tok",
      attachment: {
        status: "pending",
        size: 2048,
        subject: { type: "project", id: "p1" },
        uploadedAt: undefined,
      },
    });
    expect(upload.attachment.createdAt.toString()).toBe("2026-10-06T12:00:00Z");
  });

  it("puts a file from the server and reads its bytes behind the scan gate", async () => {
    const { transport, calls } = fakeTransport({
      create_attachment: row({ status: "pending", uploaded_at: null }),
      confirm_attachment: row({ status: "pending" }),
      get_attachment: row({ status: "pending" }),
    });

    const storage = fakeStorage();

    const attachments = createAttachments({
      transport,
      storage: storage.storage,
      tenant: "org-1",
    });

    expect(
      await attachments
        .put({
          subject: { type: "project", id: "p1" },
          attachment: {
            name: "plan.pdf",
            mimeType: "application/pdf",
            size: 5,
          },
          file: new Uint8Array([1, 2, 3, 4, 5]),
        })
        .orThrow(),
    ).toMatchObject({ id: "a1", status: "pending" });
    expect(calls.map(([fn]) => fn)).toEqual([
      "create_attachment",
      "confirm_attachment",
    ]);
    expect(storage.calls).toEqual([
      [
        "upload",
        "org-1/attachments/a1",
        { contentType: "application/pdf", upsert: false },
      ],
    ]);
    expect(await attachments.read("a1")).toMatchObject({
      error: { hint: "ATTACHMENT_NOT_SCANNED" },
    });

    const clean = createAttachments({
      transport: fakeTransport({ get_attachment: row() }).transport,
      storage: storage.storage,
    });

    const read = await clean.read("a1").orThrow();

    expect(await read.file.text()).toBe("hello");

    const noUpload = createAttachments({
      transport,
      tenant: "org-1",
      storage: {
        from: (name) => {
          const full = storage.storage.from(name);

          return {
            createSignedUploadUrl: (path) => full.createSignedUploadUrl(path),
            createSignedUrl: (path, ttl) => full.createSignedUrl(path, ttl),
            download: (path) => full.download(path),
            remove: (paths) => full.remove(paths),
          };
        },
      },
    });

    expect(
      await noUpload.put({
        subject: null,
        attachment: { name: "x", mimeType: "text/plain", size: 1 },
        file: new Blob(["x"]),
      }),
    ).toMatchObject({ error: { hint: "ATTACHMENT_STORAGE_CLIENT" } });
  });

  it("maps storage errors and empty replies", async () => {
    const { transport } = fakeTransport({ create_attachment: row() });

    const denied = createAttachments({
      transport,
      tenant: "org-1",
      storage: fakeStorage({
        createSignedUploadUrl: {
          data: null,
          error: {
            message: "new row violates row-level security policy",
            statusCode: "403",
          },
        },
      }).storage,
    });

    const upload = await denied.upload({
      subject: null,
      attachment: { name: "x", mimeType: "text/plain", size: 1 },
    });

    expect(upload.ok ? undefined : upload.error.kind).toBe("forbidden");

    const empty = createAttachments({
      transport,
      tenant: "org-1",
      storage: fakeStorage({
        createSignedUploadUrl: { data: null, error: null },
      }).storage,
    });

    const none = await empty.upload({
      subject: null,
      attachment: { name: "x", mimeType: "text/plain", size: 1 },
    });

    expect(none.ok ? undefined : none.error.message).toBe(
      "Storage returned no data",
    );

    const thrown = createAttachments({
      transport,
      tenant: "org-1",
      storage: fakeStorage({ createSignedUploadUrl: new Error("offline") })
        .storage,
    });

    const failed = await thrown.upload({
      subject: null,
      attachment: { name: "x", mimeType: "text/plain", size: 1 },
    });

    expect(failed.ok).toBe(false);
  });

  it("deletes the pending record when Storage refuses the file", async () => {
    const file = { name: "plan.pdf", mimeType: "application/pdf", size: 5 };

    const refusal = {
      data: null,
      error: {
        name: "StorageApiError",
        message: "The support session is read-only",
        status: 403,
        statusCode: "403",
        code: "SUPPORT_READ_ONLY",
      },
    };

    const created = () =>
      fakeTransport({
        create_attachment: row({ status: "pending", uploaded_at: null }),
        delete_attachment: true,
      });

    const signing = created();

    const refusedUrl = await createAttachments({
      transport: signing.transport,
      storage: fakeStorage({ createSignedUploadUrl: refusal }).storage,
      tenant: "org-1",
    }).upload({ subject: null, attachment: file });

    expect(refusedUrl.error).toMatchObject({
      kind: "forbidden",
      code: "SUPPORT_READ_ONLY",
    });
    expect(signing.calls).toEqual([
      ["create_attachment", expect.any(Object)],
      ["delete_attachment", { id: "a1" }],
    ]);

    const sending = created();

    const refusedUpload = await createAttachments({
      transport: sending.transport,
      storage: fakeStorage({ upload: refusal }).storage,
      tenant: "org-1",
    }).put({ subject: null, attachment: file, file: new Blob(["hello"]) });

    expect(refusedUpload.error?.code).toBe("SUPPORT_READ_ONLY");
    expect(sending.calls.map(([fn]) => fn)).toEqual([
      "create_attachment",
      "delete_attachment",
    ]);

    const cleanupFails = fakeTransport({
      create_attachment: row({ status: "pending", uploaded_at: null }),
      delete_attachment: new Error("offline"),
    });

    const kept = await createAttachments({
      transport: cleanupFails.transport,
      storage: fakeStorage({ createSignedUploadUrl: refusal }).storage,
      tenant: "org-1",
    }).upload({ subject: null, attachment: file });

    expect(kept.error?.code).toBe("SUPPORT_READ_ONLY");
    expect(cleanupFails.calls.at(-1)?.[0]).toBe("delete_attachment");
  });

  it("signs downloads only for scanned files", async () => {
    const storage = fakeStorage();

    const clean = createAttachments({
      transport: fakeTransport({ get_attachment: row() }).transport,
      storage: storage.storage,
      downloadTtl: 60,
    });

    expect(
      (
        await clean
          .download({ id: "a1", options: { as: "plan.pdf" } })
          .orThrow()
      ).signedUrl,
    ).toBe("https://s/sign/org-1/attachments/a1");
    expect(storage.calls[0]).toEqual([
      "createSignedUrl",
      "org-1/attachments/a1",
      60,
      { download: "plan.pdf" },
    ]);

    await clean.download({ id: "a1" }).orThrow();

    expect(storage.calls[1]).toEqual([
      "createSignedUrl",
      "org-1/attachments/a1",
      60,
      { download: "plan.pdf" },
    ]);

    await clean.download({ id: "a1", options: { inline: true } }).orThrow();

    expect(storage.calls[2]).toEqual([
      "createSignedUrl",
      "org-1/attachments/a1",
      60,
      undefined,
    ]);

    const page = await createAttachments({
      transport: fakeTransport({
        get_attachment: row({ name: "a.html", mime_type: "text/html" }),
      }).transport,
      storage: storage.storage,
    }).download({ id: "a1", options: { inline: true } });

    expect(page.ok ? undefined : page.error).toMatchObject({
      kind: "invalid_request",
      hint: "ATTACHMENT_INLINE_REFUSED",
    });

    const sniffed = await createAttachments({
      transport: fakeTransport({
        get_attachment: row({ detected_mime_type: "text/html" }),
      }).transport,
      storage: storage.storage,
    }).download({ id: "a1", options: { inline: true } });

    expect(sniffed.ok ? undefined : sniffed.error.hint).toBe(
      "ATTACHMENT_INLINE_REFUSED",
    );

    for (const [status, message] of [
      ["pending", "The file is not scanned yet"],
      ["infected", "The file failed the malware scan"],
    ]) {
      const blocked = await createAttachments({
        transport: fakeTransport({ get_attachment: row({ status }) }).transport,
        storage: storage.storage,
      }).download({ id: "a1" });

      expect(blocked.ok ? undefined : blocked.error).toMatchObject({
        kind: "invalid_request",
        message,
        hint: "ATTACHMENT_NOT_SCANNED",
      });
    }

    const unscanned = createAttachments({
      transport: fakeTransport({ get_attachment: row({ status: "pending" }) })
        .transport,
      storage: storage.storage,
      requireScan: false,
    });

    expect((await unscanned.download({ id: "a1" })).ok).toBe(true);

    const notUploaded = await createAttachments({
      transport: fakeTransport({
        get_attachment: row({ status: "pending", uploaded_at: null }),
      }).transport,
      storage: storage.storage,
      requireScan: false,
    }).download({ id: "a1" });

    expect(notUploaded.ok).toBe(false);
  });

  it("returns not_found for a record the caller can't see", async () => {
    const attachments = createAttachments({
      transport: fakeTransport({ get_attachment: null }).transport,
      storage: fakeStorage().storage,
    });

    const missing = await attachments.get("a1");

    expect(missing.ok ? undefined : missing.error).toMatchObject({
      kind: "not_found",
      hint: "ATTACHMENT_NOT_FOUND",
    });
  });

  it("claims a signed upload before it confirms it", async () => {
    const claimed: string[] = [];
    const pending = row({ status: "pending", uploaded_at: null });

    const { transport, calls } = fakeTransport({
      get_attachment: pending,
      confirm_attachment: row(),
    });

    const { storage } = fakeStorage();

    const attachments = createAttachments({
      transport,
      storage: {
        from: (bucket) => storage.from(bucket),
        claimSignedUpload: (bucket, path) => {
          claimed.push(`${bucket}/${path}`);

          return Promise.resolve({ data: { path }, error: null });
        },
      },
    });

    expect((await attachments.confirm("a1").orThrow()).id).toBe("a1");
    expect(claimed).toEqual(["attachments/org-1/attachments/a1"]);
    expect(calls.map(([fn]) => fn)).toEqual([
      "get_attachment",
      "confirm_attachment",
    ]);

    const done = createAttachments({
      transport: fakeTransport({
        get_attachment: row(),
        confirm_attachment: row(),
      }).transport,
      storage: {
        from: (bucket) => storage.from(bucket),
        claimSignedUpload: (bucket, path) => {
          claimed.push(`${bucket}/${path}`);

          return Promise.resolve({ data: { path }, error: null });
        },
      },
    });

    expect((await done.confirm("a1").orThrow()).id).toBe("a1");
    expect(claimed).toHaveLength(1);
  });

  it("maps a refused claim and confirms nothing", async () => {
    const pending = row({ status: "pending", uploaded_at: null });
    const { storage } = fakeStorage();

    const refusing = (error: Record<string, unknown> | Error) => {
      const fake = fakeTransport({
        get_attachment: pending,
        confirm_attachment: row(),
      });

      const attachments = createAttachments({
        transport: fake.transport,
        storage: {
          from: (bucket) => storage.from(bucket),
          claimSignedUpload: () =>
            error instanceof Error
              ? Promise.reject(error)
              : Promise.resolve({ data: null, error }),
        },
      });

      return { attachments, calls: fake.calls };
    };

    const owned = refusing({
      name: "StorageApiError",
      message: "The object belongs to another user",
      status: 403,
      statusCode: "403",
      code: "AccessDenied",
    });

    expect(await owned.attachments.confirm("a1")).toMatchObject({
      ok: false,
      error: {
        kind: "forbidden",
        hint: "ATTACHMENT_FORBIDDEN",
        code: "AccessDenied",
      },
    });
    expect(owned.calls.map(([fn]) => fn)).toEqual(["get_attachment"]);

    const missing = refusing({
      name: "StorageApiError",
      message: "Object not found",
      status: 400,
      statusCode: "404",
      code: "NoSuchKey",
    });

    expect(await missing.attachments.confirm("a1")).toMatchObject({
      ok: false,
      error: { kind: "not_found", hint: "ATTACHMENT_NOT_UPLOADED" },
    });

    const down = refusing({
      name: "StorageApiError",
      message: "down",
      status: 503,
      statusCode: "503",
    });

    expect((await down.attachments.confirm("a1")).ok).toBe(false);

    const thrown = refusing(new Error("offline"));

    expect((await thrown.attachments.confirm("a1")).ok).toBe(false);
    expect(thrown.calls.map(([fn]) => fn)).toEqual(["get_attachment"]);

    const gone = createAttachments({
      transport: fakeTransport({ get_attachment: null }).transport,
      storage: {
        from: (bucket) => storage.from(bucket),
        claimSignedUpload: () => Promise.resolve({ data: null, error: null }),
      },
    });

    expect(await gone.confirm("a1")).toMatchObject({
      ok: false,
      error: { hint: "ATTACHMENT_NOT_FOUND" },
    });
  });

  it("removes the file before the record, and lists and confirms", async () => {
    const { transport, calls } = fakeTransport({
      get_attachment: row(),
      delete_attachment: true,
      list_attachments: [
        row({ author: { id: "u1", name: "Ada", avatarUrl: null } }),
        row({ id: "a2", status: "failed" }),
      ],
      confirm_attachment: row(),
    });

    const storage = fakeStorage();

    const attachments = createAttachments({
      transport,
      storage: storage.storage,
      tenant: () => "org-1",
    });

    expect(await attachments.remove("a1").orThrow()).toBe(true);
    expect(storage.calls).toEqual([["remove", ["org-1/attachments/a1"]]]);
    expect(calls.map(([fn]) => fn)).toEqual([
      "get_attachment",
      "list_attachment_versions",
      "delete_attachment",
    ]);

    const listed = await attachments
      .list({ type: "project", id: "p1" })
      .orThrow();

    expect(listed.map((attachment) => attachment.status)).toEqual([
      "clean",
      "failed",
    ]);
    expect(listed.map((attachment) => attachment.author)).toEqual([
      { id: "u1", name: "Ada", avatarUrl: undefined },
      undefined,
    ]);
    expect(listed.map((attachment) => attachment.author)).toEqual([
      { id: "u1", name: "Ada", avatarUrl: undefined },
      undefined,
    ]);
    expect(calls.at(-1)).toEqual([
      "list_attachments",
      { tenant: "org-1", subject_type: "project", subject_id: "p1" },
    ]);
    expect((await attachments.confirm("a1").orThrow()).id).toBe("a1");

    await attachments.list().orThrow();

    expect(calls.at(-1)).toEqual([
      "list_attachments",
      { tenant: "org-1", subject_type: undefined, subject_id: undefined },
    ]);

    const odd = createAttachments({
      transport: fakeTransport({ get_attachment: row({ status: "lost" }) })
        .transport,
      storage: storage.storage,
    });

    await expect(odd.get("a1").orThrow()).rejects.toThrow(
      /Unknown attachment status/,
    );
  });

  it("fails without a tenant", async () => {
    const { transport, calls } = fakeTransport({});

    const attachments = createAttachments({
      transport,
      storage: fakeStorage().storage,
      tenant: () => undefined,
    });

    const file = { name: "x", mimeType: "text/plain", size: 1 };

    for (const result of [
      await attachments.upload({
        subject: { type: "project", id: "p1" },
        attachment: file,
      }),
      await attachments.put({
        subject: null,
        attachment: file,
        file: new Blob(["x"]),
      }),
      await attachments.list(),
    ]) {
      expect(result.error).toMatchObject({
        kind: "invalid_request",
        hint: "TENANT_REQUIRED",
      });
    }

    expect(calls).toEqual([]);
  });

  it("sends no tenant for a tenantless subject type", async () => {
    const { transport, calls } = fakeTransport({
      create_attachment: row({ organization_id: null, subject_type: "note" }),
      list_attachments: [],
    });

    const attachments = createAttachments({
      transport,
      storage: fakeStorage().storage,
      tenantless: ["note"],
      tenant: "org-1",
    });

    const note = { type: "note", id: "n1" };

    const upload = await attachments
      .upload({
        subject: note,
        attachment: { name: "x", mimeType: "text/plain", size: 1 },
      })
      .orThrow();

    expect(upload.attachment.organizationId).toBeUndefined();

    await attachments.list(note).orThrow();

    expect(calls.map(([fn, args]) => [fn, args["tenant"]])).toEqual([
      ["create_attachment", null],
      ["list_attachments", null],
    ]);
  });
});

describe("createAttachmentScanner", () => {
  const scanner = (
    results: Record<string, unknown>,
    scan: () => ScanVerdict | Promise<ScanVerdict>,
  ) => {
    const transport = fakeTransport(results);
    const storage = fakeStorage();

    return {
      ...transport,
      storage,
      scanner: createAttachmentScanner({
        transport: transport.transport,
        storage: storage.storage,
        scan,
      }),
    };
  };

  it("downloads a pending file, scans it and records the verdict", async () => {
    const {
      scanner: s,
      calls,
      storage,
    } = scanner(
      {
        get_attachment: row({ status: "pending" }),
        set_attachment_status: row({
          status: "infected",
          scan_detail: "eicar",
        }),
      },
      () => ({ status: "infected", detail: "eicar" }),
    );

    const result = await s.scan({ id: "a1" }).orThrow();

    expect(result).toMatchObject({ status: "infected", scanDetail: "eicar" });
    expect(storage.calls).toEqual([["download", "org-1/attachments/a1"]]);
    expect(calls.at(-1)).toEqual([
      "set_attachment_status",
      {
        id: "a1",
        status: "infected",
        detail: "eicar",
        sha256:
          "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
      },
    ]);
  });

  it("fails a file whose bytes disagree with its declared type", async () => {
    const transport = fakeTransport({
      get_attachment: row({ status: "pending", mime_type: "image/png" }),
      set_attachment_status: row({ status: "failed" }),
    });

    const storage = fakeStorage({
      download: () => ({
        data: new Blob(["  <html><script>alert(1)</script>"]),
        error: null,
      }),
    });

    const s = createAttachmentScanner({
      transport: transport.transport,
      storage: storage.storage,
      scan: () => {
        throw new Error("not called");
      },
    });

    await s.scan({ id: "a1" }).orThrow();

    expect(transport.calls.at(-1)?.[1]).toMatchObject({
      status: "failed",
      detail:
        "ATTACHMENT_TYPE_MISMATCH: declared image/png, the content is text/html",
      detected_mime_type: "text/html",
    });
  });

  it("skips settled files and refuses files not uploaded yet", async () => {
    const settled = scanner({ get_attachment: row() }, () => {
      throw new Error("not called");
    });

    expect((await settled.scanner.scan({ id: "a1" }).orThrow()).status).toBe(
      "clean",
    );
    expect(settled.storage.calls).toEqual([]);

    const early = scanner(
      { get_attachment: row({ status: "pending", uploaded_at: null }) },
      () => ({ status: "clean" }),
    );

    const result = await early.scanner.scan({ id: "a1" });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "ATTACHMENT_NOT_UPLOADED",
    );
  });

  it("records failed when the scan throws, and the job rethrows", async () => {
    const { scanner: s, calls } = scanner(
      {
        get_attachment: row({ status: "failed" }),
        set_attachment_status: row({ status: "failed" }),
      },
      () => Promise.reject(new Error("clamd down")),
    );

    const result = await s.scan({ id: "a1" });

    expect(result.ok ? undefined : result.error).toMatchObject({
      kind: "raised",
      hint: "ATTACHMENT_SCAN_FAILED",
    });
    expect(calls.at(-1)).toEqual([
      "set_attachment_status",
      { id: "a1", status: "failed", detail: "clamd down" },
    ]);
    await expect(
      s.job(
        { attachmentId: "a1" },
        undefined as never,
        new AbortController().signal,
      ),
    ).rejects.toThrow(/clamd down/);

    const lost = scanner(
      {
        get_attachment: row({ status: "pending" }),
        set_attachment_status: null,
      },
      () => Promise.reject(new Error("x")),
    );

    const missing = await lost.scanner.scan({ id: "a1" });

    expect(missing.ok ? undefined : missing.error.hint).toBe(
      "ATTACHMENT_NOT_FOUND",
    );
  });

  it("scans the files of attachment.uploaded events only", async () => {
    const { scanner: s, calls } = scanner(
      {
        get_attachment: row({ status: "pending" }),
        set_attachment_status: row(),
      },
      () => ({ status: "clean" }),
    );

    await s.sink().send([
      {
        specversion: "1.0",
        id: "1",
        source: "/t",
        type: "dev.better-supabase.attachment.uploaded",
        data: { attachmentId: "a1" },
      },
      {
        specversion: "1.0",
        id: "2",
        source: "/t",
        type: "attachment.uploaded",
        data: {},
      },
      {
        specversion: "1.0",
        id: "3",
        source: "/t",
        type: "dev.better-supabase.attachment.scanned",
        data: { attachmentId: "a1" },
      },
      {
        specversion: "1.0",
        id: "4",
        source: "/t",
        type: "attachment.uploaded",
      },
    ]);

    expect(calls.map(([fn]) => fn)).toEqual([
      "get_attachment",
      "set_attachment_status",
    ]);
  });

  it("skips events and jobs for deleted attachments and scans the rest", async () => {
    const { scanner: s, calls } = scanner(
      {
        get_attachment: (args: Record<string, unknown>) =>
          args["id"] === "gone"
            ? null
            : row({ id: args["id"], status: "pending" }),
        set_attachment_status: (args: Record<string, unknown>) =>
          row({ id: args["id"] }),
      },
      () => ({ status: "clean" }),
    );

    await s.sink().send([
      {
        specversion: "1.0",
        id: "1",
        source: "/t",
        type: "dev.better-supabase.attachment.uploaded",
        data: { attachmentId: "gone" },
      },
      {
        specversion: "1.0",
        id: "2",
        source: "/t",
        type: "dev.better-supabase.attachment.uploaded",
        data: { attachmentId: "a2" },
      },
    ]);

    expect(calls).toEqual([
      ["get_attachment", { id: "gone" }],
      ["get_attachment", { id: "a2" }],
      [
        "set_attachment_status",
        {
          id: "a2",
          status: "clean",
          detail: undefined,
          sha256:
            "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
        },
      ],
    ]);
    await expect(
      s.job(
        { attachmentId: "gone" },
        undefined as never,
        new AbortController().signal,
      ),
    ).resolves.toBeUndefined();
  });

  it("still throws from the sink when the file can't be read", async () => {
    const transport = fakeTransport({
      get_attachment: row({ status: "pending" }),
    });

    const s = createAttachmentScanner({
      transport: transport.transport,
      storage: fakeStorage({
        download: {
          data: null,
          error: { status: 503, message: "Storage is down" },
        },
      }).storage,
      scan: () => ({ status: "clean" }),
    });

    await expect(
      s
        .sink()
        .send([
          {
            specversion: "1.0",
            id: "1",
            source: "/t",
            type: "attachment.uploaded",
            data: { attachmentId: "a1" },
          },
        ]),
    ).rejects.toThrow(/Storage is down/);
  });
});

describe("createObjectScanner", () => {
  const scan = (row: Record<string, unknown> | null, fail = false) => {
    const transport = fakeTransport({
      object_scan: row,
      set_object_scan: {
        bucket: "files",
        object_path: "a/b.pdf",
        status: fail ? "failed" : "clean",
        scan_detail: fail ? "boom" : null,
        scanned_at: "2026-10-06T12:00:00Z",
      },
    });

    const storage = fakeStorage();
    const seen: string[] = [];

    return {
      ...transport,
      storage,
      seen,
      scanner: createObjectScanner({
        transport: transport.transport,
        storage: storage.storage,
        scan: (_file, object) => {
          seen.push(`${object.bucket}/${object.path}`);

          if (fail) {
            throw new Error("boom");
          }

          return { status: "clean" };
        },
      }),
    };
  };

  it("scans an object once and records the verdict", async () => {
    const fresh = scan(null);

    expect(
      await fresh.scanner.scan({ bucket: "files", path: "a/b.pdf" }).orThrow(),
    ).toMatchObject({ bucket: "files", path: "a/b.pdf", status: "clean" });
    expect(fresh.seen).toEqual(["files/a/b.pdf"]);
    expect(fresh.calls.at(-1)).toEqual([
      "set_object_scan",
      { bucket: "files", path: "a/b.pdf", status: "clean", detail: undefined },
    ]);

    const done = scan({
      bucket: "files",
      object_path: "a/b.pdf",
      status: "infected",
    });

    expect(
      (await done.scanner.scan({ bucket: "files", path: "a/b.pdf" }).orThrow())
        .status,
    ).toBe("infected");
    expect(done.seen).toEqual([]);
  });

  it("records failed scans and scans object.uploaded events", async () => {
    const failing = scan(
      { bucket: "files", object_path: "a/b.pdf", status: "pending" },
      true,
    );

    const result = await failing.scanner.scan({
      bucket: "files",
      path: "a/b.pdf",
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "ATTACHMENT_SCAN_FAILED",
    );

    const fresh = scan(null);
    await fresh.scanner.sink().send([
      {
        id: "1",
        type: "dev.better-supabase.object.uploaded",
        source: "s",
        specversion: "1.0",
        data: { bucket: "files", path: "a/b.pdf" },
      },
      {
        id: "2",
        type: "dev.better-supabase.attachment.uploaded",
        source: "s",
        specversion: "1.0",
        data: {},
      },
    ]);
    await fresh.scanner.job(
      { bucket: "files", path: "c.pdf" },
      {} as never,
      new AbortController().signal,
    );

    expect(fresh.seen).toEqual(["files/a/b.pdf", "files/c.pdf"]);
  });

  it("skips objects deleted from storage and scans the rest", async () => {
    const transport = fakeTransport({
      object_scan: null,
      set_object_scan: (args: Record<string, unknown>) => ({
        bucket: args["bucket"],
        object_path: args["path"],
        status: args["status"],
        scanned_at: "2026-10-06T12:00:00Z",
      }),
    });

    const storage = fakeStorage({
      download: (path) =>
        path === "gone.pdf"
          ? {
              data: null,
              error: {
                status: 404,
                statusCode: "404",
                code: "NoSuchKey",
                message: "Object not found",
              },
            }
          : { data: new Blob(["hello"]), error: null },
    });

    const seen: string[] = [];

    const scanner = createObjectScanner({
      transport: transport.transport,
      storage: storage.storage,
      scan: (_file, object) => {
        seen.push(object.path);

        return { status: "clean" };
      },
    });

    await scanner.sink().send([
      {
        id: "1",
        type: "dev.better-supabase.object.uploaded",
        source: "s",
        specversion: "1.0",
        data: { bucket: "files", path: "gone.pdf" },
      },
      {
        id: "2",
        type: "dev.better-supabase.object.uploaded",
        source: "s",
        specversion: "1.0",
        data: { bucket: "files", path: "kept.pdf" },
      },
    ]);

    expect(seen).toEqual(["kept.pdf"]);
    await expect(
      scanner.job(
        { bucket: "files", path: "gone.pdf" },
        {} as never,
        new AbortController().signal,
      ),
    ).resolves.toBeUndefined();

    const direct = await scanner.scan({ bucket: "files", path: "gone.pdf" });

    expect(direct.ok ? undefined : direct.error).toMatchObject({
      kind: "not_found",
      code: "NoSuchKey",
    });
  });

  it("still throws for a missing bucket", async () => {
    const scanner = createObjectScanner({
      transport: fakeTransport({ object_scan: null }).transport,
      storage: fakeStorage({
        download: {
          data: null,
          error: {
            status: 404,
            statusCode: "404",
            code: "NoSuchBucket",
            message: "Bucket not found",
          },
        },
      }).storage,
      scan: () => ({ status: "clean" }),
    });

    await expect(
      scanner
        .sink()
        .send([
          {
            id: "1",
            type: "object.uploaded",
            source: "s",
            specversion: "1.0",
            data: { bucket: "files", path: "a.pdf" },
          },
        ]),
    ).rejects.toThrow(/Bucket not found/);
  });
});

function storeTransport(results: Record<string, unknown>) {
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
        const reply = results[fn];
        const result = typeof reply === "function" ? reply(args) : reply;

        return result instanceof DbException
          ? Promise.reject(result)
          : Promise.resolve(result);
      },
    },
  };
}

const notUploadedYet = () =>
  new DbException(
    dbError("not_found", "The file was not uploaded yet", {
      hint: "ATTACHMENT_NOT_UPLOADED",
    }),
  );

describe("createAttachments on another file store", () => {
  const pending = row({ status: "pending", uploaded_at: null });

  it("signs the upload with the store and returns its method and headers", async () => {
    const blob = fakeBlobModule();
    const { transport } = storeTransport({ create_attachment: pending });

    const attachments = createAttachments({
      transport,
      files: vercelBlobStore(blob.module),
      tenant: "org-1",
    });

    const upload = await attachments
      .upload({
        subject: null,
        attachment: {
          name: "plan.pdf",
          mimeType: "application/pdf",
          size: 2048,
        },
      })
      .orThrow();

    expect(upload).toMatchObject({
      signedUrl:
        "https://store.private.blob.vercel-storage.com/attachments/org-1/attachments/a1?vercel-blob-operation=put",
      token: "",
      method: "PUT",
      headers: {
        "x-vercel-blob-access": "private",
        "x-content-type": "application/pdf",
      },
    });
    expect(blob.calls[0]).toMatchObject([
      "issueSignedToken",
      {
        pathname: "attachments/org-1/attachments/a1",
        allowedContentTypes: ["application/pdf"],
        maximumSizeInBytes: 2048,
      },
    ]);
  });

  it("confirms through the service transport with the size and type from head", async () => {
    const blob = fakeBlobModule();
    const files = vercelBlobStore(blob.module);
    await files
      .put("attachments", "org-1/attachments/a1", new Blob(["12345"]), {
        contentType: "application/pdf",
      })
      .orThrow();

    const caller = storeTransport({ confirm_attachment: notUploadedYet() });

    const service = storeTransport({
      get_attachment: pending,
      confirm_attachment: row({ status: "pending", size: "5" }),
    });

    const attachment = await createAttachments({
      transport: caller.transport,
      service: service.transport,
      files,
      tenant: "org-1",
    })
      .confirm("a1")
      .orThrow();

    expect(attachment.size).toBe(5);
    expect(caller.calls).toEqual([["confirm_attachment", { id: "a1" }]]);
    expect(service.calls).toEqual([
      ["get_attachment", { id: "a1" }],
      [
        "confirm_attachment",
        { id: "a1", object: { size: 5, mimetype: "application/pdf" } },
      ],
    ]);
  });

  it("keeps the caller's refusal, a missing object and a transport that isn't the service", async () => {
    const files = vercelBlobStore(fakeBlobModule().module);

    const notYours = await createAttachments({
      transport: storeTransport({
        confirm_attachment: new DbException(
          dbError("not_found", "No pending attachment of yours has this id", {
            hint: "ATTACHMENT_NOT_FOUND",
          }),
        ),
      }).transport,
      files,
    }).confirm("a1");

    expect(notYours.ok ? undefined : notYours.error.hint).toBe(
      "ATTACHMENT_NOT_FOUND",
    );

    const service = storeTransport({ get_attachment: pending });

    const missing = await createAttachments({
      transport: storeTransport({ confirm_attachment: notUploadedYet() })
        .transport,
      service: service.transport,
      files,
    }).confirm("a1");

    expect(missing.ok ? undefined : missing.error.hint).toBe(
      "ATTACHMENT_NOT_UPLOADED",
    );
    expect(service.calls.map(([fn]) => fn)).toEqual(["get_attachment"]);

    await files
      .put("attachments", "org-1/attachments/a1", new Blob(["1"]))
      .orThrow();

    const user = await createAttachments({
      transport: storeTransport({
        confirm_attachment: notUploadedYet(),
        get_attachment: pending,
      }).transport,
      files,
    }).confirm("a1");

    expect(user.ok ? undefined : user.error.hint).toBe(
      "ATTACHMENT_SERVICE_REQUIRED",
    );
  });

  it("puts from the server, then downloads, reads and removes through the store", async () => {
    const blob = fakeBlobModule();
    const files = vercelBlobStore(blob.module);
    const clean = row({ size: "3" });

    const caller = storeTransport({
      create_attachment: pending,
      confirm_attachment: (args: Record<string, unknown>) =>
        args["object"] === undefined ? notUploadedYet() : clean,
      get_attachment: clean,
      list_attachment_versions: [],
      delete_attachment: true,
    });

    const attachments = createAttachments({
      transport: caller.transport,
      files,
      tenant: "org-1",
    });

    const put = await attachments
      .put({
        subject: null,
        attachment: { name: "plan.pdf", mimeType: "application/pdf", size: 3 },
        file: new Uint8Array([1, 2, 3]),
      })
      .orThrow();

    expect(put.size).toBe(3);
    expect(caller.calls.at(-1)).toEqual([
      "confirm_attachment",
      { id: "a1", object: { size: 3, mimetype: "application/pdf" } },
    ]);

    const download = await attachments
      .download({ id: "a1", options: { as: "Plan.pdf" } })
      .orThrow();

    expect(new URL(download.signedUrl).searchParams.get("download")).toBe("1");

    const read = await attachments.read("a1").orThrow();

    expect(new Uint8Array(await read.file.arrayBuffer())).toEqual(
      new Uint8Array([1, 2, 3]),
    );

    expect(await attachments.remove("a1").orThrow()).toBe(true);
    expect(blob.blobs.size).toBe(0);
    expect(blob.calls.at(-1)).toEqual([
      "del",
      ["attachments/org-1/attachments/a1"],
      {},
    ]);
  });

  it("uploads a browser file with fetch to the signed URL", async () => {
    const blob = fakeBlobModule();
    const fetch = vi.fn(blob.fetch);
    vi.stubGlobal("fetch", fetch);

    try {
      const attachments = createAttachments({
        transport: storeTransport({
          create_attachment: row({
            status: "pending",
            uploaded_at: null,
            mime_type: "text/plain",
          }),
          confirm_attachment: (args: Record<string, unknown>) =>
            args["object"] === undefined ? notUploadedYet() : row(),
          get_attachment: pending,
        }).transport,
        files: vercelBlobStore(blob.module),
        tenant: "org-1",
      });

      const progress: unknown[] = [];

      await attachments
        .uploadFile({
          subject: null,
          file: new File(["hello"], "hello.txt", { type: "text/plain" }),
          onProgress: (event) => progress.push(event),
        })
        .orThrow();

      expect(fetch).toHaveBeenCalledOnce();
      expect(fetch.mock.calls[0]?.[1]).toMatchObject({
        method: "PUT",
        headers: {
          "content-type": "text/plain",
          "x-vercel-blob-access": "private",
          "x-content-type": "text/plain",
        },
      });
      expect(progress).toEqual([
        { loaded: 0, total: 5 },
        { loaded: 5, total: 5 },
      ]);
      expect(blob.blobs.has("attachments/org-1/attachments/a1")).toBe(true);
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("refuses image transforms and public URLs, which need Supabase Storage", async () => {
    const attachments = createAttachments({
      transport: storeTransport({}).transport,
      files: vercelBlobStore(fakeBlobModule().module),
      publicBuckets: ["attachments"],
    });

    const image = attachmentOf(row({ mime_type: "image/png" }));

    const resized = await attachments
      .images({ thumb: { width: 64, height: 64 } })
      .signedUrl(image, { transform: "thumb" });

    expect(resized.ok ? undefined : resized.error).toMatchObject({
      kind: "invalid_request",
      hint: "ATTACHMENT_STORE_UNSUPPORTED",
    });

    const plain = await attachments.images().signedUrl(image);

    expect(plain.ok).toBe(true);

    const url = attachments.publicUrl({ attachment: image });

    expect(url.ok ? undefined : url.error.hint).toBe(
      "ATTACHMENT_STORE_UNSUPPORTED",
    );
  });

  it("answers ATTACHMENT_STORAGE_CLIENT without storage or files", async () => {
    const attachments = createAttachments({
      transport: storeTransport({
        create_attachment: pending,
        get_attachment: row(),
      }).transport,
      tenant: "org-1",
    });

    const upload = await attachments.upload({
      subject: null,
      attachment: { name: "a", mimeType: "text/plain", size: 1 },
    });

    expect(upload.ok ? undefined : upload.error.hint).toBe(
      "ATTACHMENT_STORAGE_CLIENT",
    );

    const read = await attachments.read("a1");

    expect(read.ok ? undefined : read.error.hint).toBe(
      "ATTACHMENT_STORAGE_CLIENT",
    );
  });

  it("scans and sweeps through the store", async () => {
    const blob = fakeBlobModule();
    const files = vercelBlobStore(blob.module);
    await files
      .put("attachments", "org-1/attachments/a1", new Blob(["x"]))
      .orThrow();

    const scanned: string[] = [];

    await createAttachmentScanner({
      transport: storeTransport({
        get_attachment: row({ status: "pending" }),
        set_attachment_status: row(),
      }).transport,
      files,
      scan: async (file) => {
        scanned.push(await file.text());

        return { status: "clean" };
      },
    })
      .scan({ id: "a1" })
      .orThrow();

    expect(scanned).toEqual(["x"]);

    const sweeper = createAttachmentSweeper({
      transport: storeTransport({
        queued_attachment_objects: [
          { bucket: "attachments", path: "org-1/attachments/a1" },
        ],
        complete_attachment_cleanup: null,
      }).transport,
      files,
    });

    expect(await sweeper.sweepQueued().orThrow()).toEqual({
      removed: 1,
      failed: 0,
    });
    expect(blob.blobs.size).toBe(0);
    expect(() =>
      createAttachmentSweeper({ transport: storeTransport({}).transport }),
    ).toThrow(/needs storage or files/u);
  });
});

describe("attachment page", () => {
  it("maps the rows of one page", async () => {
    const { transport } = fakeTransport({
      page_attachments: { items: [row()], hasMore: false },
    });

    const attachments = createAttachments({
      transport,
      storage: fakeStorage().storage,
      tenant: () => "org-1",
    });

    const page = await attachments.attachmentPage().orThrow();

    expect(page.items.map((attachment) => attachment.id)).toEqual(["a1"]);
  });
});
