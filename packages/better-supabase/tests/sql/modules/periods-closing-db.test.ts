import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks as render } from "../../../src/sql/render.ts";

const TENANT = "55555555-5555-4555-8555-555555555555";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

/**
 * `can` that holds every permission except `periods.post_closing`, or all of
 * them.
 */
const can = (everything: boolean): string => `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select ${everything ? "true" : "permission <> 'periods.post_closing'"} $$;
`;

const AS_SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const AS_MEMBER = `perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);`;

let connection: PgliteConnection | undefined;

async function exec(sql: string): Promise<void> {
  await connection?.driver.exec(sql);
}

describe("the closing period state on Postgres", { timeout: 60_000 }, () => {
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

    const files = render(["organizations", "outbox", "audit", "periods"], {});

    await migrateLite(connection, [
      ROLES,
      ...files.filter((file) => file.kind === "schema").map((f) => f.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("stops normal posts, lets the post-closing holder through and locks them out", async () => {
    await exec(can(false));

    await expect(
      exec(`do $$
declare
  v_period uuid;
begin
  ${AS_SERVICE}
  v_period := (better_supabase.create_period('${TENANT}', 'fiscal', '2026-03-01', '2026-03-31') ->> 'id')::uuid;
  perform better_supabase.create_period('${TENANT}', 'fiscal', '2026-04-01', '2026-04-30');
  if better_supabase.start_period_closing(v_period) ->> 'status' <> 'closing'
    or better_supabase.start_period_closing(v_period) ->> 'status' <> 'closing' then
    raise exception 'closing';
  end if;
  ${AS_MEMBER}
  if better_supabase.period_is_open('${TENANT}', 'fiscal', '2026-03-15') then
    raise exception 'a member without periods.post_closing posted into a closing period';
  end if;
  if not better_supabase.period_is_open('${TENANT}', 'fiscal', '2026-04-15') then
    raise exception 'an open period refused a member';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();

    await exec(can(true));

    await expect(
      exec(`do $$
declare
  v_period uuid := (select id from better_supabase.periods where tenant_id = '${TENANT}' and starts_on = '2026-03-01');
begin
  ${AS_MEMBER}
  if not better_supabase.period_is_open('${TENANT}', 'fiscal', '2026-03-15') then
    raise exception 'the post-closing holder was refused';
  end if;
  if better_supabase.lock_period(v_period) ->> 'status' <> 'locked' then
    raise exception 'lock did not lock';
  end if;
  if better_supabase.period_is_open('${TENANT}', 'fiscal', '2026-03-15') then
    raise exception 'lock did not stop the post-closing holder';
  end if;
  if jsonb_array_length(better_supabase.start_ended_periods_closing('${TENANT}', '2026-05-01', 'fiscal')) <> 1
    or jsonb_array_length(better_supabase.start_ended_periods_closing('${TENANT}', '2026-05-01', 'fiscal')) <> 0 then
    raise exception 'ended periods did not move once';
  end if;
  if (select status from better_supabase.periods where tenant_id = '${TENANT}' and starts_on = '2026-04-01') <> 'closing' then
    raise exception 'april not closing';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
