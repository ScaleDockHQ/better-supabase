import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const TEAM = "33333333-3333-4333-8333-333333333333";
const ANN = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const BEN = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";

const ROLES = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

// The outbox makes every record a `perform`, the case where `found` lies.
const schemaOf = (): readonly string[] =>
  renderBlocks(["memberships", "permissions", "outbox", "teams"], {})
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const TEAMS: LiteLayout = {
  migrations: [ROLES, ...schemaOf()],
  seed: [
    `insert into auth.users (id) values ('${ANN}'), ('${BEN}') on conflict do nothing;
insert into better_supabase.memberships (organization_id, user_id) values
  ('${TENANT}', '${ANN}'), ('${TENANT}', '${BEN}');
insert into better_supabase.teams (id, tenant_id, name, slug)
  values ('${TEAM}', '${TENANT}', 'Support', 'support');`,
  ],
};

const db = liteLayouts([TEAMS]);

const check = (body: string): string => `do $$
declare
  v_ok boolean;
  v_events int;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
${body}
end $$;`;

const events = (type: string): string =>
  `select count(*) into v_events from better_supabase.outbox_events where type = '${type}';`;

describe("teams members with the outbox", () => {
  it("returns false and records nothing for a user not on the team", async () => {
    await db.run(
      TEAMS,
      check(`
  v_ok := better_supabase.delete_team_member('${TEAM}', '${BEN}');
  if v_ok then
    raise exception 'removing a user not on the team returned true';
  end if;
  ${events("team_member.deleted")}
  if v_events <> 0 then
    raise exception 'recorded % removals that never happened', v_events;
  end if;

  perform better_supabase.create_team_member('${TEAM}', '${ANN}');
  v_ok := better_supabase.delete_team_member('${TEAM}', '${ANN}');
  ${events("team_member.deleted")}
  if not v_ok or v_events <> 1 then
    raise exception 'a removal returned % with % events', v_ok, v_events;
  end if;`),
    );
  });

  it("records an addition once when the member is added again", async () => {
    await db.run(
      TEAMS,
      check(`
  perform better_supabase.create_team_member('${TEAM}', '${ANN}');
  perform better_supabase.create_team_member('${TEAM}', '${ANN}');
  ${events("team_member.added")}
  if v_events <> 1 then
    raise exception 'recorded % additions for one member', v_events;
  end if;`),
    );
  });
});
