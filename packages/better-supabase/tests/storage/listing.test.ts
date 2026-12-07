import { describe, expect, it } from "vitest";

import type { StorageBucketApi } from "../../src/storage/storage-api.ts";

import { DbException } from "../../src/core/errors.ts";
import { folderLister } from "../../src/storage/listing.ts";
import { fakeStorage, storageError } from "../fixtures/fake-storage.ts";

const listerOf = (options: Parameters<typeof fakeStorage>[0]) => {
  const { client, calls } = fakeStorage(options);
  const api = (): StorageBucketApi => client.storage.from("docs");

  return { page: folderLister(api, "docs"), calls };
};

describe("folderLister", () => {
  it("throws the mapped error of a failed list v1 page", async () => {
    const { page } = listerOf({
      v1: true,
      fail: { list: storageError("denied", { statusCode: "403" }) },
    });

    await expect(page("o1", undefined, undefined)).rejects.toMatchObject({
      error: { kind: "forbidden", table: "docs" },
    });
  });

  it("throws when listV2 rejects with an error that is not unsupported", async () => {
    const { page, calls } = listerOf({
      throws: { listV2: storageError("busy", { statusCode: "503" }) },
    });

    await expect(page("o1", undefined, undefined)).rejects.toBeInstanceOf(
      DbException,
    );
    expect(calls.map((call) => call.method)).toEqual(["listV2"]);
  });

  it("does not fall back to v1 on a later cursor page", async () => {
    const { page, calls } = listerOf({
      fail: {
        listV2: storageError("not available", {
          statusCode: "400",
          code: "FeatureNotEnabled",
        }),
      },
    });

    await expect(page("o1", "o1/a.txt", undefined)).rejects.toMatchObject({
      error: { kind: "unsupported" },
    });
    expect(calls.map((call) => call.method)).toEqual(["listV2"]);
  });

  it("keeps entries with the same path next to each other", async () => {
    const entry = {
      id: "1",
      metadata: null,
      created_at: null,
      updated_at: null,
    };

    const api = (): StorageBucketApi => ({
      ...fakeStorage({ v1: true }).client.storage.from("docs"),
      list: () =>
        Promise.resolve({
          data: [
            { ...entry, name: "a.txt" },
            { ...entry, name: "a.txt" },
          ],
          error: null,
        }),
    });

    const listed = await folderLister(api, "docs")("o1", undefined, undefined);

    expect(listed.entries.map((item) => item.path)).toEqual([
      "o1/a.txt",
      "o1/a.txt",
    ]);
  });
});
