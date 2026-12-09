import { describe, expect, it } from "vitest";

import { renderBlocks as render } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";
import { renderBlocks } from "../app-columns.ts";

const sql = renderBlocks(["projects", "tasks", "outbox"])
  .filter((file) => file.module === "projects")
  .map((file) => file.contents)
  .join("\n");

describe("projects glue module", () => {
  it("posts an update, rolls initiative health and refuses a parent cycle", () => {
    expect(sql).toContain("save_project_update");
    expect(sql).toContain("set_project_health");
    expect(sql).toContain("on_track");
    expect(sql).toContain("with recursive chain");
    expect(sql).toContain("initiative.deleted");
    expect(sql).toContain("initiatives.manage");
  });
});

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

/** Boots PGlite with the projects block and runs `check` as a seed. */
async function run(check: string): Promise<void> {
  const files = render(["projects", "tasks", "outbox"], {});

  const of = (kind: string) =>
    files.filter((file) => file.kind === kind).map((file) => file.contents);

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [ROLES, ...of("schema")],
    seed: [...of("data"), ALLOW, check],
  });

  expect(stack.url).not.toBe("");
}

// Everyone may do everything: these tests are about the functions' SQL.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

describe("initiatives on Postgres", { timeout: 60_000 }, () => {
  it("saves, archives and removes an initiative", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid;
begin
  ${SERVICE}
  v_id := (better_supabase.save_initiative('${TENANT}', null, '{"name": "Launch"}') ->> 'id')::uuid;
  if not better_supabase.archive_initiative(v_id, true) then
    raise exception 'not archived';
  end if;
  if not better_supabase.remove_initiative(v_id) then
    raise exception 'not removed';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("records initiative.archived when the flag is set and initiative.restored when it clears", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid;
  v_events text[];
begin
  ${SERVICE}
  v_id := (better_supabase.save_initiative('${TENANT}', null, '{"name": "Launch"}') ->> 'id')::uuid;
  perform better_supabase.archive_initiative(v_id, true);
  perform better_supabase.archive_initiative(v_id, true);
  perform better_supabase.archive_initiative(v_id, false);
  perform better_supabase.archive_initiative(v_id, false);
  -- One transaction: every event has the same time, so compare them sorted.
  select array_agg(e.type order by e.type) into v_events
  from better_supabase.outbox_events e where e.type like 'initiative.%';
  if v_events is distinct from array['initiative.archived', 'initiative.created', 'initiative.restored'] then
    raise exception 'events %', v_events;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
