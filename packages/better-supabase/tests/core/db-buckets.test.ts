import { describe, expect, expectTypeOf, it } from "vitest";

import type { BucketClient, ImageVariant } from "../../src/storage/index.ts";

import { createSupabase } from "../../src/core/define.ts";
import { ok } from "../../src/core/result.ts";
import { avatarBucket, defineBucket } from "../../src/storage/index.ts";
import { schema } from "../fixtures/generated-camel.ts";

const logos = defineBucket({
  id: "logos",
  path: "{organizationId}/{customerId}/logo.webp",
});

const avatars = defineBucket({ id: "avatars", path: "{userId}/avatar.webp" });
const betterSupabase = createSupabase(schema).buckets({ logos, avatars });
const storage = { from: () => ({}) } as never;

const executor = {
  name: "fake",
  execute: async () => ok({ rows: [], count: 0 }),
};

describe("db.$buckets", () => {
  it("connects each registered bucket to the storage of the db", () => {
    const db = betterSupabase.connect(executor, {}, { storage });

    expect(Object.keys(db.$buckets)).toEqual(["logos", "avatars"]);
    expect(db.$buckets.logos.bucket).toBe(logos);
    expect(db.$buckets.avatars.bucket).toBe(avatars);
  });

  it("creates the clients once per db", () => {
    const db = betterSupabase.connect(executor, {}, { storage });

    expect(db.$buckets).toBe(db.$buckets);

    const scoped = db.$with({});

    expect(scoped.$buckets).toBe(scoped.$buckets);
    expect(scoped.$buckets).not.toBe(db.$buckets);
  });

  it("types the clients by bucket", () => {
    const db = betterSupabase.connect(executor, {}, { storage });

    expectTypeOf(db.$buckets.logos).toEqualTypeOf<
      BucketClient<"{organizationId}/{customerId}/logo.webp", "logos">
    >();

    const photos = avatarBucket();

    expectTypeOf(
      createSupabase(schema)
        .buckets({ photos })
        .connect(executor, {}, { storage }).$buckets.photos,
    ).toEqualTypeOf<
      BucketClient<"{userId}/avatar-{version}.{ext}", "avatars", ImageVariant>
    >();

    // @ts-expect-error not registered
    Object.is(db.$buckets.other, undefined);
    // @ts-expect-error a definition without buckets has no $buckets
    Object.is(createSupabase(schema).connect(executor).$buckets, undefined);
  });
});
