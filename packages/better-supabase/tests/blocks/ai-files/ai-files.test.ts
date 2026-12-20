import { describe, expect, it, vi } from "vitest";

import type {
  AiFileBucket,
  AiFileStorage,
} from "../../../src/blocks/ai-files/index.ts";
import type { C2paReader } from "../../../src/blocks/dam/c2pa.ts";
import type { BlockTransport } from "../../../src/core/block-transport.ts";

import {
  aiFileUrl,
  createAiFiles,
  parseAiFileUrl,
  TRAINED_ALGORITHMIC_MEDIA,
} from "../../../src/blocks/ai-files/index.ts";

const AT = "2026-01-01T00:00:00Z";

const fileRow = (overrides: Record<string, unknown> = {}) => ({
  id: "f1",
  organization_id: "o1",
  owner_id: "u1",
  chat_id: "c1",
  project_id: null,
  bucket: "ai-files",
  path: "o1/u1/f1/report one.pdf",
  media_type: "application/pdf",
  filename: "report one.pdf",
  byte_size: 4,
  sha256: null,
  status: "ready",
  source: "upload",
  created_at: AT,
  uploaded_at: AT,
  expires_at: null,
  ...overrides,
});

const documentRow = {
  id: "d1",
  organization_id: "o1",
  owner_id: "u1",
  chat_id: "c1",
  kind: "code",
  title: "main.ts",
  current_version: 2,
  created_at: AT,
  updated_at: AT,
};

function fakeBucket(): AiFileBucket & { readonly calls: string[] } {
  const calls: string[] = [];

  return {
    calls,
    createSignedUploadUrl: (path) => {
      calls.push(`upload-url:${path}`);

      return Promise.resolve({
        data: { signedUrl: `https://up/${path}`, token: "t" },
        error: null,
      });
    },
    createSignedUrl: (path, ttl) => {
      calls.push(`sign:${path}:${String(ttl)}`);

      return Promise.resolve({
        data: { signedUrl: `https://get/${path}` },
        error: null,
      });
    },
    download: (path) => {
      calls.push(`download:${path}`);

      return Promise.resolve({
        data: new Blob([new Uint8Array([1, 2, 3, 4])]),
        error: null,
      });
    },
    remove: (paths) => {
      calls.push(`remove:${paths.join(",")}`);

      return Promise.resolve({ data: [], error: null });
    },
    upload: (path) => {
      calls.push(`put:${path}`);

      return Promise.resolve({ data: { path }, error: null });
    },
  };
}

function setup(
  respond: (fn: string, args: Record<string, unknown>) => unknown,
  maxBytes?: number,
  c2pa?: C2paReader,
) {
  const bucket = fakeBucket();
  const storage: AiFileStorage = { from: () => bucket };

  const user = vi.fn((_schema: string, fn: string, args: object) =>
    Promise.resolve(respond(fn, args as Record<string, unknown>)),
  );

  const server = vi.fn((_schema: string, fn: string, args: object) =>
    Promise.resolve(respond(fn, args as Record<string, unknown>)),
  );

  const transport: BlockTransport = { call: user };
  const service: BlockTransport = { call: server };

  const files = createAiFiles({
    transport,
    service,
    storage,
    downloadTtl: 60,
    ...(maxBytes === undefined ? {} : { maxBytes }),
    ...(c2pa === undefined ? {} : { c2pa }),
  });

  return { files, bucket, user, server };
}

describe("supabase-storage URLs", () => {
  it("round-trips a path with spaces", () => {
    const url = aiFileUrl({
      bucket: "ai-files",
      path: "o1/u1/f1/report one.pdf",
    });

    expect(url).toBe("supabase-storage://ai-files/o1/u1/f1/report%20one.pdf");
    expect(parseAiFileUrl(url)).toEqual({
      bucket: "ai-files",
      path: "o1/u1/f1/report one.pdf",
    });
  });

  it("rejects other schemes and empty paths", () => {
    expect(parseAiFileUrl("https://example.com/a")).toBeUndefined();
    expect(parseAiFileUrl("supabase-storage://ai-files")).toBeUndefined();
    expect(parseAiFileUrl("not a url")).toBeUndefined();
  });
});

describe("createAiFiles", () => {
  it("reserves a file, then returns a signed upload URL for its path", async () => {
    const { files, bucket, user } = setup(() => fileRow({ status: "pending" }));

    const upload = await files.files.upload({
      organizationId: "o1",
      file: {
        filename: "report one.pdf",
        mediaType: "application/pdf",
        size: 4,
        chatId: "c1",
      },
    });

    expect(upload.ok && upload.data.signedUrl).toBe(
      "https://up/o1/u1/f1/report one.pdf",
    );
    expect(user).toHaveBeenCalledWith("better_supabase", "reserve_ai_file", {
      tenant: "o1",
      filename: "report one.pdf",
      media_type: "application/pdf",
      byte_size: 4,
      chat_id: "c1",
      project_id: undefined,
    });
    expect(bucket.calls).toEqual(["upload-url:o1/u1/f1/report one.pdf"]);
  });

  it("resolves a URL through the caller's access and reads its bytes", async () => {
    const { files, user } = setup((fn) =>
      fn === "get_ai_file_by_path" ? fileRow() : null,
    );

    const resolved = await files.files.resolve(aiFileUrl(fileRow()));

    expect(resolved.ok && resolved.data.id).toBe("f1");
    expect(user).toHaveBeenCalledWith(
      "better_supabase",
      "get_ai_file_by_path",
      { bucket: "ai-files", path: "o1/u1/f1/report one.pdf" },
    );

    const read = await files.files.read(resolved.ok ? resolved.data : "f1");

    expect(read.ok && [...read.data.data]).toEqual([1, 2, 3, 4]);
  });

  it("fails with not_found for a file the caller can't see", async () => {
    const { files } = setup(() => null);
    const result = await files.files.get("f9");

    expect(result.ok ? undefined : result.error.kind).toBe("not_found");

    const bad = await files.files.resolve("https://example.com/x");

    expect(bad.ok ? undefined : bad.error.hint).toBe("AI_FILE_URL");
  });

  it("won't sign or read a pending file, or one over maxBytes", async () => {
    const pending = setup(() => fileRow({ status: "pending" }));
    const signed = await pending.files.files.sign("f1");

    expect(signed.ok ? undefined : signed.error.hint).toBe("AI_FILE_NOT_READY");

    const large = setup(() => fileRow({ byte_size: 10 }), 5);
    const read = await large.files.files.read("f1");

    expect(read.ok ? undefined : read.error.hint).toBe("AI_FILE_TOO_LARGE");

    const lying = setup(() => fileRow({ byte_size: 1 }), 2);
    const big = await lying.files.files.read("f1");

    expect(big.ok ? undefined : big.error.hint).toBe("AI_FILE_TOO_LARGE");
  });

  it("removes the object the delete hands back", async () => {
    const { files, bucket } = setup(() => ({
      bucket: "ai-files",
      path: "o1/u1/f1/a.pdf",
    }));

    const removed = await files.files.remove("f1");

    expect(removed.ok && removed.data).toBe(true);
    expect(bucket.calls).toEqual(["remove:o1/u1/f1/a.pdf"]);

    const none = setup(() => null);
    const nothing = await none.files.files.remove("f1");

    expect(nothing.ok && nothing.data).toBe(false);
  });

  it("stores a generated file as the service role and uploads it", async () => {
    const { files, bucket, server } = setup(() =>
      fileRow({
        source: "generated",
        filename: "a.png",
        path: "o1/u1/f1/a.png",
      }),
    );

    const stored = await files.files.store({
      organizationId: "o1",
      file: {
        ownerId: "u1",
        filename: "a.png",
        mediaType: "image/png",
        data: new Uint8Array([1, 2]),
      },
    });

    expect(stored.ok && stored.data.source).toBe("generated");
    expect(server.mock.calls[0]?.[2]).toMatchObject({
      owner: "u1",
      byte_size: 2,
      source: "generated",
    });
    expect(bucket.calls).toEqual(["put:o1/u1/f1/a.png"]);
  });

  it("deletes the record when the generated file fails to upload", async () => {
    const bucket = fakeBucket();

    const storage: AiFileStorage = {
      from: () => ({
        ...bucket,
        upload: () =>
          Promise.resolve({ data: null, error: { message: "full" } }),
      }),
    };

    const server = vi.fn((_schema: string, fn: string) =>
      Promise.resolve(fn === "store_ai_file" ? fileRow() : true),
    );

    const files = createAiFiles({
      transport: { call: server },
      service: { call: server },
      storage,
    });

    const stored = await files.files.store({
      organizationId: "o1",
      file: {
        ownerId: "u1",
        filename: "a.png",
        mediaType: "image/png",
        data: new Blob([new Uint8Array([1])]),
      },
    });

    expect(stored.ok).toBe(false);
    expect(server.mock.calls.map((call) => call[1])).toEqual([
      "store_ai_file",
      "delete_ai_file",
    ]);
  });

  it("confirms and lists files", async () => {
    const { files, user } = setup((fn) =>
      fn === "list_ai_files" ? [fileRow()] : fileRow(),
    );

    const confirmed = await files.files.confirm({
      fileId: "f1",
      sha256: "abc",
    });

    expect(confirmed.ok && confirmed.data.status).toBe("ready");
    expect(user).toHaveBeenLastCalledWith(
      "better_supabase",
      "confirm_ai_file",
      { file_id: "f1", sha256: "abc" },
    );

    const listed = await files.files.list("c1");

    expect(listed.ok && listed.data.map((file) => file.id)).toEqual(["f1"]);
  });

  it("claims a pending upload before it confirms it", async () => {
    const bucket = fakeBucket();
    const claimed: string[] = [];
    let status = "pending";

    const user = vi.fn((_schema: string, fn: string) =>
      Promise.resolve(
        fn === "confirm_ai_file" ? fileRow() : fileRow({ status }),
      ),
    );

    const files = createAiFiles({
      transport: { call: user },
      storage: {
        from: () => bucket,
        claimSignedUpload: (name, path) => {
          claimed.push(`${name}/${path}`);

          return Promise.resolve(
            path.endsWith("taken.pdf")
              ? {
                  data: null,
                  error: {
                    name: "StorageApiError",
                    message: "The object belongs to another user",
                    status: 403,
                    statusCode: "403",
                    code: "AccessDenied",
                  },
                }
              : { data: { path }, error: null },
          );
        },
      },
    });

    expect((await files.files.confirm({ fileId: "f1" }).orThrow()).status).toBe(
      "ready",
    );
    expect(claimed).toEqual(["ai-files/o1/u1/f1/report one.pdf"]);
    expect(user.mock.calls.map((call) => call[1])).toEqual([
      "get_ai_file",
      "confirm_ai_file",
    ]);

    status = "ready";
    await files.files.confirm({ fileId: "f1" }).orThrow();

    expect(claimed).toHaveLength(1);

    const taken = createAiFiles({
      transport: {
        call: () =>
          Promise.resolve(
            fileRow({ status: "pending", path: "o1/u1/f2/taken.pdf" }),
          ),
      },
      storage: {
        from: () => bucket,
        claimSignedUpload: () =>
          Promise.resolve({
            data: null,
            error: {
              name: "StorageApiError",
              message: "Object not found",
              status: 400,
              statusCode: "404",
              code: "NoSuchKey",
            },
          }),
      },
    });

    expect(await taken.files.confirm({ fileId: "f2" })).toMatchObject({
      ok: false,
      error: { kind: "not_found", hint: "AI_FILE_NOT_UPLOADED" },
    });
  });

  it("lists provider references that expire soon", async () => {
    const { files } = setup(() => [
      { file_id: "f1", provider: "openai", reference: "r", expires_at: AT },
    ]);

    const expiring = await files.providerFiles.expiring({
      horizon: "1 day",
      batch: 10,
    });

    expect(expiring.ok && expiring.data[0]?.reference).toBe("r");
  });

  it("rolls back, removes and resolves suggestions on documents", async () => {
    const suggestion = {
      id: "s1",
      document_id: "d1",
      version: 2,
      original_text: "a",
      suggested_text: "b",
      description: "shorter",
      created_by: "u1",
      created_at: AT,
      resolved_at: AT,
      accepted: true,
    };

    const { files, user } = setup((fn) => {
      switch (fn) {
        case "delete_ai_document": {
          return true;
        }

        case "suggest_ai_document_edit":
        case "resolve_ai_suggestion": {
          return suggestion;
        }

        default: {
          return documentRow;
        }
      }
    });

    const rolled = await files.documents.rollback({
      documentId: "d1",
      version: 1,
    });

    expect(rolled.ok && rolled.data.version).toBe(2);
    expect(user).toHaveBeenLastCalledWith(
      "better_supabase",
      "rollback_ai_document",
      { document_id: "d1", version: 1 },
    );

    const removed = await files.documents.remove("d1");

    expect(removed.ok && removed.data).toBe(true);

    const suggested = await files.documents.suggest({
      documentId: "d1",
      suggestion: { originalText: "a", suggestedText: "b" },
    });

    expect(suggested.ok && suggested.data.suggestedText).toBe("b");

    const resolved = await files.documents.resolve({
      suggestionId: "s1",
      accepted: true,
    });

    expect(resolved.ok && resolved.data.accepted).toBe(true);
  });

  it("purges records, then their objects per bucket", async () => {
    const { files, bucket } = setup(() => [
      { bucket: "ai-files", path: "a" },
      { bucket: "ai-files", path: "b" },
    ]);

    const purged = await files.files.purge({ batch: 10 });

    expect(purged.ok && purged.data).toBe(2);
    expect(bucket.calls).toEqual(["remove:a,b"]);
  });

  it("reads and writes provider file references", async () => {
    const { files, server } = setup((fn) =>
      fn === "get_ai_provider_file"
        ? {
            file_id: "f1",
            provider: "openai",
            reference: "file-abc",
            expires_at: AT,
          }
        : true,
    );

    const cached = await files.providerFiles.get({
      fileId: "f1",
      provider: "openai",
    });

    expect(cached.ok && cached.data?.reference).toBe("file-abc");

    await files.providerFiles.upsert({
      fileId: "f1",
      provider: "openai",
      reference: "file-abc",
      expiresAt: Temporal.Instant.from(AT),
    });

    expect(server).toHaveBeenLastCalledWith(
      "better_supabase",
      "set_ai_provider_file",
      {
        file_id: "f1",
        provider: "openai",
        reference: "file-abc",
        expires_at: "2026-01-01T00:00:00Z",
      },
    );
  });

  it("versions documents and maps their rows", async () => {
    const { files, user } = setup((fn) => {
      switch (fn) {
        case "get_ai_document": {
          return { ...documentRow, content: "let a = 1", storage_path: null };
        }

        case "list_ai_document_versions": {
          return [
            {
              document_id: "d1",
              version: 2,
              content: "let a = 1",
              storage_path: null,
              created_by_message_id: "m1",
              created_by: "u1",
              created_at: AT,
            },
          ];
        }

        case "list_ai_suggestions": {
          return [
            {
              id: "s1",
              document_id: "d1",
              version: 2,
              original_text: "a",
              suggested_text: "b",
              description: null,
              created_by: "u1",
              created_at: AT,
              resolved_at: null,
              accepted: null,
            },
          ];
        }

        default: {
          return documentRow;
        }
      }
    });

    const doc = await files.documents.get("d1");

    expect(doc.ok && doc.data.content).toBe("let a = 1");
    expect(doc.ok && doc.data.kind).toBe("code");

    await files.documents.update({
      documentId: "d1",
      edit: { content: "x", expectedVersion: 2 },
    });

    expect(user).toHaveBeenLastCalledWith(
      "better_supabase",
      "update_ai_document",
      expect.objectContaining({ content: "x", expected_version: 2 }),
    );

    const versions = await files.documents.versions("d1");

    expect(versions.ok && versions.data[0]?.messageId).toBe("m1");

    const suggestions = await files.documents.suggestions({ documentId: "d1" });

    expect(suggestions.ok && suggestions.data[0]?.accepted).toBeUndefined();
  });

  it("creates a document for an owner through the service role", async () => {
    const { files, user, server } = setup(() => documentRow);
    await files.documents.create({
      organizationId: "o1",
      document: { kind: "text", title: "Notes", ownerId: "u1" },
    });

    expect(user).not.toHaveBeenCalled();
    expect(server.mock.calls[0]?.[1]).toBe("create_ai_document");
  });

  it("signs the storage URLs of file parts it may read", async () => {
    const { files } = setup((fn, args) =>
      fn === "get_ai_file_by_path" && args["path"] === "o1/u1/f1/report one.pdf"
        ? fileRow()
        : null,
    );

    const own = aiFileUrl(fileRow());
    const other = "supabase-storage://ai-files/o2/u2/f2/x.pdf";

    const [message] = await files.sign([
      {
        id: "m1",
        role: "user",
        parts: [
          { type: "text", text: "see" },
          { type: "file", mediaType: "application/pdf", url: own },
          { type: "file", mediaType: "application/pdf", url: other },
          { type: "file", mediaType: "image/png", url: "https://cdn/x.png" },
        ],
      },
    ]);

    const urls = message?.parts.map((part) =>
      part.type === "file" ? part.url : part.type,
    );

    expect(urls).toEqual([
      "text",
      "https://get/o1/u1/f1/report one.pdf",
      other,
      "https://cdn/x.png",
    ]);
  });

  it("returns messages untouched without storage URLs", async () => {
    const { files } = setup(() => null);

    const messages = [
      {
        id: "m1",
        role: "user" as const,
        parts: [{ type: "text" as const, text: "hi" }],
      },
    ];

    expect(await files.sign(messages)).toBe(messages);
  });
});

describe("createAiFiles provenance", () => {
  const reader = (
    read: C2paReader["read"],
  ): C2paReader & { readonly seen: Uint8Array[] } => {
    const seen: Uint8Array[] = [];

    return {
      apiVersion: 1,
      name: "fake",
      seen,
      read: (input) => {
        seen.push(input.bytes);

        return read(input);
      },
    };
  };

  it("reads C2PA on confirm and records it through the service role", async () => {
    const c2pa = reader(async () => ({
      actions: [
        {
          action: "c2pa.created",
          digitalSourceType: TRAINED_ALGORITHMIC_MEDIA,
        },
      ],
      ingredients: [],
      valid: true,
      validationErrors: [],
    }));

    const { files, server } = setup(
      (fn, args) =>
        fn === "set_ai_file_provenance"
          ? fileRow({
              ai_generated: args["ai_generated"],
              digital_source_type: args["digital_source_type"],
              c2pa_status: args["c2pa_status"],
            })
          : fileRow(),
      undefined,
      c2pa,
    );

    const file = await files.files.confirm({ fileId: "f1" }).orThrow();

    expect(c2pa.seen).toHaveLength(1);
    expect(server).toHaveBeenCalledWith(
      "better_supabase",
      "set_ai_file_provenance",
      {
        file_id: "f1",
        ai_generated: true,
        digital_source_type: TRAINED_ALGORITHMIC_MEDIA,
        c2pa_status: "valid",
      },
    );
    expect([file.aiGenerated, file.digitalSourceType, file.c2paStatus]).toEqual(
      [true, TRAINED_ALGORITHMIC_MEDIA, "valid"],
    );
  });

  it("records a trusted signer as trusted", async () => {
    const c2pa = reader(async () => ({
      actions: [{ action: "c2pa.created" }],
      ingredients: [],
      valid: true,
      trusted: true,
      validationErrors: [],
    }));

    const { files, server } = setup(() => fileRow(), undefined, c2pa);
    await files.files.confirm({ fileId: "f1" }).orThrow();

    expect(server).toHaveBeenCalledWith(
      "better_supabase",
      "set_ai_file_provenance",
      {
        file_id: "f1",
        ai_generated: false,
        digital_source_type: null,
        c2pa_status: "trusted",
      },
    );
  });

  it("keeps the source type of an invalid manifest out", async () => {
    const c2pa = reader(async () => ({
      actions: [
        {
          action: "c2pa.created",
          digitalSourceType: TRAINED_ALGORITHMIC_MEDIA,
        },
      ],
      ingredients: [],
      valid: false,
      validationErrors: ["assertion.dataHash.mismatch"],
    }));

    const { files, server } = setup(() => fileRow(), undefined, c2pa);
    await files.files.confirm({ fileId: "f1" }).orThrow();

    expect(server).toHaveBeenCalledWith(
      "better_supabase",
      "set_ai_file_provenance",
      {
        file_id: "f1",
        ai_generated: true,
        digital_source_type: null,
        c2pa_status: "invalid",
      },
    );
  });

  it("fails confirm when the reader fails, and skips a file already read", async () => {
    const failing = reader(() => Promise.reject(new Error("boom")));
    const first = setup(() => fileRow(), undefined, failing);
    const result = await first.files.files.confirm({ fileId: "f1" });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "C2PA_READER_FAILED",
    );

    const unused = reader(() => Promise.resolve(undefined));

    const second = setup(
      () => fileRow({ c2pa_status: "absent" }),
      undefined,
      unused,
    );

    const read = await second.files.files.confirm({ fileId: "f1" }).orThrow();

    expect(read.c2paStatus).toBe("absent");
    expect(unused.seen).toEqual([]);
  });

  it("refuses a reader with another apiVersion", () => {
    expect(() =>
      setup(() => null, undefined, {
        // SAFETY: the test passes a reader of a version the type rejects.
        apiVersion: 2 as 1,
        name: "future",
        read: () => Promise.resolve(undefined),
      }),
    ).toThrow(/targets C2PA reader API 2/);
  });

  it("marks a file generated with the IPTC source type", async () => {
    const { files, server } = setup((_fn, args) =>
      fileRow({
        ai_generated: args["ai_generated"],
        digital_source_type: args["digital_source_type"],
      }),
    );

    const file = await files.files.markGenerated({ fileId: "f1" }).orThrow();

    expect(server).toHaveBeenCalledWith(
      "better_supabase",
      "set_ai_file_provenance",
      {
        file_id: "f1",
        ai_generated: true,
        digital_source_type: TRAINED_ALGORITHMIC_MEDIA,
        c2pa_status: null,
      },
    );
    expect(file.aiGenerated).toBe(true);

    const bad = await files.files.markGenerated({
      fileId: "f1",
      digitalSourceType: "ai",
    });

    expect(bad.ok ? undefined : bad.error.hint).toBe("AI_FILE_SOURCE_TYPE");
  });
});
