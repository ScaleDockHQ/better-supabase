import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { upgradePlan } from "../../../src/sql/upgrade.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const MODERATOR = "00000000-0000-4000-8000-0000000000a1";
const AUTHOR = "00000000-0000-4000-8000-0000000000a2";
const BOOT = { timeout: 120_000 };

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

// Every member may do everything; the checks under test are the DSA ones.
const ALLOW = `create or replace function better_supabase.member_can(member uuid, tenant uuid, permission text)
returns boolean language sql stable as $$ select true $$;`;

const as = (user: string): string =>
  `select set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', '${user}')::text, false);
select set_config('request.jwt.claim.role', 'authenticated', false);
select set_config('request.jwt.claim.sub', '${user}', false);`;

describe("moderation DSA functions on PGlite", BOOT, () => {
  let connection: PgliteConnection | undefined;

  const one = async (sql: string): Promise<unknown> => {
    const result = await connection?.driver.query(sql);
    const row = result?.rows[0];

    return row === undefined || row === null
      ? undefined
      : Object.values(row)[0];
  };

  const failure = async (sql: string): Promise<string> => {
    try {
      await connection?.driver.query(sql);
    } catch (error) {
      return String(error);
    }

    return "returned";
  };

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

    const schema = renderBlocks(["moderation"])
      .filter((file) => file.kind === "schema")
      .map((file) => file.contents);

    await migrateLite(connection, [ROLES, ...schema]);
    await connection.driver.exec(
      `${ALLOW}
insert into auth.users (id) values ('${MODERATOR}'), ('${AUTHOR}');
insert into better_supabase.moderation_items (tenant_id, subject_type, subject_id, author_id)
values ('${TENANT}', 'comment', 'c1', '${AUTHOR}');
${as(MODERATOR)}`,
    );
  }, BOOT.timeout);

  afterAll(async () => {
    await connection?.close();
  });

  it("refuses a notice without the notifier's good faith", async () => {
    expect(
      await failure(
        `select better_supabase.submit_notice('${TENANT}', 'comment', 'c1', 'Illegal')`,
      ),
    ).toContain("Article 16(2)(d)");

    const notice = await one(
      `select better_supabase.submit_notice('${TENANT}', 'comment', 'c1', 'Illegal', good_faith => true)`,
    );

    expect(notice).toMatchObject({ goodFaith: true, trusted: false });
  });

  it("issues a statement with a category, a scope and the notice it followed", async () => {
    const item = await one(
      `select id from better_supabase.moderation_items where subject_id = 'c1'`,
    );

    const notice = await one(
      `select id from better_supabase.moderation_notices where subject_id = 'c1'`,
    );

    expect(
      await failure(
        `select better_supabase.issue_statement('${String(item)}', 'removal', 'Facts', 'Law')`,
      ),
    ).toContain("Transparency Database category");
    expect(
      await failure(
        `select better_supabase.issue_statement('${String(item)}', 'removal', 'Facts', 'Law', category => 'violence', ends_at => now() + interval '1 day')`,
      ),
    ).toContain("no end date");
    expect(
      await failure(
        `select better_supabase.issue_statement('${String(item)}', 'demotion', 'Facts', 'Law', category => 'violence', territorial_scope => array['Netherlands'])`,
      ),
    ).toContain("ISO 3166-1");

    const statement = await one(
      `select better_supabase.issue_statement('${String(item)}', 'account_suspension', 'Facts', 'Law', category => 'scams_and_fraud', territorial_scope => array['nl', 'DE', 'NL'], ends_at => now() + interval '7 days', notice_id => '${String(notice)}')`,
    );

    expect(statement).toMatchObject({
      category: "scams_and_fraud",
      source: "notice",
      noticeId: notice,
      territorialScope: ["DE", "NL"],
    });

    const own = await one(
      `select better_supabase.issue_statement('${String(item)}', 'demotion', 'Facts', null, 'Terms 4.1', category => 'other_violation_tc')`,
    );

    expect(own).toMatchObject({
      source: "own_initiative",
      territorialScope: ["EU"],
      endsAt: null,
    });
  });

  it("reports categories, sources and the median time to action", async () => {
    await connection?.driver.exec(
      `update better_supabase.moderation_notices set status = 'actioned', decided_at = created_at + interval '90 minutes'`,
    );

    const csv = String(
      await one(
        `select better_supabase.transparency_report('${TENANT}', now() - interval '1 day', now() + interval '1 day')`,
      ),
    );

    expect(csv).toContain("notices,median_hours_to_action,1.50");
    expect(csv).toContain("statement_categories,scams_and_fraud,1");
    expect(csv).toContain("statement_sources,own_initiative,1");
    expect(csv).not.toContain("median_hours_to_decision");
  });

  it("runs the upgrade from version 3 on the current tables", async () => {
    const [plan] = upgradePlan([{ module: "moderation", version: 3 }]);
    const step = plan?.steps.find((each) => each.from === 3)?.sql ?? "";

    expect(step).toContain("add column if not exists");

    await connection?.driver.exec(step);
  });
});
