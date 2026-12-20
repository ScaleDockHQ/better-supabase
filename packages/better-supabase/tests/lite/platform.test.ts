import { describe, expect, it } from "vitest";

import type { LiteApp, LiteConnection } from "../../src/lite/runtime.ts";

import {
  attachLiteStorageAdapter,
  createMemoryStorageAdapter,
  migrateLite,
} from "../../src/lite/runtime.ts";

function connection(pglite: boolean): {
  readonly sent: string[];
  readonly connection: LiteConnection;
} {
  const sent: string[] = [];

  const base: LiteConnection = {
    createMigrator: (sql) => {
      sent.push(sql);

      return { migrate: () => Promise.resolve() };
    },
    translateDdl: () => Promise.resolve(""),
    transaction: () => Promise.resolve(),
    close: () => Promise.resolve(),
  };

  // SAFETY: PGlite connections carry a `driver`; the shim check reads only that key.
  const withDriver = { ...base, driver: {} } as unknown as LiteConnection;

  return { sent, connection: pglite ? withDriver : base };
}

describe("migrateLite", () => {
  it("adds the Realtime and Storage tables a schema uses and does not create", async () => {
    const { sent, connection: lite } = connection(true);

    await migrateLite(lite, [
      "create policy p on realtime.messages using (true);",
      "create policy q on storage.objects using (true);",
    ]);

    expect(sent[0]).toContain("create table if not exists realtime.messages");
    expect(sent[0]).toContain("create table if not exists storage.objects");
  });

  it("leaves a schema that creates its own tables alone", async () => {
    const { sent, connection: lite } = connection(true);

    await migrateLite(lite, [
      "create schema realtime; create table realtime.messages (id int);",
    ]);

    expect(sent[0]).not.toContain("if not exists realtime.messages");
  });

  it("adds nothing for a schema that names neither, or on another driver", async () => {
    const plain = connection(true);
    await migrateLite(plain.connection, ["create table t (id int);"]);

    expect(plain.sent[0]).toBe("create table t (id int);");

    const other = connection(false);
    await migrateLite(other.connection, ["select realtime.topic();"]);

    expect(other.sent[0]).toBe("select realtime.topic();");

    await migrateLite(other.connection, [" "]);

    expect(other.sent).toHaveLength(1);
  });

  it("omits the storage shim when storageEnabled is true", async () => {
    const { sent, connection: lite } = connection(true);

    await migrateLite(
      lite,
      ["create policy q on storage.objects using (true);"],
      { storageEnabled: true },
    );

    expect(sent[0]).not.toContain("create table if not exists storage.objects");
  });
});

describe("createMemoryStorageAdapter", () => {
  it("supports upload, head, get, copy, delete, deleteObjects, and privateAssetUrl", async () => {
    const adapter = createMemoryStorageAdapter();

    const app: LiteApp = {
      init: () => Promise.resolve(),
      fetch: () => Promise.resolve(new Response()),
    };

    attachLiteStorageAdapter(app, adapter);

    expect(Object.getOwnPropertyDescriptor(app, "_storageAdapter")?.value).toBe(
      adapter,
    );

    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new Uint8Array([104, 105]));
        controller.close();
      },
    });

    const m1 = await adapter.uploadObject(
      "b",
      "a.bin",
      undefined,
      stream,
      "",
      "",
    );

    expect(m1).toMatchObject({
      mimetype: "application/octet-stream",
      cacheControl: "no-cache",
      size: 2,
    });

    await adapter.uploadObject(
      "b",
      "b.txt",
      "v1",
      new Blob(["hello"]),
      "text/plain",
      "max-age=60",
    );
    await adapter.uploadObject(
      "b",
      "c.bin",
      undefined,
      new Uint8Array([1, 2, 3]),
      "application/octet-stream",
      "no-store",
    );

    expect((await adapter.headObject("b", "b.txt", "v1")).size).toBe(5);
    expect((await adapter.headObject("b", "b.txt", "v-miss")).size).toBe(5);
    expect(
      (await adapter.getObject("b", "c.bin", undefined)).httpStatusCode,
    ).toBe(200);
    await expect(adapter.headObject("b", "missing", undefined)).rejects.toThrow(
      "Object not found",
    );
    await expect(adapter.getObject("b", "missing", undefined)).rejects.toThrow(
      "Object not found",
    );

    const copied = await adapter.copyObject(
      "b",
      "b.txt",
      "v1",
      "b",
      "copy.txt",
      "v2",
    );

    expect(copied.httpStatusCode).toBe(200);
    expect((await adapter.headObject("b", "copy.txt", "v2")).size).toBe(5);
    await expect(
      adapter.copyObject("b", "missing", undefined, "b", "x", undefined),
    ).rejects.toThrow("Object not found");

    await adapter.deleteObject("b", "b.txt", "v1");

    await expect(adapter.headObject("b", "b.txt", "v1")).rejects.toThrow(
      "Object not found",
    );

    await adapter.deleteObjects("b", ["copy.txt", "a.bin"]);

    await expect(adapter.headObject("b", "copy.txt", "v2")).rejects.toThrow(
      "Object not found",
    );
    expect((await adapter.headObject("b", "c.bin", undefined)).size).toBe(3);

    expect(await adapter.privateAssetUrl("b", "c.bin", undefined)).toBe(
      "memory://b/c.bin",
    );
  });
});
