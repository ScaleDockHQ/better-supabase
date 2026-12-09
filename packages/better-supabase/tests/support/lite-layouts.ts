import { afterAll, beforeAll, expect } from "vitest";

import type { PgliteConnection } from "../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../src/lite/runtime.ts";

/** What one database is booted from: migrations, then seed SQL. */
export interface LiteLayout {
  readonly migrations: readonly string[];
  readonly seed?: readonly string[];
}

export interface LiteLayouts {
  /**
   * Runs `check` on the database booted for `layout` inside a transaction that
   * is rolled back, so each check sees the database as booted. A check that
   * raises rejects with the Postgres error. The layout must be one the file
   * passed to `liteLayouts`.
   */
  run(layout: LiteLayout, check: string): Promise<void>;
}

/**
 * Booting migrates and seeds PGlite in process: a layout takes seconds, and up
 * to ten times that on a loaded CI runner with coverage.
 */
const BOOT_TIMEOUT_PER_LAYOUT = 60_000;

const keyOf = (layout: LiteLayout): string =>
  JSON.stringify([layout.migrations, layout.seed ?? []]);

/**
 * Boots one PGlite database per distinct layout for the whole file, in
 * `beforeAll`, and closes them in `afterAll`. Tests share the databases, so a
 * check must not commit, start its own transaction or change anything a
 * rollback keeps: sequence values and `set_config(..., false)` outlive it. Use
 * `liteStack` for a test that needs any of these.
 */
export function liteLayouts(layouts: readonly LiteLayout[]): LiteLayouts {
  const booted = new Map<string, PgliteConnection>();

  beforeAll(
    async () => {
      const lite = await getLite();

      if (!lite) {
        throw new Error("@supabase/lite is a devDependency of these tests");
      }

      for (const layout of layouts) {
        const key = keyOf(layout);

        if (booted.has(key)) {
          continue;
        }

        const connection = await lite.createPgliteConnection();

        booted.set(key, connection);
        await new lite.App({
          connection,
          auth: {
            enabled: true,
            jwt_secret: "x".repeat(32),
            publishable_key: "sb_publishable_test",
            secret_key: "sb_secret_test",
          },
        }).init();
        await migrateLite(connection, layout.migrations);

        for (const seed of layout.seed ?? []) {
          if (seed.trim() !== "") {
            await connection.driver.exec(seed);
          }
        }

        // The boot check: the database answers once migrated and seeded.
        expect(
          (await connection.driver.query("select 1 as ok")).rows,
        ).toStrictEqual([{ ok: 1 }]);
      }
    },
    BOOT_TIMEOUT_PER_LAYOUT * new Set(layouts.map(keyOf)).size,
  );

  afterAll(async () => {
    await Promise.all([...booted.values()].map((c) => c.close()));
  });

  return {
    async run(layout, check) {
      const connection = booted.get(keyOf(layout));

      if (!connection) {
        throw new Error(
          "no database was booted for this layout; pass it to liteLayouts",
        );
      }

      await connection.driver.exec("begin");

      try {
        await connection.driver.exec(check);
      } finally {
        await connection.driver.exec("rollback");
      }
    },
  };
}
