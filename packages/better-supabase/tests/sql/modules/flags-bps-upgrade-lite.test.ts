import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const BOOT = { timeout: 120_000 };

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists extensions;`;

// The flags 4 to 5 step rewrites stored revisions from percent to basis
// points. It runs here on real Postgres, because operator precedence (`-`
// binds tighter than `->`) only shows when the SQL is parsed.
describe("flags percent to basis points upgrade on PGlite", BOOT, () => {
  let connection: PgliteConnection | undefined;

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();

    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const schema = renderBlocks(["flags"])
      .filter((file) => file.kind === "schema")
      .map((file) => file.contents);

    await migrateLite(connection, [ROLES, ...schema]);
  }, BOOT.timeout);

  afterAll(async () => {
    await connection?.close();
  });

  it("converts a stored revision's percentages", async () => {
    const old = {
      rollout_percentage: 12.5,
      rollout_variants: [{ variant: "on", weight: 50 }],
      rollout_schedule: {
        finalPercentage: 100,
        steps: [{ percentage: 25, durationSeconds: 60 }],
      },
    };

    await connection?.driver.exec(
      `insert into better_supabase.flag_revisions (flag_key, revision, definition)
values ('beta', 1, '${JSON.stringify(old)}'::jsonb);`,
    );

    const [plan] = upgradePlan([{ module: "flags", version: 4 }]);
    const step = plan?.steps.find((each) => each.from === 4)?.sql ?? "";

    expect(step).toContain("rollout_bps");

    await connection?.driver.exec(step);

    const result = await connection?.driver.query(
      "select definition from better_supabase.flag_revisions where flag_key = 'beta'",
    );

    expect(result?.rows[0]).toEqual({
      definition: {
        rollout_bps: 1250,
        rollout_variants: [{ variant: "on", weightBps: 5000 }],
        rollout_schedule: {
          finalBps: 10_000,
          steps: [{ bps: 2500, durationSeconds: 60 }],
        },
      },
    });
  });
});
