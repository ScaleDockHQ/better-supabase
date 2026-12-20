import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

describe.skipIf(!live)("asset custody and holds in Postgres", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  it("holds, hands over, lists and releases an asset without ambiguous columns", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "outbox", "assets"], {
        modules: { assets: { options: { custody: true, holds: true } } },
      });
      const owner = await s.user("custody-owner");
      const tenant = await s.organization(owner, {});
      await s.as(owner);

      const asset = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'room', 'Room 1')",
        [tenant],
      );

      const hold = await s.value<string>(
        "better_supabase.hold_asset($1, tstzrange('2030-04-01 09:00+00', '2030-04-03 09:00+00', '[)'), 'rental', 'rental', 'stay-1')",
        [asset.id],
      );

      expect(hold).toEqual(expect.any(String));
      expect(
        await s.value<string>(
          "better_supabase.hold_asset($1, tstzrange('2030-04-01 09:00+00', '2030-04-03 09:00+00', '[)'), 'rental', 'rental', 'stay-1')",
          [asset.id],
        ),
      ).toBe(hold);

      const custody = await s.value<{ id: string }>(
        "better_supabase.set_asset_custody($1, 'customer', 'guest', 'checkout')",
        [asset.id],
      );

      expect(custody.id).toEqual(expect.any(String));

      await s.value(
        "better_supabase.set_asset_custody($1, 'customer', 'guest-2', 'checkout')",
        [asset.id],
      );

      const history = await s.value<unknown[]>(
        "better_supabase.list_asset_custody($1)",
        [asset.id],
      );

      expect(JSON.stringify(history)).toContain("guest-2");

      expect(
        await s.value<number>(
          "better_supabase.release_asset_holds('rental', 'stay-1')",
        ),
      ).toBe(1);
      expect(
        await s.value<boolean>("better_supabase.release_asset_custody($1)", [
          asset.id,
        ]),
      ).toBe(true);
    } finally {
      await s.close();
    }
  });
});
