import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = ["organizations", "catalog", "assets", "inventory", "outbox"];

const layout = (serialAssets: unknown): BlockSqlLayout => ({
  modules: { inventory: { options: { serialAssets } } },
});

interface Received {
  readonly assetId: string;
  readonly movementId: string;
  readonly serial: string;
}

describe.skipIf(!live)("inventory serial assets in Postgres", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  /** A tenant with a serial-tracked variant and a warehouse. */
  const setup = async (serialAssets: unknown, before?: string) => {
    const s = await BlockSession.open(pool);

    if (before !== undefined) {
      await s.rows(before);
    }

    await s.install(MODULES, layout(serialAssets));
    const owner = await s.user("serial-owner");
    const tenant = await s.organization(owner, {});
    await s.as(owner);

    const product = await s.value<{ id: string }>(
      "better_supabase.upsert_product($1, null, 'DRILL', null, null, 'physical')",
      [tenant],
    );

    const variant = await s.value<{ id: string }>(
      "better_supabase.upsert_variant($1, null, 'DRILL', '{}'::uuid[], null, null, null, true, false)",
      [product.id],
    );

    await s.value(
      "better_supabase.set_stock_item($1, null, null, 'serial', null, null, null)",
      [variant.id],
    );

    const warehouse = await s.value<{ id: string }>(
      "better_supabase.upsert_location($1, null, 'WH-1', 'WH-1', 'warehouse')",
      [tenant],
    );

    const receive = (serial: string, key: string) =>
      s.value<Received>(
        "better_supabase.receive_asset_unit($1, $2, $3, $4, $5::jsonb, null, null, null, $6)",
        [
          tenant,
          variant.id,
          warehouse.id,
          serial,
          JSON.stringify({ kind: "drill", name: `Drill ${serial}` }),
          key,
        ],
      );

    const onHand = async () =>
      (
        await s.rows<{ n: number }>(
          "select coalesce(sum(on_hand), 0)::int as n from better_supabase.stock_levels where variant_id = $1",
          [variant.id],
        )
      )[0]!.n;

    const linked = async (serial: string) =>
      (
        await s.rows<{ asset_id: string | null }>(
          "select asset_id::text from better_supabase.stock_serials where variant_id = $1 and serial = $2",
          [variant.id, serial],
        )
      )[0]?.asset_id;

    return {
      s,
      tenant,
      variant: variant.id,
      warehouse: warehouse.id,
      receive,
      onHand,
      linked,
    };
  };

  it("creates the asset with create_asset and replays a retried receipt", async () => {
    const env = await setup(true);

    try {
      const first = await env.receive("SN-1", "receipt-1");

      expect(first.assetId).toEqual(expect.any(String));
      expect(first.movementId).toEqual(expect.any(String));
      expect(await env.linked("SN-1")).toBe(first.assetId);
      expect(await env.onHand()).toBe(1);

      expect(await env.receive("SN-1", "receipt-1")).toEqual(first);
      expect(await env.onHand()).toBe(1);
    } finally {
      await env.s.close();
    }
  });

  it("calls the upsertAsset function and receives the unit once", async () => {
    const env = await setup(
      { upsertAsset: "public.upsert_unit_asset" },
      `create function public.upsert_unit_asset(tenant uuid, variant uuid, serial text, asset jsonb)
returns jsonb
language sql
as $$ select jsonb_build_object('id', gen_random_uuid(), 'serial', serial) $$`,
    );

    try {
      const first = await env.receive("SN-2", "receipt-2");

      expect(first.assetId).toEqual(expect.any(String));
      expect(await env.linked("SN-2")).toBe(first.assetId);
      expect(await env.onHand()).toBe(1);

      expect(await env.receive("SN-2", "receipt-2")).toEqual(first);
      expect(await env.onHand()).toBe(1);
    } finally {
      await env.s.close();
    }
  });

  it("refuses an upsertAsset result without an id", async () => {
    const env = await setup(
      { upsertAsset: "public.upsert_unit_asset" },
      `create function public.upsert_unit_asset(tenant uuid, variant uuid, serial text, asset jsonb)
returns jsonb
language sql
as $$ select '{}'::jsonb $$`,
    );

    try {
      expect(
        await env.s.hint(
          "better_supabase.receive_asset_unit($1, $2, $3, 'SN-3', '{}'::jsonb)",
          [env.tenant, env.variant, env.warehouse],
        ),
      ).toBe("INVENTORY_ASSET_HOOK_INVALID");
      expect(await env.onHand()).toBe(0);
    } finally {
      await env.s.close();
    }
  });
});
