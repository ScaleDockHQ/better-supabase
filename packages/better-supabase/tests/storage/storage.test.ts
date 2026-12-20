import { createClient } from "@supabase/supabase-js";
import { Temporal as Polyfill } from "temporal-polyfill";
import { describe, expect, expectTypeOf, it, onTestFinished, vi } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type {
  StorageApi,
  StorageClient,
  StoragePath,
  StorageResponse,
} from "../../src/storage/index.ts";

import { membershipsExtension } from "../../src/blocks/memberships/index.ts";
import { createSupabase } from "../../src/core/define.ts";
import { dbError, DbException } from "../../src/core/errors.ts";
import { err, ok } from "../../src/core/result.ts";
import { provideTemporal } from "../../src/core/temporal.ts";
import {
  defineBucket,
  fromStorageError,
  parseSize,
  TTL,
} from "../../src/storage/index.ts";
import { fakeStorage, storageError } from "../fixtures/fake-storage.ts";
import { schema } from "../fixtures/generated-camel.ts";

const SQL = {
  idsWith: "authz.ids_{scope}({permission})",
  isPlatform: "authz.is_platform({permission})",
};

const logos = defineBucket({
  id: "customer-logos",
  path: "{organizationId}/{customerId}/logo/{version}.webp",
  policy: "tenant",
  fileSizeLimit: "5MiB",
  allowedMimeTypes: ["image/png", "image/*"],
});

describe("defineBucket", () => {
  it("builds, matches and prefixes paths", () => {
    const built = logos.path({
      organizationId: "o1",
      customerId: "c1",
      version: 3,
    });

    expect(built).toEqual({ ok: true, data: "o1/c1/logo/3.webp", error: null });

    const path = built.data!;

    expect(logos.match(path)).toEqual({
      organizationId: "o1",
      customerId: "c1",
      version: "3",
    });
    expect(logos.match("o1/c1/logo/3.png")).toBeNull();
    expect(logos.match("o1/c1/extra/logo/3.webp")).toBeNull();
    expect(logos.prefix({ organizationId: "o1" })).toBe("o1");
    expect(
      logos.prefix({ organizationId: "o1", customerId: "c1", version: "x" }),
    ).toBe("o1/c1/logo");
    expect(logos.params).toEqual(["organizationId", "customerId", "version"]);
  });

  it("returns an error for unsafe segment values instead of throwing", () => {
    for (const customerId of ["", "..", "a/b", "a\u0000b", "naïve"]) {
      expect(
        logos.path({ organizationId: "o1", customerId, version: 1 }),
      ).toMatchObject({
        ok: false,
        data: null,
        error: { kind: "invalid_input" },
      });
    }
  });

  it("checks size and type", () => {
    expect(logos.check({ size: 5 * 1024 * 1024 + 1 })).toMatchObject({
      kind: "invalid_input",
      status: 413,
      message: "File is larger than 5MiB",
    });
    expect(logos.check({ type: "text/plain" })).toMatchObject({ status: 415 });
    expect(
      logos.check({ size: 10, type: "image/webp; charset=binary" }),
    ).toBeUndefined();
  });

  it("generates idempotent SQL with tenant policies", () => {
    const sql = logos.sql();

    expect(sql).toContain(
      "values ('customer-logos', 'customer-logos', false, 5242880, array['image/png', 'image/*'])",
    );
    expect(sql).toContain(
      'drop policy if exists "bsb_customer_logos_insert" on storage.objects;',
    );

    const tenant =
      "(coalesce((select auth.jwt()) ->> 'tenant_id', (select auth.jwt()) -> 'app_metadata' ->> 'tenant_id'))";

    expect(sql).toContain(
      `with check (bucket_id = 'customer-logos' and name collate "C" >= (${tenant} || '/') and name collate "C" < (${tenant} || '0') and split_part(name, '/', 1) = ${tenant} and name ~ '^[^/]+/[^/]+/logo/[^/]+\\.webp$')`,
    );

    const owner = defineBucket({
      id: "avatars",
      path: "users/{userId}/{file}",
      policy: "owner",
    }).sql();

    expect(owner).toContain(
      "split_part(name, '/', 2) = (select auth.uid())::text",
    );
    expect(owner).not.toContain('collate "C"');

    const ownerFirst = defineBucket({
      id: "drafts",
      path: "{userId}/{file}",
      policy: "owner",
    }).sql();

    expect(ownerFirst).toContain(
      `name collate "C" >= ((select auth.uid())::text || '/') and name collate "C" < ((select auth.uid())::text || '0') and split_part(name, '/', 1) = (select auth.uid())::text`,
    );

    const open = defineBucket({
      id: "public",
      path: "{file}",
      policy: "public",
      public: true,
    }).sql();

    expect(open).not.toContain("for select");
    expect(open).toContain("a select policy would also let anyone list them");
    expect(open).not.toContain("for insert");

    const readable = defineBucket({
      id: "readable",
      path: "{file}",
      policy: "public",
    }).sql();

    expect(readable).toContain(
      "for select to anon, authenticated\n  using (bucket_id = 'readable')",
    );
  });

  it("writes config.toml and detects drift", () => {
    expect(logos.toml()).toBe(
      '[storage.buckets.customer-logos]\npublic = false\nfile_size_limit = "5MiB"\nallowed_mime_types = ["image/png", "image/*"]\n',
    );
    expect(
      logos.drift({
        public: false,
        fileSizeLimit: 5_242_880,
        allowedMimeTypes: ["image/*", "image/png"],
      }),
    ).toEqual([]);
    expect(
      logos
        .drift({ public: true, fileSizeLimit: null, allowedMimeTypes: null })
        .map((drift) => drift.field),
    ).toEqual(["public", "fileSizeLimit", "allowedMimeTypes"]);
    expect(logos.drift(undefined)[0]?.field).toBe("missing");
  });

  it("compiles sql-template policies with list split from read", () => {
    const files = defineBucket({
      id: "organization-files",
      path: "{organizationId}/{file}",
      policy: {
        access: {
          read: "files.read",
          list: "files.list",
          write: "files.write",
        },
        scope: "organization",
        sql: SQL,
      },
    });

    const sql = files.sql();

    const ids = (key: string) =>
      `split_part(name, '/', 1) in (select t.id::text from authz.ids_organization('${key}') as t(id))`;

    const listing =
      "storage.allow_any_operation(array['object.list', 'object.list_v2', 's3.object.list'])";

    expect(sql).toContain(
      `create policy "bsb_organization_files_select" on storage.objects for select to authenticated\n  using (bucket_id = 'organization-files' and not ${listing} and ${ids("files.read")});`,
    );
    expect(sql).toContain(
      `create policy "bsb_organization_files_list" on storage.objects for select to authenticated\n  using (bucket_id = 'organization-files' and ${listing} and ${ids("files.list")});`,
    );
    expect(sql).toContain(
      `with check (bucket_id = 'organization-files' and ${ids("files.write")} and name ~`,
    );
    expect(sql).toContain(
      `for delete to authenticated\n  using (bucket_id = 'organization-files' and ${ids("files.write")});`,
    );
    expect(sql).not.toMatch(/service_role|anon/);

    const global = defineBucket({
      id: "docs",
      path: "{file}",
      policy: {
        access: {
          read: "docs.read",
          write: "docs.write",
          delete: "docs.delete",
        },
        scope: "platform",
        sql: SQL,
      },
    }).sql();

    expect(global).toContain(
      `using (bucket_id = 'docs' and (select authz.is_platform('docs.read')));`,
    );
    expect(global).toContain(`(select authz.is_platform('docs.delete'))`);
    expect(global).toContain('drop policy if exists "bsb_docs_list"');
    expect(global).not.toContain("allow_any_operation");
    expect(global).not.toContain("service_role");
  });

  it("refuses access policies it cannot compile", () => {
    const bucket = (
      read: string,
      scope = "organization",
      path = "{organizationId}/{file}",
      sql: typeof SQL | null = SQL,
    ) =>
      defineBucket({
        id: "x",
        path,
        policy: {
          access: { read, write: "x.write" },
          scope,
          ...(sql ? { sql } : {}),
        },
      });

    expect(() => bucket("")).toThrow(/empty/);
    expect(() => bucket("x.read", "organization; drop")).toThrow(
      /invalid scope/,
    );
    expect(() => bucket("x.read", "organization", "{file}")).toThrow(
      /whole path segment/,
    );
    expect(() => bucket("x.read", "organization", undefined, null)).toThrow(
      /needs sql templates/,
    );
  });

  it("rejects policies that cannot be enforced", () => {
    expect(() =>
      defineBucket({
        id: "x",
        path: "organization-{organizationId}/{file}",
        policy: "tenant",
      }),
    ).toThrow(/whole path segment/);
    expect(() =>
      defineBucket({ id: "x", path: "{a}{b}", policy: "none" }),
    ).toThrow(/adjacent/);
    expect(() => defineBucket({ id: "x", path: "/{a}" })).toThrow(
      /empty segment/,
    );
  });
});

describe("storage helpers", () => {
  it("parses sizes", () => {
    expect(parseSize("5MiB")).toBe(5_242_880);
    expect(parseSize("500KB")).toBe(500_000);
    expect(parseSize(12)).toBe(12);
    expect(() => parseSize("lots")).toThrow('Invalid size "lots"');
  });

  it("maps Storage errors", () => {
    expect(
      fromStorageError({
        name: "StorageApiError",
        message: "new row violates row-level security policy",
        status: 400,
        statusCode: "403",
      }).kind,
    ).toBe("forbidden");
    expect(
      fromStorageError({
        name: "StorageApiError",
        message: "The resource already exists",
        status: 400,
        statusCode: "409",
      }).kind,
    ).toBe("conflict");
    expect(
      fromStorageError({
        name: "StorageApiError",
        message: "Object not found",
        status: 400,
        statusCode: "404",
      }).kind,
    ).toBe("not_found");
    expect(
      fromStorageError({
        name: "StorageApiError",
        message: "Payload too large",
        status: 413,
        statusCode: "413",
      }),
    ).toMatchObject({ kind: "invalid_input", status: 413 });
    expect(
      fromStorageError({ name: "StorageUnknownError", message: "fetch failed" })
        .kind,
    ).toBe("network");
  });
});

describe("renderUrl", () => {
  const URL_BASE = "https://abcdefghijklmnopqrst.supabase.co";

  const client = (fetch: typeof globalThis.fetch) =>
    createClient(URL_BASE, "sb_publishable_test", {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch },
    });

  const transform = {
    width: 320,
    height: 200,
    resize: "cover",
    quality: 70,
  } as const;

  it("builds a /render/image/public URL for public buckets without a request", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>();

    const avatars = defineBucket({
      id: "avatars",
      path: "{userId}/{file}",
      public: true,
      policy: "public",
    }).connect(client(fetch));

    const url = await avatars
      .renderUrl({ userId: "u1", file: "me.webp" }, transform)
      .orThrow();

    expect(fetch).not.toHaveBeenCalled();

    const parsed = new URL(url);

    expect(parsed.pathname).toBe(
      "/storage/v1/render/image/public/avatars/u1/me.webp",
    );
    expect(Object.fromEntries(parsed.searchParams)).toEqual({
      width: "320",
      height: "200",
      resize: "cover",
      quality: "70",
    });
  });

  it("signs a /render/image/sign URL for private buckets", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json({
        signedURL:
          "/render/image/sign/customer-logos/o1/c1/logo/3.webp?token=t0k",
      }),
    );

    const url = await logos
      .connect(client(fetch))
      .renderUrl("o1/c1/logo/3.webp", transform, { ttl: "day" })
      .orThrow();

    const [input, init] = fetch.mock.calls[0]!;

    expect(String(input)).toBe(
      `${URL_BASE}/storage/v1/object/sign/customer-logos/o1/c1/logo/3.webp`,
    );
    expect(JSON.parse(String(init?.body))).toEqual({
      expiresIn: 86_400,
      transform,
    });
    expect(url).toBe(
      `${URL_BASE}/storage/v1/render/image/sign/customer-logos/o1/c1/logo/3.webp?token=t0k`,
    );
  });

  const photos = defineBucket({
    id: "photos",
    path: "{userId}/{file}",
    public: true,
    variants: {
      thumb: { width: 96, height: 96, resize: "cover" },
      wide: { width: 1200, height: 630 },
    },
  });

  it("renders a named variant and serves a resized download", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>();
    const storage = photos.connect(client(fetch));

    const thumb = new URL(
      await storage
        .renderUrl({ userId: "u1", file: "a.png" }, "thumb")
        .orThrow(),
    );

    expect(thumb.pathname).toBe(
      "/storage/v1/render/image/public/photos/u1/a.png",
    );
    expect(Object.fromEntries(thumb.searchParams)).toEqual({
      width: "96",
      height: "96",
      resize: "cover",
    });

    const wide = new URL(
      await storage
        .renderUrl("u1/a.png", "wide", { download: "share.png" })
        .orThrow(),
    );

    expect(wide.searchParams.get("download")).toBe("share.png");
    expect(wide.searchParams.get("height")).toBe("630");

    const viaPublicUrl = storage.publicUrl("u1/a.png", { transform: "thumb" });

    expect(viaPublicUrl.data).toBe(thumb.toString());
    expect(fetch).not.toHaveBeenCalled();
  });

  it("signs a variant for private buckets and rejects unknown names", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>(async () =>
      Response.json({
        signedURL: "/render/image/sign/private/u1/a.png?token=t",
      }),
    );

    const storage = defineBucket({
      id: "private",
      path: "{userId}/{file}",
      variants: { thumb: { width: 64, height: 64 } },
    }).connect(client(fetch));

    await storage.signedUrl("u1/a.png", { transform: "thumb" }).orThrow();

    expect(JSON.parse(String(fetch.mock.calls[0]![1]?.body))).toMatchObject({
      transform: { width: 64, height: 64 },
    });

    // @ts-expect-error -- "huge" is not a variant of the bucket
    const unknown = await storage.renderUrl("u1/a.png", "huge");

    expect(unknown.error).toMatchObject({
      kind: "invalid_input",
      message: 'Bucket "private" has no image variant "huge"',
    });
  });

  it("refuses variants Storage would reject", () => {
    expect(() =>
      defineBucket({
        id: "bad",
        path: "{file}",
        variants: { big: { width: 4000 } },
      }),
    ).toThrow('variant "big" needs a width and height from 1 to 2500');
    expect(() =>
      defineBucket({
        id: "bad",
        path: "{file}",
        variants: { blurry: { width: 10, quality: 5 } },
      }),
    ).toThrow('variant "blurry" needs a quality from 20 to 100');
  });
});

describe("StoragePath", () => {
  it("brands paths with the bucket id", () => {
    const built = logos.path({
      organizationId: "o1",
      customerId: "c1",
      version: 1,
    });

    expectTypeOf(built).toEqualTypeOf<Result<StoragePath<"customer-logos">>>();

    const path = built.data!;

    expectTypeOf(path).toEqualTypeOf<StoragePath<"customer-logos">>();
    expectTypeOf(path).toExtend<string>();

    const bucket = logos.connect({} as never);

    type Target = Parameters<typeof bucket.exists>[0];

    expectTypeOf(path).toExtend<Target>();
    expectTypeOf("o1/c1/logo/1.webp").toExtend<Target>();

    const avatar = "" as StoragePath<"avatars">;

    const wrongBucket = () =>
      // @ts-expect-error a path from another bucket
      bucket.exists(avatar);

    expectTypeOf(wrongBucket).toBeFunction();
  });
});

describe("defineBucket options", () => {
  it("compiles tenant policies from a SQL expression or one claim", () => {
    const fromSql = defineBucket({
      id: "a",
      path: "{teamId}/{file}",
      policy: "tenant",
      tenant: { param: "teamId", sql: "(select private.team_id())" },
    }).sql();

    expect(fromSql).toContain(
      "split_part(name, '/', 1) = ((select private.team_id()))",
    );

    const fromClaim = defineBucket({
      id: "b",
      path: "x/{organizationId}/{file}",
      policy: "tenant",
      tenant: { claim: "app_metadata.organization" },
    }).sql();

    expect(fromClaim).toContain(
      "split_part(name, '/', 2) = ((select auth.jwt()) -> 'app_metadata' ->> 'organization')",
    );
  });

  it("reports the owner placeholder", () => {
    const custom = defineBucket({
      id: "a",
      path: "{memberId}/{file}",
      policy: "owner",
      owner: { param: "memberId" },
    });

    expect(custom.owner).toBe("memberId");
    expect(custom.sql()).toContain(
      "split_part(name, '/', 1) = (select auth.uid())::text",
    );
    expect(
      defineBucket({ id: "b", path: "{organizationId}/{userId}/{f}" }).owner,
    ).toBe("userId");
    expect(
      defineBucket({ id: "c", path: "{organizationId}/{f}" }).owner,
    ).toBeUndefined();
  });

  it("uses an explicit access segment", () => {
    const sql = defineBucket({
      id: "a",
      path: "files/{teamId}/{file}",
      policy: {
        access: { read: "f.read", write: "f.write" },
        scope: "team",
        segment: 2,
        sql: SQL,
      },
    }).sql();

    expect(sql).toContain(
      `split_part(name, '/', 2) in (select t.id::text from authz.ids_team('f.read') as t(id))`,
    );
  });

  it("rejects an unknown policy", () => {
    expect(() =>
      defineBucket({ id: "a", path: "{f}", policy: "everyone" as never }),
    ).toThrow('defineBucket: unknown policy "everyone"');
  });

  it("writes SQL and TOML without limits or policies", () => {
    const plain = defineBucket({ id: "plain", path: "{file}" });

    expect(plain.policy).toBe("none");
    expect(plain.public).toBe(false);
    expect(plain.sql()).toContain(
      "values ('plain', 'plain', false, null, null)",
    );
    expect(plain.sql()).not.toContain("create policy");
    expect(plain.toml()).toBe("[storage.buckets.plain]\npublic = false\n");
    expect(plain.check({ size: 10 ** 12, type: "any/thing" })).toBeUndefined();
    expect(
      plain.drift({
        public: false,
        fileSizeLimit: null,
        allowedMimeTypes: null,
      }),
    ).toEqual([]);
    expect(plain.drift({ public: false })).toEqual([]);
  });

  it("labels numeric size limits in TOML and errors", () => {
    const toml = (fileSizeLimit: number) =>
      defineBucket({ id: "a", path: "{f}", fileSizeLimit }).toml();

    expect(toml(1024)).toContain('file_size_limit = "1KiB"');
    expect(toml(2 * 1024 ** 3)).toContain('file_size_limit = "2GiB"');
    expect(toml(1000)).toContain('file_size_limit = "1000B"');
    expect(
      defineBucket({ id: "a", path: "{f}", fileSizeLimit: 1500 }).check({
        size: 1501,
      })?.message,
    ).toBe("File is larger than 1500B");
  });

  it("matches exact MIME types case-insensitively", () => {
    const text = defineBucket({
      id: "a",
      path: "{f}",
      allowedMimeTypes: ["text/plain"],
    });

    expect(text.check({ type: "TEXT/PLAIN" })).toBeUndefined();
    expect(text.check({ type: "text/plainer" })).toMatchObject({
      status: 415,
      message: "File type text/plainer is not allowed",
    });
    expect(text.check({ type: "" })).toBeUndefined();
  });
});

describe("parseSize", () => {
  it("parses decimals, bare bytes and every unit", () => {
    expect(parseSize("1.5KiB")).toBe(1536);
    expect(parseSize(" 100 ")).toBe(100);
    expect(parseSize("2gb")).toBe(2_000_000_000);
    expect(parseSize("1GiB")).toBe(1024 ** 3);
    expect(parseSize("3B")).toBe(3);
  });

  it("rejects unknown units", () => {
    expect(() => parseSize("5XB")).toThrow('Invalid size "5XB"');
    expect(() => parseSize("")).toThrow(TypeError);
  });
});

describe("fromStorageError", () => {
  it("passes DbErrors through and unwraps DbExceptions", () => {
    const error = dbError("conflict", "taken");

    expect(fromStorageError(error)).toBe(error);
    expect(fromStorageError(new DbException(error))).toBe(error);
  });

  it("maps non-objects and aborts", () => {
    expect(fromStorageError("boom")).toMatchObject({
      kind: "unexpected",
      message: "boom",
    });
    expect(fromStorageError(null).kind).toBe("unexpected");
    expect(
      fromStorageError(new DOMException("stopped", "AbortError")),
    ).toMatchObject({ kind: "aborted", message: "stopped" });
  });

  it.each([
    [{ statusCode: "400" }, "invalid_request"],
    [{ statusCode: "401" }, "unauthorized"],
    [{ statusCode: "403" }, "forbidden"],
    [{ status: 404, statusCode: "NoSuchKey" }, "not_found"],
    [{ status: 409 }, "conflict"],
    [{ statusCode: "415" }, "invalid_input"],
    [{ statusCode: "408" }, "network"],
    [{ status: 429 }, "network"],
    [{ status: 502 }, "network"],
    // Storage sends every non-500 REST error as HTTP 400 and keeps the real
    // status in the body's statusCode.
    [{ status: 400, statusCode: "404" }, "not_found"],
    [{ status: 400, statusCode: "423" }, "network"],
    [{ status: 400, statusCode: "503" }, "network"],
    [{ status: 418 }, "unexpected"],
    [{}, "unexpected"],
    [{ code: "AccessDenied" }, "forbidden"],
    [{ message: "duplicate key" }, "conflict"],
    [{ name: "StorageUnknownError", status: 503 }, "network"],
  ] as const)("maps %j to %s", (fields, kind) => {
    expect(fromStorageError(fields).kind).toBe(kind);
  });

  it("keeps the code, table and status", () => {
    expect(
      fromStorageError({ status: 404, statusCode: "NoSuchKey" }, "docs"),
    ).toEqual({
      kind: "not_found",
      message: "Storage request failed",
      status: 404,
      code: "NoSuchKey",
      table: "docs",
    });
    expect(
      fromStorageError({ statusCode: "429", message: "slow down" }),
    ).toMatchObject({ kind: "network", status: 429, code: "429" });
  });
});

const docs = defineBucket({
  id: "docs",
  path: "{organizationId}/{userId}/{file}",
  fileSizeLimit: "1KiB",
  allowedMimeTypes: ["text/plain", "image/*"],
});

const A = { organizationId: "o1", userId: "u1", file: "a.txt" } as const;

/** A Storage client whose bucket API is exactly `methods`. */
function stubClient(methods: Record<string, unknown>): StorageClient {
  // SAFETY: each test provides the methods the bucket calls.
  return { storage: { from: () => methods } } as unknown as StorageClient;
}

describe("BucketClient upload and download", () => {
  it("uploads to the templated path with the file options", async () => {
    const { client, files, calls } = fakeStorage();

    const result = await docs
      .connect(client)
      .upload(A, "hello", {
        contentType: "text/plain",
        cacheControl: "60",
        metadata: { source: "test" },
      });

    expect(result).toEqual(ok({ path: "o1/u1/a.txt" }));
    expect(calls).toEqual([
      {
        bucket: "docs",
        method: "upload",
        args: [
          "o1/u1/a.txt",
          "hello",
          {
            contentType: "text/plain",
            cacheControl: "60",
            metadata: { source: "test" },
            upsert: false,
          },
        ],
      },
    ]);
    expect(files.get("docs/o1/u1/a.txt")?.contentType).toBe("text/plain");
  });

  it("connects to a StorageApi without a client around it", async () => {
    const { client, files } = fakeStorage();
    const bucket = docs.connect(client.storage);

    expect(await bucket.upload(A, "hello")).toEqual(
      ok({ path: "o1/u1/a.txt" }),
    );
    expect(files.has("docs/o1/u1/a.txt")).toBe(true);
    expect(await bucket.exists(A)).toEqual(ok(true));
  });

  it("returns a conflict for an existing object unless upsert is set", async () => {
    const { client } = fakeStorage({ files: { "docs/o1/u1/a.txt": "old" } });
    const bucket = docs.connect(client);

    expect(await bucket.upload(A, "new")).toMatchObject({
      ok: false,
      error: { kind: "conflict", table: "docs" },
    });
    expect(
      (await bucket.upload("o1/u1/a.txt", "new", { upsert: true })).ok,
    ).toBe(true);
  });

  it("checks the body against the limits before sending", async () => {
    const { client, calls } = fakeStorage();
    const bucket = docs.connect(client);
    const big = new Uint8Array(1025);

    for (const body of [big, big.buffer, new Blob([big])]) {
      expect(await bucket.upload(A, body)).toMatchObject({
        ok: false,
        error: { kind: "invalid_input", status: 413 },
      });
    }

    expect(
      await bucket.upload(A, new Blob(["%PDF"], { type: "application/pdf" })),
    ).toMatchObject({ ok: false, error: { status: 415 } });
    expect(
      await bucket.upload(A, new Blob(["x"], { type: "image/png" }), {
        contentType: "application/pdf",
      }),
    ).toMatchObject({ ok: false, error: { status: 415 } });
    // A Blob without a type is judged as application/octet-stream, the type
    // Storage records for it.
    expect(await bucket.upload(A, new Blob(["x"]))).toMatchObject({
      ok: false,
      error: { status: 415 },
    });
    expect(calls).toEqual([]);
    expect(
      (await bucket.upload(A, new Blob(["x"], { type: "text/plain" }))).ok,
    ).toBe(true);
  });

  it("uploads a Blob as a stream on a server runtime", async () => {
    const { client, calls } = fakeStorage();
    const bucket = docs.connect(client);

    await bucket
      .upload(A, new Blob(["x"], { type: "text/plain" }), { upsert: true })
      .orThrow();

    const [, body, options] = calls[0]!.args;

    expect(body).toBeInstanceOf(ReadableStream);
    expect(options).toMatchObject({ contentType: "text/plain", upsert: true });
  });

  it("keeps sending a Blob in a browser, where fetch buffers streamed bodies", async () => {
    vi.stubGlobal("navigator", { userAgent: "Mozilla/5.0 (Macintosh)" });
    onTestFinished(() => {
      vi.unstubAllGlobals();
    });

    const { client, calls } = fakeStorage();
    const blob = new Blob(["x"], { type: "text/plain" });
    await docs.connect(client).upload(A, blob).orThrow();

    expect(calls[0]!.args[1]).toBe(blob);
  });

  it("uploads a stream as application/octet-stream unless a type is given", async () => {
    const open = defineBucket({ id: "open", path: "{organizationId}/{file}" });
    const { client, calls } = fakeStorage();
    const bucket = open.connect(client);
    const target = { organizationId: "o1", file: "a.bin" };
    const stream = () => new Blob(["x"]).stream();

    await bucket.upload(target, stream()).orThrow();
    await bucket
      .upload(target, stream(), { contentType: "text/csv", upsert: true })
      .orThrow();

    expect(calls.map((call) => call.args[2])).toMatchObject([
      { contentType: "application/octet-stream" },
      { contentType: "text/csv" },
    ]);
    expect(await docs.connect(client).upload(A, stream())).toMatchObject({
      ok: false,
      error: { status: 415 },
    });
  });

  it("downloads as a stream through asStream, or from the Blob", async () => {
    const chunks = new Blob(["streamed"]).stream();
    const asStream = vi.fn(async () => ({ data: chunks, error: null }));

    const download = vi.fn(() =>
      Object.assign(
        Promise.resolve({ data: new Blob(["blob"]), error: null }),
        { asStream },
      ),
    );

    const streamed = await docs
      .connect(stubClient({ download }))
      .downloadStream(A, { versionId: "v1" })
      .orThrow();

    expect(streamed).toBe(chunks);
    expect(download).toHaveBeenCalledWith(
      "o1/u1/a.txt",
      { versionId: "v1" },
      {},
    );

    const plain = await docs
      .connect(
        stubClient({
          download: async () => ({ data: new Blob(["blob"]), error: null }),
        }),
      )
      .downloadStream(A)
      .orThrow();

    expect(await new Response(plain).text()).toBe("blob");

    const missing = await docs.connect(fakeStorage().client).downloadStream(A);

    expect(missing).toMatchObject({ ok: false, error: { kind: "not_found" } });
  });

  it("rejects paths that do not match the template and aborted signals", async () => {
    const { client, calls } = fakeStorage();
    const bucket = docs.connect(client);

    expect(await bucket.upload("o1/a.txt", "x")).toMatchObject({
      ok: false,
      error: {
        kind: "invalid_input",
        message:
          'Path "o1/a.txt" does not match "{organizationId}/{userId}/{file}"',
      },
    });
    expect(
      await bucket.upload(A, "x", { signal: AbortSignal.abort() }),
    ).toMatchObject({ ok: false, error: { kind: "aborted" } });
    expect(calls).toEqual([]);
  });

  it("maps thrown fetch failures and empty answers", async () => {
    const { client } = fakeStorage({
      throws: {
        upload: storageError("fetch failed", { name: "StorageUnknownError" }),
      },
    });

    expect(await docs.connect(client).upload(A, "x")).toMatchObject({
      ok: false,
      error: { kind: "network", message: "fetch failed", table: "docs" },
    });

    const empty = stubClient({
      upload: async () => ({ data: null, error: null }),
    });

    expect(await docs.connect(empty).upload(A, "x")).toMatchObject({
      ok: false,
      error: { kind: "unexpected" },
    });
  });

  it("downloads a Blob and passes the signal", async () => {
    const { client, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "hello" },
    });

    const bucket = docs.connect(client);
    const signal = new AbortController().signal;
    const blob = await bucket.download(A, { signal }).orThrow();

    expect(await blob.text()).toBe("hello");
    expect(calls[0]?.args).toEqual(["o1/u1/a.txt", {}, { signal }]);

    await bucket.download(A);

    expect(calls[1]?.args).toEqual(["o1/u1/a.txt", {}, {}]);
    expect(await bucket.download({ ...A, file: "missing.txt" })).toMatchObject({
      ok: false,
      error: { kind: "not_found" },
    });
  });

  it("checks existence", async () => {
    const { client } = fakeStorage({ files: { "docs/o1/u1/a.txt": "x" } });
    const bucket = docs.connect(client);

    expect(await bucket.exists(A)).toEqual(ok(true));
    expect(await bucket.exists({ ...A, file: "b.txt" })).toEqual(ok(false));

    const failing = fakeStorage({
      fail: { exists: storageError("denied", { statusCode: "403" }) },
    });

    expect(await docs.connect(failing.client).exists(A)).toMatchObject({
      ok: false,
      error: { kind: "forbidden", table: "docs" },
    });

    const missing = fakeStorage({
      fail: { exists: storageError("Object not found", { statusCode: "400" }) },
    });

    expect(await docs.connect(missing.client).exists(A)).toEqual(ok(false));
  });
});

describe("BucketClient remove and list", () => {
  it("removes objects and skips the request for none", async () => {
    const { client, files, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a", "docs/o1/u1/b.txt": "b" },
    });

    const bucket = docs.connect(client);

    expect(await bucket.remove([])).toEqual(ok([]));
    expect(calls).toEqual([]);
    expect(await bucket.remove([A, "o1/u1/b.txt"])).toEqual(
      ok(["o1/u1/a.txt", "o1/u1/b.txt"]),
    );
    expect(files.size).toBe(0);

    const failing = fakeStorage({ fail: { remove: storageError("boom") } });

    expect(await docs.connect(failing.client).remove([A])).toMatchObject({
      ok: false,
      error: { kind: "unexpected", message: "boom" },
    });
  });

  it("copies and moves objects within the bucket", async () => {
    const { client, files, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a" },
    });

    const bucket = docs.connect(client);

    expect(await bucket.copy(A, { ...A, file: "b.txt" })).toEqual(
      ok({ path: "o1/u1/b.txt" }),
    );
    expect(await bucket.move({ ...A, file: "b.txt" }, "o1/u2/c.txt")).toEqual(
      ok({ path: "o1/u2/c.txt" }),
    );
    expect([...files.keys()].toSorted()).toEqual([
      "docs/o1/u1/a.txt",
      "docs/o1/u2/c.txt",
    ]);
    expect(calls.map((call) => [call.method, ...call.args])).toEqual([
      ["copy", "o1/u1/a.txt", "o1/u1/b.txt"],
      ["move", "o1/u1/b.txt", "o1/u2/c.txt"],
    ]);
    expect(await bucket.copy(A, "o1/u2/c.txt")).toMatchObject({
      ok: false,
      error: { kind: "conflict", table: "docs" },
    });
    expect(await bucket.move("o1/u9/none.txt", A)).toMatchObject({
      ok: false,
      error: { kind: "not_found" },
    });
  });

  it("checks both paths against the template before copying", async () => {
    const { client, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a" },
    });

    const bucket = docs.connect(client);
    const result = await bucket.copy(A, "not/a/valid/path/at/all.txt");

    expect(result.ok).toBe(false);
    expect(calls).toEqual([]);
  });

  it("lists sibling folders four at a time, in order", async () => {
    const files: Record<string, string> = {};

    for (const org of ["o1", "o2", "o3", "o4", "o5", "o6"]) {
      files[`docs/${org}/u1/a.txt`] = "a";
    }

    const { client } = fakeStorage({ files });
    let active = 0;
    let peak = 0;
    const from = client.storage.from.bind(client.storage);

    const slow = {
      storage: {
        from: (id: string) => {
          const api = from(id);

          const listV2 = async (...args: Parameters<typeof api.listV2>) => {
            active += 1;
            peak = Math.max(peak, active);
            await new Promise((resolve) => {
              setTimeout(resolve, 5);
            });
            active -= 1;

            return api.listV2(...args);
          };

          return Object.assign(Object.create(api) as typeof api, { listV2 });
        },
      },
    };

    const paths = await docs
      .connect(slow as never)
      .list(undefined, { root: true })
      .map((objects) => objects.map((object) => object.path))
      .orThrow();

    expect(paths).toEqual(
      ["o1", "o2", "o3", "o4", "o5", "o6"].map((org) => `${org}/u1/a.txt`),
    );
    expect(peak).toBe(4);
  });

  it("lists objects in nested folders with their metadata", async () => {
    const { client, calls } = fakeStorage({
      files: {
        "docs/o1/u1/a.txt": "aaa",
        "docs/o1/u2/b.txt": "b",
        "docs/o2/u1/c.txt": "c",
      },
    });

    const bucket = docs.connect(client);
    await bucket.upload({ ...A, file: "d.png" }, "png", {
      contentType: "image/png",
    });

    expect(await bucket.list(undefined, { root: true }).orThrow()).toEqual([
      {
        path: "o1/u1/a.txt",
        size: 3,
        createdAt: "2026-01-01T00:00:00.000Z",
        updatedAt: "2026-01-01T00:00:00.000Z",
      },
      {
        path: "o1/u1/d.png",
        size: 3,
        contentType: "image/png",
        createdAt: "2026-01-01T00:00:00.000Z",
        updatedAt: "2026-01-01T00:00:00.000Z",
      },
      expect.objectContaining({ path: "o1/u2/b.txt" }),
      expect.objectContaining({ path: "o2/u1/c.txt" }),
    ]);

    const within = await bucket.list({ organizationId: "o2" }).orThrow();

    expect(within.map((object) => object.path)).toEqual(["o2/u1/c.txt"]);
    expect(calls.findLast((call) => call.method === "listV2")?.args[0]).toEqual(
      {
        prefix: "o2/u1/",
        limit: 1000,
        with_delimiter: true,
        sortBy: { column: "name", order: "asc" },
      },
    );
  });

  it("pages through folders of more than 1000 entries with the list v2 cursor", async () => {
    const files: Record<string, string> = {};

    for (let index = 0; index < 1001; index += 1) {
      files[`docs/o1/u1/${String(index).padStart(4, "0")}.txt`] = "x";
    }

    const { client, calls } = fakeStorage({ files });

    const listed = await docs
      .connect(client)
      .list({ organizationId: "o1", userId: "u1" });

    expect(listed.ok && listed.data).toHaveLength(1001);
    expect(calls.map((call) => [call.method, call.args[0]])).toEqual([
      [
        "listV2",
        {
          prefix: "o1/u1/",
          limit: 1000,
          with_delimiter: true,
          sortBy: { column: "name", order: "asc" },
        },
      ],
      [
        "listV2",
        {
          prefix: "o1/u1/",
          limit: 1000,
          with_delimiter: true,
          sortBy: { column: "name", order: "asc" },
          cursor: "o1/u1/0999.txt",
        },
      ],
    ]);
  });

  it("pages with offsets through list v1 when the client has no listV2", async () => {
    const files: Record<string, string> = {};

    for (let index = 0; index < 1001; index += 1) {
      files[`docs/o1/u1/${String(index).padStart(4, "0")}.txt`] = "x";
    }

    const { client, calls } = fakeStorage({ files, v1: true });

    const listed = await docs
      .connect(client)
      .list({ organizationId: "o1", userId: "u1" });

    expect(listed.ok && listed.data).toHaveLength(1001);
    expect(calls.map((call) => call.args)).toEqual([
      [
        "o1/u1",
        { limit: 1000, offset: 0, sortBy: { column: "name", order: "asc" } },
      ],
      [
        "o1/u1",
        { limit: 1000, offset: 1000, sortBy: { column: "name", order: "asc" } },
      ],
    ]);
  });

  it("falls back to list v1 for the connection when Storage has no list v2", async () => {
    const { client, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a", "docs/o1/u2/b.txt": "b" },
      fail: {
        listV2: storageError("This feature is not available for your tenant", {
          statusCode: "400",
          code: "FeatureNotEnabled",
        }),
      },
    });

    const paths = await docs
      .connect(client)
      .list({ organizationId: "o1" })
      .map((objects) => objects.map((object) => object.path))
      .orThrow();

    expect(paths).toEqual(["o1/u1/a.txt", "o1/u2/b.txt"]);
    expect(calls.map((call) => call.method)).toEqual([
      "listV2",
      "list",
      "list",
      "list",
    ]);
  });

  it("orders entries by full path in byte order on both list versions", async () => {
    const files = {
      "docs/o1/u1/b.txt": "b",
      "docs/o1/u1/B.txt": "B",
      "docs/o1/u1/a/c.txt": "c",
    };

    for (const v1 of [false, true]) {
      const paths = await docs
        .connect(fakeStorage({ files, v1 }).client)
        .list({ organizationId: "o1", userId: "u1" })
        .map((objects) => objects.map((object) => object.path))
        .orThrow();

      expect(paths).toEqual(["o1/u1/B.txt", "o1/u1/a/c.txt", "o1/u1/b.txt"]);
    }
  });

  it("refuses to list or sweep the bucket root unless root is set", async () => {
    const { client, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a" },
    });

    const bucket = docs.connect(client);

    const refused = {
      ok: false,
      error: { kind: "invalid_request", table: "docs" },
    };

    expect(await bucket.list()).toMatchObject(refused);
    expect(
      await bucket.sweep({
        olderThan: Temporal.Duration.from({ seconds: 0 }),
        referenced: () => [],
      }),
    ).toMatchObject(refused);
    expect(calls).toEqual([]);
    expect(await bucket.list(undefined, { root: true }).orThrow()).toHaveLength(
      1,
    );
  });

  it("omits metadata Storage did not return and passes the signal", async () => {
    const list = vi.fn(async () => ({
      data: [
        {
          name: "a.txt",
          id: "1",
          metadata: null,
          created_at: null,
          updated_at: null,
        },
        {
          name: "b.txt",
          id: "2",
          metadata: { size: "big" },
          created_at: null,
          updated_at: null,
        },
      ],
      error: null,
    }));

    const signal = new AbortController().signal;

    expect(
      await docs.connect(stubClient({ list })).list(A, { signal }).orThrow(),
    ).toEqual([
      { path: "o1/u1/a.txt", createdAt: null, updatedAt: null },
      { path: "o1/u1/b.txt", createdAt: null, updatedAt: null },
    ]);
    expect(list).toHaveBeenCalledWith(
      "o1/u1",
      expect.objectContaining({ offset: 0 }),
      { signal },
    );
  });

  it("returns list failures with the bucket as table", async () => {
    const { client } = fakeStorage({
      fail: { listV2: storageError("denied", { statusCode: "403" }) },
    });

    expect(
      await docs.connect(client).list(undefined, { root: true }),
    ).toMatchObject({ ok: false, error: { kind: "forbidden", table: "docs" } });

    const aborted = await docs
      .connect(fakeStorage().client)
      .list(undefined, { signal: AbortSignal.abort(), root: true });

    expect(aborted).toMatchObject({
      ok: false,
      error: { kind: "aborted", table: "docs" },
    });
  });
});

describe("BucketClient URLs", () => {
  it("signs a URL with a TTL, download name and transform", async () => {
    const { client, calls } = fakeStorage();
    const bucket = docs.connect(client);

    expect(await bucket.signedUrl(A).orThrow()).toBe(
      "https://storage.test/sign/docs/o1/u1/a.txt?ttl=3600",
    );

    await bucket.signedUrl(A, { ttl: "week", download: "a.txt" });
    await bucket.signedUrl(A, {
      ttl: 30,
      download: true,
      transform: { width: 10 },
    });

    expect(calls.map((call) => call.args.slice(1))).toEqual([
      [TTL.hour, {}],
      [TTL.week, { download: "a.txt" }],
      [30, { download: true, transform: { width: 10 } }],
    ]);

    const failing = fakeStorage({
      fail: { createSignedUrl: storageError("nope", { statusCode: "404" }) },
    });

    expect(await docs.connect(failing.client).signedUrl(A)).toMatchObject({
      ok: false,
      error: { kind: "not_found" },
    });
  });

  it("keeps at most 500 signed URLs per connection", async () => {
    const { client, calls } = fakeStorage();
    const cached = docs.connect(client, { cacheSignedUrls: true });

    for (let index = 0; index <= 500; index += 1) {
      await cached.signedUrl({ ...A, file: `f${String(index)}.txt` });
    }

    expect(calls).toHaveLength(501);

    await cached.signedUrl({ ...A, file: "f500.txt" });

    expect(calls).toHaveLength(501);

    await cached.signedUrl({ ...A, file: "f0.txt" });

    expect(calls).toHaveLength(502);
  });

  it("drops cached signed URLs when the object is written, moved or removed", async () => {
    const { client, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a" },
    });

    const cached = docs.connect(client, { cacheSignedUrls: true });

    const signs = () =>
      calls.filter((call) => call.method === "createSignedUrl").length;

    await cached.signedUrl(A);
    await cached.signedUrl({ ...A, file: "b.txt" });
    await cached.upload(A, "new", { upsert: true });
    await cached.signedUrl(A);
    await cached.signedUrl({ ...A, file: "b.txt" });

    expect(signs()).toBe(3);

    await cached.move(A, { ...A, file: "c.txt" });
    await cached.signedUrl(A);

    expect(signs()).toBe(4);

    await cached.remove([{ ...A, file: "b.txt" }]);
    await cached.signedUrl({ ...A, file: "b.txt" });

    expect(signs()).toBe(5);
  });

  it("does not cache a signed URL that a write overtook", async () => {
    const { promise, resolve } =
      Promise.withResolvers<StorageResponse<{ signedUrl: string }>>();

    let signs = 0;

    const cached = docs.connect(
      stubClient({
        createSignedUrl: () => {
          signs += 1;

          return promise;
        },
        remove: async () => ({ data: [], error: null }),
      }),
      { cacheSignedUrls: true },
    );

    const pending = cached.signedUrl(A, { ttl: 600 });
    await cached.remove([A]);
    resolve({ data: { signedUrl: "https://example.test/stale" }, error: null });
    await pending;
    const second = cached.signedUrl(A, { ttl: 600 });
    resolve({ data: { signedUrl: "https://example.test/fresh" }, error: null });
    await second;

    expect(signs).toBe(2);
  });

  it("settles an upload with an error when its signal is already aborted", async () => {
    const { client } = fakeStorage();
    const controller = new AbortController();
    controller.abort(new Error("stop"));

    const pending = docs
      .connect(client)
      .upload(A, "a", { signal: controller.signal });

    expect((await pending).ok).toBe(false);
  });

  it("reuses a signed URL per connection when asked, until it nears expiry", async () => {
    vi.useFakeTimers();

    try {
      const { client, calls } = fakeStorage();
      const cached = docs.connect(client, { cacheSignedUrls: true });
      await cached.signedUrl(A, { ttl: 600 });
      await cached.signedUrl(A, { ttl: 600 });
      await cached.signedUrl(A, { ttl: 600, download: true });

      expect(calls).toHaveLength(2);

      vi.advanceTimersByTime(541_000);
      await cached.signedUrl(A, { ttl: 600 });

      expect(calls).toHaveLength(3);

      await docs.connect(client).signedUrl(A, { ttl: 600 });
      await docs.connect(client).signedUrl(A, { ttl: 600 });

      expect(calls).toHaveLength(5);
    } finally {
      vi.useRealTimers();
    }
  });

  it("signs many URLs and fails when one is missing", async () => {
    const { client, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a", "docs/o1/u1/b.txt": "b" },
    });

    const bucket = docs.connect(client);

    expect(await bucket.signedUrls([])).toEqual(ok([]));

    const many = Array.from(
      { length: 2001 },
      (_, index) => `o1/u1/${String(index)}.txt`,
    );

    const createSignedUrls = vi.fn(async (paths: string[]) => ({
      data: paths.map((path) => ({
        path,
        error: null,
        signedUrl: `u/${path}`,
      })),
      error: null,
    }));

    expect(
      await docs
        .connect(stubClient({ createSignedUrls }))
        .signedUrls(many)
        .map((urls) => urls.length),
    ).toEqual(ok(2001));
    expect(createSignedUrls.mock.calls.map(([paths]) => paths.length)).toEqual([
      1000, 1000, 1,
    ]);

    // A failed batch fails the whole call and signs nothing after it.
    const failing = vi.fn(async (paths: string[]) =>
      paths[0] === "o1/u1/1000.txt"
        ? { data: null, error: storageError("denied", { statusCode: "403" }) }
        : {
            data: paths.map((path) => ({ path, error: null, signedUrl: path })),
            error: null,
          },
    );

    expect(
      await docs
        .connect(stubClient({ createSignedUrls: failing }))
        .signedUrls(many),
    ).toMatchObject({ ok: false, error: { kind: "forbidden" } });
    expect(failing).toHaveBeenCalledTimes(2);
    expect(calls).toEqual([]);
    expect(
      await bucket
        .signedUrls([A, "o1/u1/b.txt"], { ttl: "minute", download: true })
        .orThrow(),
    ).toEqual([
      "https://storage.test/sign/docs/o1/u1/a.txt?ttl=60",
      "https://storage.test/sign/docs/o1/u1/b.txt?ttl=60",
    ]);
    expect(calls[0]?.args.slice(1)).toEqual([60, { download: true }]);
    expect(await bucket.signedUrls([A, { ...A, file: "c.txt" }])).toMatchObject(
      {
        ok: false,
        error: {
          kind: "not_found",
          message:
            "Either the object does not exist or you do not have access to it",
          table: "docs",
        },
      },
    );

    const blank = stubClient({
      createSignedUrls: async (paths: string[]) => ({
        data: paths.map((path) => ({ path, error: null, signedUrl: "" })),
        error: null,
      }),
    });

    expect(await docs.connect(blank).signedUrls([A])).toMatchObject({
      ok: false,
      error: { kind: "not_found", message: "No URL for o1/u1/a.txt" },
    });
  });

  it("builds public and render URLs without a request", async () => {
    const getPublicUrl = vi.fn((path: string, options: unknown) => ({
      data: {
        publicUrl: `https://cdn.test/${path}?${JSON.stringify(options)}`,
      },
    }));

    const createSignedUrl = vi.fn();

    const images = defineBucket({
      id: "images",
      path: "{file}",
      public: true,
      policy: "public",
    }).connect(stubClient({ getPublicUrl, createSignedUrl }));

    expect(images.publicUrl("a.png")).toEqual(ok("https://cdn.test/a.png?{}"));

    images.publicUrl("a.png", { download: "a.png", transform: { width: 5 } });

    expect(
      await images
        .renderUrl("a.png", { height: 4 }, { download: true })
        .orThrow(),
    ).toBe('https://cdn.test/a.png?{"download":true,"transform":{"height":4}}');

    await images.renderUrl("a.png", { height: 4 });

    expect(getPublicUrl.mock.calls.map((call) => call[1])).toEqual([
      {},
      { download: "a.png", transform: { width: 5 } },
      { download: true, transform: { height: 4 } },
      { transform: { height: 4 } },
    ]);
    expect(createSignedUrl).not.toHaveBeenCalled();
    expect(images.publicUrl("a/b.png")).toMatchObject({
      ok: false,
      data: null,
      error: { kind: "invalid_input" },
    });

    const scoped = defineBucket({
      id: "images",
      path: "{organizationId}/{file}",
      public: true,
      tenant: {},
    }).connect(stubClient({ getPublicUrl }), { tenant: "o1" });

    expect(scoped.publicUrl("o2/a.png")).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
    expect(scoped.publicUrl("o1/a.png").ok).toBe(true);
  });
});

describe("BucketClient replace", () => {
  const B = { ...A, file: "b.txt" } as const;

  it("uploads, commits, then removes the previous object", async () => {
    const { client, files } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "old" },
    });

    const commit = vi.fn(() => ok(undefined));

    const result = await docs
      .connect(client)
      .replace(B, "new", { previous: "o1/u1/a.txt", commit });

    expect(result).toEqual(ok({ path: "o1/u1/b.txt", removed: "o1/u1/a.txt" }));
    expect(commit).toHaveBeenCalledWith("o1/u1/b.txt");
    expect([...files.keys()]).toEqual(["docs/o1/u1/b.txt"]);
  });

  it("overwrites in place when the path is unchanged", async () => {
    const { client, files, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "old" },
    });

    const result = await docs
      .connect(client)
      .replace(A, "new", {
        previous: "o1/u1/a.txt",
        signal: new AbortController().signal,
      });

    expect(result).toEqual(ok({ path: "o1/u1/a.txt", removed: null }));
    expect(files.get("docs/o1/u1/a.txt")?.body).toBe("new");
    expect(calls.map((call) => call.method)).toEqual(["upload"]);
    expect(calls[0]?.args[2]).toMatchObject({ upsert: true });
  });

  it("checks the previous path before uploading", async () => {
    const { client, calls } = fakeStorage();

    const scoped = defineBucket({
      id: "docs",
      path: "{organizationId}/{userId}/{file}",
      tenant: {},
    }).connect(client, { tenant: "o1" });

    expect(
      await scoped.replace(A, "new", { previous: "o2/u1/a.txt" }),
    ).toMatchObject({ ok: false, error: { kind: "forbidden" } });
    expect(
      await scoped.replace(A, "new", { previous: "not/a/valid/path" }),
    ).toMatchObject({ ok: false, error: { kind: "invalid_input" } });
    expect(calls).toEqual([]);
  });

  it("uploads without a previous object or options", async () => {
    const { client } = fakeStorage();

    expect(await docs.connect(client).replace(A, "x")).toEqual(
      ok({ path: "o1/u1/a.txt", removed: null }),
    );
  });

  it("removes the new object and keeps the previous one when commit fails", async () => {
    const failure = dbError("conflict", "row changed");

    for (const commit of [
      () => err(failure),
      async () => err(failure),
      () => {
        throw new DbException(failure);
      },
    ]) {
      const { client, files } = fakeStorage({
        files: { "docs/o1/u1/a.txt": "old" },
      });

      const result = await docs
        .connect(client)
        .replace(B, "new", { previous: "o1/u1/a.txt", commit });

      expect(result).toEqual(err(failure));
      expect([...files.keys()]).toEqual(["docs/o1/u1/a.txt"]);
    }
  });

  it("keeps the overwritten object when commit fails on the same path", async () => {
    const { client, files, calls } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "old" },
    });

    const result = await docs.connect(client).replace(A, "new", {
      previous: "o1/u1/a.txt",
      commit: () => {
        throw new Error("db down");
      },
    });

    expect(result).toMatchObject({
      ok: false,
      error: { kind: "unexpected", message: "db down" },
    });
    expect(files.has("docs/o1/u1/a.txt")).toBe(true);
    expect(calls.map((call) => call.method)).toEqual(["upload"]);
  });

  it("returns an upload failure without committing", async () => {
    const { client } = fakeStorage({ files: { "docs/o1/u1/b.txt": "taken" } });
    const commit = vi.fn();

    expect(
      await docs.connect(client).replace(B, "new", { commit }),
    ).toMatchObject({ ok: false, error: { kind: "conflict" } });
    expect(commit).not.toHaveBeenCalled();
  });

  it("reports a previous object it could not remove as cleanup", async () => {
    const { client, files } = fakeStorage({
      files: { "docs/o1/u1/a.txt": "old" },
      fail: { remove: storageError("denied", { statusCode: "403" }) },
    });

    const result = await docs
      .connect(client)
      .replace(B, "new", { previous: "o1/u1/a.txt" });

    expect(result).toMatchObject({
      ok: true,
      data: {
        path: "o1/u1/b.txt",
        removed: null,
        cleanup: { kind: "forbidden" },
      },
    });
    expect(files.size).toBe(2);
  });
});

describe("BucketClient signed uploads", () => {
  it("reserves a signed upload URL", async () => {
    const { client, calls } = fakeStorage();
    const bucket = docs.connect(client);

    expect(await bucket.reserve(A).orThrow()).toEqual({
      path: "o1/u1/a.txt",
      token: "token-o1/u1/a.txt",
      signedUrl:
        "https://storage.test/storage/v1/object/upload/sign/docs/o1/u1/a.txt?token=token-o1/u1/a.txt",
    });

    await bucket.reserve(A, { upsert: true });

    expect(calls.map((call) => call.args[1])).toEqual([
      undefined,
      { upsert: true },
    ]);

    const failing = fakeStorage({
      fail: {
        createSignedUploadUrl: storageError("denied", { statusCode: "403" }),
      },
    });

    expect(await docs.connect(failing.client).reserve(A)).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
  });

  it("uploads to a reservation after checking the limits", async () => {
    const { client, files, calls } = fakeStorage();
    const bucket = docs.connect(client);
    const reservation = await bucket.reserve(A).orThrow();

    expect(
      await bucket.uploadReserved(reservation, "hello", {
        contentType: "text/plain",
      }),
    ).toEqual(ok({ path: "o1/u1/a.txt" }));
    expect(calls[1]?.args).toEqual([
      "o1/u1/a.txt",
      "token-o1/u1/a.txt",
      "hello",
      { contentType: "text/plain", upsert: false },
    ]);
    expect(files.get("docs/o1/u1/a.txt")?.body).toBe("hello");

    expect(
      await bucket.uploadReserved(reservation, new Uint8Array(2048)),
    ).toMatchObject({ ok: false, error: { status: 413 } });
    expect(
      await bucket.uploadReserved(reservation, "x", {
        signal: AbortSignal.abort(),
      }),
    ).toMatchObject({ ok: false, error: { kind: "aborted" } });
    expect(
      await bucket.uploadReserved({ path: "elsewhere", token: "t" }, "x"),
    ).toMatchObject({ ok: false, error: { kind: "invalid_input" } });
    expect(calls).toHaveLength(2);

    const failing = fakeStorage({
      fail: {
        uploadToSignedUrl: storageError("expired", { statusCode: "400" }),
      },
    });

    expect(
      await docs.connect(failing.client).uploadReserved(reservation, "x"),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });
  });
});

describe("BucketClient claimReserved", () => {
  const claiming = (
    reply: StorageResponse<{ readonly path: string }>,
    claimed: string[],
  ): StorageApi => {
    const { client } = fakeStorage();

    return {
      from: (bucket) => client.storage.from(bucket),
      claimSignedUpload: (bucket, path) => {
        claimed.push(`${bucket}/${path}`);

        return Promise.resolve(reply);
      },
    };
  };

  it("succeeds without a request when Storage has no claim step and the bucket no limits", async () => {
    const open = defineBucket({ id: "open", path: "{organizationId}/{file}" });
    const { client, calls } = fakeStorage();

    expect(
      await open.connect(client).claimReserved({ path: "o1/a.txt" }),
    ).toEqual(ok({ path: "o1/a.txt" }));
    expect(calls).toEqual([]);
  });

  it("checks the stored object against the limits and removes a refused one", async () => {
    const { client, calls, files } = fakeStorage();
    const bucket = docs.connect(client);

    await bucket.upload(A, "ok", { contentType: "text/plain" }).orThrow();

    expect(await bucket.claimReserved({ path: "o1/u1/a.txt" })).toEqual(
      ok({ path: "o1/u1/a.txt" }),
    );

    // A TUS upload without contentType metadata is stored as
    // application/octet-stream, which this bucket does not allow.
    files.set("docs/o1/u1/b.bin", {
      body: "x",
      contentType: undefined,
      size: 1,
      createdAt: "2026-01-01T00:00:00.000Z",
    });

    expect(await bucket.claimReserved({ path: "o1/u1/b.bin" })).toMatchObject({
      ok: false,
      error: { kind: "invalid_input", status: 415 },
    });
    expect(files.has("docs/o1/u1/b.bin")).toBe(false);
    expect(calls.map((call) => call.method)).toEqual([
      "upload",
      "info",
      "info",
      "remove",
    ]);
  });

  it("returns the info failure and keeps the object when removing a refused one fails", async () => {
    const missing = fakeStorage({
      fail: { info: storageError("not found", { statusCode: "404" }) },
    });

    expect(
      await docs.connect(missing.client).claimReserved({ path: "o1/u1/a.txt" }),
    ).toMatchObject({ ok: false, error: { kind: "not_found" } });

    const { client, files } = fakeStorage({
      fail: { remove: storageError("denied", { statusCode: "403" }) },
    });

    files.set("docs/o1/u1/b.bin", {
      body: "x",
      contentType: "application/zip",
      size: 1,
      createdAt: "2026-01-01T00:00:00.000Z",
    });

    expect(
      await docs.connect(client).claimReserved({ path: "o1/u1/b.bin" }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_input", status: 415 },
    });
    expect(files.has("docs/o1/u1/b.bin")).toBe(true);
  });

  it("claims through a Storage API that has the step", async () => {
    const claimed: string[] = [];

    const docs = defineBucket({
      id: "docs",
      path: "{organizationId}/{userId}/{file}",
    });

    const bucket = docs.connect(
      claiming({ data: { path: "o1/u1/a.txt" }, error: null }, claimed),
    );

    expect(await bucket.claimReserved({ path: "o1/u1/a.txt" })).toEqual(
      ok({ path: "o1/u1/a.txt" }),
    );
    expect(claimed).toEqual(["docs/o1/u1/a.txt"]);
    expect(await bucket.claimReserved({ path: "elsewhere" })).toMatchObject({
      ok: false,
      error: { kind: "invalid_input" },
    });
    expect(claimed).toHaveLength(1);

    const refused = docs.connect(
      claiming(
        {
          data: null,
          error: {
            name: "StorageApiError",
            message: "taken",
            status: 403,
            statusCode: "403",
          },
        },
        [],
      ),
    );

    expect(await refused.claimReserved({ path: "o1/u1/a.txt" })).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
  });
});

describe("BucketClient sweep", () => {
  const NOW = Temporal.Instant.from("2026-01-02T00:00:00Z");

  const files = () =>
    fakeStorage({
      files: {
        "docs/o1/u1/a.txt": "a",
        "docs/o1/u1/b.txt": "b",
        "docs/o1/u2/c.txt": "c",
        "docs/o1/stray.txt": "s",
      },
    });

  it("removes unreferenced objects that match the template and are old enough", async () => {
    const storage = files();

    const referenced = vi.fn((paths: readonly string[]) =>
      paths.filter((path) => path === "o1/u1/a.txt"),
    );

    const result = await docs
      .connect(storage.client)
      .sweep({
        root: true,
        olderThan: Temporal.Duration.from({ hours: 1 }),
        now: () => NOW,
        referenced,
      });

    expect(result).toEqual(
      ok({
        scanned: 4,
        orphans: ["o1/u1/b.txt", "o1/u2/c.txt"],
        removed: ["o1/u1/b.txt", "o1/u2/c.txt"],
      }),
    );
    expect(referenced).toHaveBeenCalledWith([
      "o1/u1/a.txt",
      "o1/u1/b.txt",
      "o1/u2/c.txt",
    ]);
    expect([...storage.files.keys()].toSorted()).toEqual([
      "docs/o1/stray.txt",
      "docs/o1/u1/a.txt",
    ]);
  });

  it("only sweeps objects whose values match every within value", async () => {
    const storage = files();

    const result = await docs
      .connect(storage.client)
      .sweep({
        within: { organizationId: "o1", file: "c.txt" },
        olderThan: Temporal.Duration.from({ hours: 1 }),
        now: () => NOW,
        referenced: () => [],
      });

    expect(result).toEqual(
      ok({ scanned: 4, orphans: ["o1/u2/c.txt"], removed: ["o1/u2/c.txt"] }),
    );
  });

  it("keeps objects newer than the cutoff", async () => {
    const storage = files();
    const bucket = docs.connect(storage.client);
    const referenced = vi.fn(() => []);

    expect(
      await bucket.sweep({
        root: true,
        olderThan: Temporal.Duration.from({ days: 2 }),
        now: () => NOW,
        referenced,
      }),
    ).toEqual(ok({ scanned: 4, orphans: [], removed: [] }));
    expect(
      await bucket.sweep({
        root: true,
        olderThan: Temporal.Instant.from("2025-12-31T00:00:00Z"),
        referenced,
      }),
    ).toEqual(ok({ scanned: 4, orphans: [], removed: [] }));
    expect(referenced).not.toHaveBeenCalled();

    const old = await bucket.sweep({
      root: true,
      olderThan: Temporal.Instant.from("2026-01-02T00:00:00Z"),
      referenced: async () => new Set(["o1/u1/a.txt", "o1/u1/b.txt"]),
    });

    expect(old.ok && old.data.removed).toEqual(["o1/u2/c.txt"]);
  });

  it("returns an error instead of throwing when Temporal is missing", async () => {
    const bucket = docs.connect(files().client);
    const olderThan = Temporal.Duration.from({ hours: 1 });
    vi.stubGlobal("Temporal", undefined);
    onTestFinished(() => {
      vi.unstubAllGlobals();
    });

    const result = await bucket.sweep({
      olderThan,
      referenced: () => [],
      root: true,
    });

    expect(result.error).toMatchObject({ kind: "unexpected" });
  });

  it("sweeps with an injected namespace and an Instant from another copy", async () => {
    const storage = files();
    const bucket = docs.connect(storage.client);
    const olderThan = Temporal.Instant.from("2026-01-02T00:00:00Z");

    const namespace = {
      Now: Polyfill.Now,
      Instant: class OtherInstant {
        readonly copy = "other";
      },
    };

    vi.stubGlobal("Temporal", undefined);
    // SAFETY: sweep reads only Now and Instant from the namespace.
    provideTemporal(namespace as unknown as typeof Temporal);
    onTestFinished(() => {
      provideTemporal(undefined);
      vi.unstubAllGlobals();
    });

    const result = await bucket.sweep({
      root: true,
      olderThan,
      referenced: async () => new Set(["o1/u1/a.txt", "o1/u1/b.txt"]),
    });

    expect(result.error).toBeNull();
    expect(result.ok && result.data.removed).toEqual(["o1/u2/c.txt"]);
  });

  it("uses the real clock by default", async () => {
    const storage = files();

    const result = await docs
      .connect(storage.client)
      .sweep({
        root: true,
        olderThan: Temporal.Duration.from({ seconds: 1 }),
        referenced: () => [],
        dryRun: true,
      });

    expect(result.ok && result.data.orphans).toHaveLength(3);
  });

  it("reports orphans without removing them on a dry run", async () => {
    const storage = files();

    const result = await docs
      .connect(storage.client)
      .sweep({
        root: true,
        olderThan: Temporal.Duration.from({ seconds: 0 }),
        now: () => NOW,
        referenced: () => [],
        dryRun: true,
      });

    expect(result.ok && result.data).toEqual({
      scanned: 4,
      orphans: ["o1/u1/a.txt", "o1/u1/b.txt", "o1/u2/c.txt"],
      removed: [],
    });
    expect(storage.calls.some((call) => call.method === "remove")).toBe(false);
    expect(storage.files.size).toBe(4);
  });

  it("checks and removes in batches, within a prefix", async () => {
    const storage = files();

    const referenced = vi.fn((paths: readonly string[]) =>
      paths.filter((path) => path.endsWith("a.txt")),
    );

    const result = await docs
      .connect(storage.client)
      .sweep({
        within: { organizationId: "o1", userId: "u1" },
        olderThan: Temporal.Duration.from({ seconds: 0 }),
        now: () => NOW,
        batchSize: 1,
        referenced,
        signal: new AbortController().signal,
      });

    expect(result.ok && result.data).toEqual({
      scanned: 2,
      orphans: ["o1/u1/b.txt"],
      removed: ["o1/u1/b.txt"],
    });
    expect(referenced.mock.calls).toEqual([
      [["o1/u1/a.txt"]],
      [["o1/u1/b.txt"]],
    ]);
    expect(
      storage.calls
        .filter((call) => call.method === "remove")
        .map((call) => call.args[0]),
    ).toEqual([["o1/u1/b.txt"]]);
  });

  it("skips objects without a usable date and falls back to updatedAt", async () => {
    const list = async () => ({
      data: [
        {
          name: "a.txt",
          id: "1",
          metadata: {},
          created_at: null,
          updated_at: "2025-01-01T00:00:00Z",
        },
        {
          name: "b.txt",
          id: "2",
          metadata: {},
          created_at: null,
          updated_at: null,
        },
        {
          name: "c.txt",
          id: "3",
          metadata: {},
          created_at: "not a date",
          updated_at: null,
        },
      ],
      error: null,
    });

    const result = await docs
      .connect(stubClient({ list }))
      .sweep({
        within: { organizationId: "o1", userId: "u1" },
        olderThan: Temporal.Duration.from({ seconds: 0 }),
        now: () => NOW,
        referenced: () => [],
        dryRun: true,
      });

    expect(result.ok && result.data.orphans).toEqual(["o1/u1/a.txt"]);
  });

  it("pages through large folders and removes only after the walk", async () => {
    const many: Record<string, string> = {};

    for (let index = 0; index < 1005; index += 1) {
      many[`docs/o1/u1/f${String(index).padStart(4, "0")}.txt`] = "x";
    }

    const storage = fakeStorage({ files: many });

    const referenced = vi.fn((paths: readonly string[]) =>
      paths.filter((path) => !path.endsWith("0.txt")),
    );

    const result = await docs
      .connect(storage.client)
      .sweep({
        within: { organizationId: "o1", userId: "u1" },
        olderThan: Temporal.Duration.from({ seconds: 0 }),
        now: () => NOW,
        batchSize: 400,
        referenced,
      });

    expect(result.ok && result.data.scanned).toBe(1005);
    expect(result.ok && result.data.removed).toHaveLength(101);
    expect(referenced).toHaveBeenCalledTimes(3);

    const methods = storage.calls.map((call) => call.method);

    expect(methods.lastIndexOf("list")).toBeLessThan(methods.indexOf("remove"));
    expect(storage.files.size).toBe(904);
  });

  it("returns list and remove failures", async () => {
    const listing = fakeStorage({
      fail: { listV2: storageError("denied", { statusCode: "403" }) },
    });

    expect(
      await docs
        .connect(listing.client)
        .sweep({
          root: true,
          olderThan: Temporal.Duration.from({ seconds: 0 }),
          referenced: () => [],
        }),
    ).toMatchObject({ ok: false, error: { kind: "forbidden" } });

    const storage = fakeStorage({
      files: { "docs/o1/u1/a.txt": "a" },
      fail: { remove: storageError("boom", { statusCode: "500" }) },
    });

    expect(
      await docs
        .connect(storage.client)
        .sweep({
          root: true,
          olderThan: Temporal.Duration.from({ seconds: 0 }),
          now: () => NOW,
          referenced: () => [],
        }),
    ).toMatchObject({ ok: false, error: { kind: "network" } });

    expect(
      await docs
        .connect(files().client)
        .sweep({
          root: true,
          olderThan: Temporal.Duration.from({ seconds: 0 }),
          referenced: () => [],
          signal: AbortSignal.abort(),
        }),
    ).toMatchObject({ ok: false, error: { kind: "aborted" } });
  });
});

describe("tenant-scoped buckets", () => {
  const scoped = defineBucket({
    id: "scoped",
    path: "{organizationId}/{userId}/{file}",
    tenant: {},
  });

  const mine = { organizationId: "o1", userId: "u1", file: "a.txt" } as const;
  const theirs = { organizationId: "o2", userId: "u1", file: "a.txt" } as const;

  it("names the tenant placeholder and rejects one the template lacks", () => {
    expect(scoped.tenant).toBe("organizationId");
    expect(docs.tenant).toBeUndefined();
    expect(() =>
      defineBucket({ id: "x", path: "{teamId}/{file}", tenant: {} }),
    ).toThrow(
      'defineBucket: tenant.param {organizationId} is not in "{teamId}/{file}"',
    );
  });

  it("refuses other tenants' paths before any Storage call", async () => {
    const { client, calls } = fakeStorage({
      files: { "scoped/o2/u1/a.txt": "x" },
    });

    const storage = scoped.connect(client, { tenant: "o1" });

    const refused = {
      ok: false,
      error: { kind: "forbidden", table: "scoped" },
    };

    expect(await storage.upload(theirs, "x")).toMatchObject(refused);
    expect(await storage.upload("o2/u1/b.txt", "x")).toMatchObject(refused);
    expect(await storage.download(theirs)).toMatchObject(refused);
    expect(await storage.signedUrl(theirs)).toMatchObject(refused);
    expect(await storage.signedUrls([mine, theirs])).toMatchObject(refused);
    expect(await storage.remove([theirs])).toMatchObject(refused);
    expect(await storage.reserve(theirs)).toMatchObject(refused);
    expect(await storage.list({ organizationId: "o2" })).toMatchObject(refused);
    expect(storage.path(theirs)).toMatchObject({
      ok: false,
      error: {
        kind: "forbidden",
        message: 'Path "o2/u1/a.txt" belongs to another tenant',
      },
    });
    expect(calls).toEqual([]);
    expect(storage.path(mine)).toEqual({
      ok: true,
      data: "o1/u1/a.txt",
      error: null,
    });
    expect((await storage.upload(mine, "x")).ok).toBe(true);
  });

  it("lists only under the caller's tenant", async () => {
    const { client } = fakeStorage({
      files: { "scoped/o1/u1/a.txt": "x", "scoped/o2/u1/a.txt": "y" },
    });

    const listed = await scoped.connect(client, { tenant: "o1" }).list();

    expect(listed.ok && listed.data.map((object) => object.path)).toEqual([
      "o1/u1/a.txt",
    ]);
  });

  it("reads the tenant from the request context, and fails closed without one", async () => {
    const { client, calls } = fakeStorage();

    const fromClaims = scoped.connect(client, {
      context: { claims: { tenant_id: "o1" } },
    });

    expect((await fromClaims.upload(mine, "x")).ok).toBe(true);

    const fromContext = scoped.connect(client, { context: { tenant: "o2" } });

    expect(await fromContext.upload(mine, "x")).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });

    const custom = defineBucket({
      id: "scoped",
      path: "{organizationId}/{file}",
      tenant: { claim: "app_metadata.organization" },
    });

    expect(
      custom
        .connect(client, {
          context: { claims: { app_metadata: { organization: "o3" } } },
        })
        .path({ organizationId: "o3", file: "a" }).ok,
    ).toBe(true);

    const before = calls.length;
    const anonymous = scoped.connect(client, { context: {} });

    expect(await anonymous.list()).toMatchObject({
      ok: false,
      error: {
        kind: "forbidden",
        message:
          'No tenant for bucket "scoped": pass { context } or { tenant } to connect(), or { allTenants: true }',
      },
    });
    expect(await scoped.connect(client).upload(mine, "x")).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
    expect(calls).toHaveLength(before);
  });

  it("uses the tenant tenant() resolved from a custom claim path", async () => {
    const { client } = fakeStorage();

    const db = createSupabase(schema)
      .use(membershipsExtension({ claim: "app_metadata.organization" }))
      .connect(
        {
          name: "echo",
          execute: () => Promise.resolve(ok({ rows: [], count: null })),
        },
        { claims: { tenant_id: "o1", app_metadata: { organization: "o9" } } },
      );

    const storage = scoped.connect(client, { context: db.$context });

    expect(
      storage.path({ organizationId: "o9", userId: "u1", file: "a" }).ok,
    ).toBe(true);
    expect(storage.path(mine)).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
  });

  it("lets admin work cross tenants with allTenants", async () => {
    const { client } = fakeStorage();
    const admin = scoped.connect(client, { allTenants: true });

    expect((await admin.upload(theirs, "x")).ok).toBe(true);
    expect((await admin.upload(mine, "x")).ok).toBe(true);
  });
});

describe("path layouts", () => {
  const files = defineBucket({
    id: "files",
    path: [
      "{organizationId}/files/{fileId}/v{version}.{ext}",
      "{organizationId}/exports/{exportId}.zip",
      "{organizationId}/legacy/{...rest}",
    ],
    policy: "tenant",
    tenant: {},
  });

  it("builds with the template whose placeholders match the values", () => {
    expect(
      files.path({ organizationId: "o1", fileId: "f1", version: 2, ext: "pdf" })
        .data,
    ).toBe("o1/files/f1/v2.pdf");
    expect(files.path({ organizationId: "o1", exportId: "e1" }).data).toBe(
      "o1/exports/e1.zip",
    );
    expect(files.path({ organizationId: "o1", rest: "a/b/c.txt" }).data).toBe(
      "o1/legacy/a/b/c.txt",
    );
    expect(files.path({ organizationId: "o1" } as never).error).toMatchObject({
      kind: "invalid_input",
      message:
        'No path template of bucket "files" takes exactly {organizationId}',
    });
    expect(files.templates).toHaveLength(3);
    expect(files.template).toBe(
      "{organizationId}/files/{fileId}/v{version}.{ext}",
    );
    expect(files.params).toEqual([
      "organizationId",
      "fileId",
      "version",
      "ext",
      "exportId",
      "rest",
    ]);
  });

  it("matches a stored path against every template", () => {
    expect(files.match("o1/exports/e1.zip")).toEqual({
      organizationId: "o1",
      exportId: "e1",
    });
    expect(files.match("o1/legacy/a/b.txt")).toEqual({
      organizationId: "o1",
      rest: "a/b.txt",
    });

    for (const path of [
      "o1/legacy",
      "o1/legacy/",
      "o1/legacy/a//b",
      "o1/legacy/a/../b",
      "o1/legacy/./b",
      "/o1/legacy/a",
      "o1/other/a",
    ]) {
      expect(files.match(path)).toBeNull();
    }
  });

  it("refuses unsafe rest values", () => {
    for (const rest of ["", "a//b", "../a", "a/..", "/a", "a/", "a/naïve"]) {
      expect(files.path({ organizationId: "o1", rest }).error?.kind).toBe(
        "invalid_input",
      );
    }
  });

  it("prefixes the folder every fitting template shares", () => {
    expect(files.prefix({ organizationId: "o1" })).toBe("o1");
    expect(files.prefix({ organizationId: "o1", fileId: "f1" })).toBe(
      "o1/files/f1",
    );
    expect(files.prefix({ organizationId: "o1", rest: "a/b" })).toBe(
      "o1/legacy/a/b",
    );
  });

  it("checks writes against every template in SQL", () => {
    expect(files.sql()).toContain(
      "(name ~ '^[^/]+/files/[^/]+/v[^/]+\\.[^/]+$' or name ~ '^[^/]+/exports/[^/]+\\.zip$' or name ~ '^[^/]+/legacy/[^/]+(?:/[^/]+)*$')",
    );
    expect(files.sql()).toContain("split_part(name, '/', 1)");
  });

  it("refuses templates that put the policy segment in different places", () => {
    expect(() =>
      defineBucket({
        id: "x",
        path: ["{organizationId}/{file}", "shared/{organizationId}/{file}"],
        policy: "tenant",
      }),
    ).toThrow("needs {organizationId} at the same segment in every path");
    expect(() =>
      defineBucket({
        id: "x",
        path: ["{organizationId}/{file}", "shared/{file}"],
        tenant: {},
      }),
    ).toThrow('tenant.param {organizationId} is not in "shared/{file}"');
    expect(() => defineBucket({ id: "x", path: "{...rest}/x" })).toThrow(
      "must be the whole last segment",
    );
    expect(() =>
      defineBucket({ id: "x", path: "{organizationId}/a-{...rest}" }),
    ).toThrow("must be the whole last segment");
  });

  it("accepts stored paths of any template and keeps the tenant check", async () => {
    const { client } = fakeStorage({
      files: { "files/o1/legacy/2020/report.pdf": "x" },
    });

    const storage = files.connect(client, { tenant: "o1" });

    expect((await storage.download("o1/legacy/2020/report.pdf")).ok).toBe(true);
    expect(storage.path("o2/legacy/a.pdf")).toMatchObject({
      ok: false,
      error: { kind: "forbidden" },
    });
    expect(storage.path("o1/unknown/a.pdf")).toMatchObject({
      ok: false,
      error: { kind: "invalid_input" },
    });
    expect(
      (await storage.upload({ organizationId: "o1", exportId: "e1" }, "zip"))
        .ok,
    ).toBe(true);
  });

  it("enforces maxBytes on download and downloadStream and rejects non-positive signedUrl ttl", async () => {
    const { client } = fakeStorage({
      files: { "files/o1/legacy/2020/report.pdf": "0123456789" },
    });

    const storage = files.connect(client, { tenant: "o1" });

    // Within maxBytes succeeds
    expect(
      (await storage.download("o1/legacy/2020/report.pdf", { maxBytes: 10 }))
        .ok,
    ).toBe(true);

    // Exceeding maxBytes fails as invalid_request
    expect(
      await storage.download("o1/legacy/2020/report.pdf", { maxBytes: 5 }),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });

    // Non-positive maxBytes fails before dispatch
    expect(
      await storage.download("o1/legacy/2020/report.pdf", { maxBytes: 0 }),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });

    // Stream exceeding maxBytes errors the stream
    const streamed = await storage
      .downloadStream("o1/legacy/2020/report.pdf", { maxBytes: 4 })
      .orThrow();

    const reader = streamed.getReader();

    await expect(reader.read()).rejects.toThrow(/exceeded maxBytes/);

    // Non-positive signedUrl / signedUrls ttl fails before dispatch
    expect(
      await storage.signedUrl("o1/legacy/2020/report.pdf", { ttl: 0 }),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });
    expect(
      await storage.signedUrls(["o1/legacy/2020/report.pdf"], { ttl: -10 }),
    ).toMatchObject({ ok: false, error: { kind: "invalid_request" } });
  });
});
