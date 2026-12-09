import type { SupabaseClient } from "@supabase/supabase-js";

import { describe, expectTypeOf, it } from "vitest";

import type { Schema } from "../../../src/schema/types.ts";
import type { Functions, Models } from "../../fixtures/generated-camel.ts";

import { updatedAtExtension } from "../../../src/blocks/updated-at/index.ts";
import { createSupabase } from "../../../src/core/define.ts";

declare const client: SupabaseClient;

type RequiredKeys<T> = {
  [K in keyof T]-?: {} extends Pick<T, K> ? never : K;
}[keyof T];

/** The model keys whose Insert requires a column the named flag fills. */
type FillerRequired<M, Flag extends string, Columns extends string> = {
  [K in keyof M]: M[K] extends {
    readonly Insert: infer I;
    readonly Flags: infer F;
  }
    ? [I] extends [never]
      ? never
      : F extends { readonly [P in Flag]: true }
        ? Extract<RequiredKeys<I>, Columns> extends never
          ? never
          : K
        : never
    : never;
}[keyof M];

/**
 * An auto-updatable view over `locations` with `stamp: "trigger"`, as `gen`
 * emits it. The view reports no defaults, so before the fix its Insert required
 * `createdAt` and `updatedAt` while the extension refused them.
 */
type LocationsView = Omit<Models["locations"], "Insert"> & {
  Insert: {
    id?: string;
    organizationId: string;
    customerId: string;
    label: string;
    city?: string | null;
    isPrimary?: boolean;
    createdAt?: string;
    updatedAt?: string;
  };
};

type ViewModels = Models & { locationsView: LocationsView };

declare const schema: Schema<ViewModels, unknown, Functions>;

const db = createSupabase(schema)
  .use(updatedAtExtension({ stamp: "trigger" }))
  .connect(client);

const row = { organizationId: "o", customerId: "c", label: "HQ" };

describe("columns a repository extension fills", () => {
  it("are never required on a generated Insert", () => {
    expectTypeOf<
      FillerRequired<Models, "timestamps", "createdAt" | "updatedAt">
    >().toEqualTypeOf<never>();
    expectTypeOf<
      FillerRequired<Models, "actor", "createdBy" | "updatedBy">
    >().toEqualTypeOf<never>();
    expectTypeOf<
      FillerRequired<ViewModels, "timestamps", "createdAt" | "updatedAt">
    >().toEqualTypeOf<never>();
  });

  it("can be left out of every write on a table and a view", () => {
    db.locations.create(row);
    db.locations.create([row]);
    db.locations.upsert(row);
    db.locations.update("l", { label: "HQ" });
    db.locationsView.create(row);
    db.locationsView.create([row]);
    db.locationsView.upsert(row);
    db.locationsView.update("l", { label: "HQ" });
  });

  it("type a value with override the same way on both", () => {
    const stamped = { ...row, createdAt: "2020-01-01T00:00:00Z" };

    db.locations.create(stamped, { override: true });
    db.locationsView.create(stamped, { override: true });
    db.locations.upsert([stamped], { override: true });
    db.locationsView.upsert([stamped], { override: true });
    db.locationsView.update(
      "l",
      { updatedAt: "2020-01-01T00:00:00Z" },
      { override: true },
    );
  });
});
