import { describe, expect, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;`;

type Layout = Parameters<typeof renderBlocks>[1];

// PGlite has no btree_gist, and the checks here don't use what needs it. The
// recurrence file sorts after maintenance, whose SQL functions read it.
const layoutOf = (modules: readonly string[], layout: Layout): LiteLayout => {
  const files = renderBlocks([...modules, "recurrence"], layout);

  const schema = files
    .filter((file) => file.kind === "schema")
    .map((file) => ({
      module: file.module,
      contents: file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(
          /,\s*constraint \S+ exclude using gist \([^;]*?\)\s*where \([^)]*\)/gu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    }));

  const last = schema.filter((file) => file.module === "maintenance");

  return {
    migrations: [
      PRELUDE,
      ...schema
        .filter((file) => file.module !== "maintenance")
        .map((file) => file.contents),
      ...last.map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      `insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');`,
    ],
  };
};

const options = (more: Record<string, unknown>): Layout => ({
  modules: { maintenance: { options: more } },
});

const ORDERS = ["dispatch", "qualifications", "maintenance"];

const ON = layoutOf(ORDERS, options({ requalifyOnCompletion: true }));
const OFF = layoutOf(ORDERS, {});

const TASKS = layoutOf(
  ["tasks", "qualifications", "maintenance"],
  options({ requalifyOnCompletion: true, workItems: "tasks" }),
);

const db = liteLayouts([ON, OFF, TASKS]);

const SERVICE = `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const AS_ALICE = `
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${ALICE}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);`;

const check = (body: string): string => `do $$
declare
  v_grant uuid;
  v_plan uuid;
  v_work uuid;
  v_hint text;
begin${SERVICE}
  perform better_supabase.upsert_qualification_type('${TENANT}', 'welder', 'Welder', array['member']);
  v_grant := (better_supabase.grant_qualification('${TENANT}', 'welder', 'member', '${ALICE}') ->> 'id')::uuid;
  v_plan := (better_supabase.create_maintenance_plan('${TENANT}', jsonb_build_object(
    'title', 'Weld inspection', 'kind', 'time', 'everyDays', 30, 'requiredQualifications', jsonb_build_array('welder'))) ->> 'id')::uuid;
  update better_supabase.maintenance_plans set next_due_at = now() - interval '1 day' where id = v_plan;
${body}
end $$;`;

const ON_SITE = `
  v_work := (better_supabase.generate_maintenance_work_orders('${TENANT}') -> 0 ->> 'workOrderId')::uuid;
  perform better_supabase.schedule_work_order(v_work, '${ALICE}', now(), now() + interval '1 hour');
  perform better_supabase.set_work_order_status(v_work, 'on_site');`;

const REVOKE = `
  perform better_supabase.revoke_qualification(v_grant, 'Expired certificate');`;

const REFUSED = (call: string): string => `
  begin
    ${call}
    raise exception 'expected MAINTENANCE_UNQUALIFIED';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'MAINTENANCE_UNQUALIFIED' then
      raise exception 'expected MAINTENANCE_UNQUALIFIED, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

const DONE = `perform better_supabase.set_work_order_status(v_work, 'done');`;

const MOVED_ON = `
  if (select last_done_at from better_supabase.maintenance_plans where id = v_plan) is null then
    raise exception 'the plan did not move on';
  end if;`;

describe("options.requalifyOnCompletion", () => {
  it("refuses a done work order whose technician lost the qualification", async () => {
    await db.run(
      ON,
      check(`${ON_SITE}${REVOKE}${REFUSED(DONE)}
  if (select status from better_supabase.work_orders where id = v_work) <> 'on_site' then
    raise exception 'the status moved';
  end if;
  perform better_supabase.set_work_order_status(v_work, 'cancelled');`),
    );
  });

  it("completes a work order whose technician still holds it", async () => {
    await db.run(ON, check(`${ON_SITE}\n  ${DONE}${MOVED_ON}`));
  });

  it("is off by default: only the assignment is checked", async () => {
    await db.run(OFF, check(`${ON_SITE}${REVOKE}\n  ${DONE}${MOVED_ON}`));
  });

  it("checks the person who completes a task", async () => {
    const complete = `perform better_supabase.close_task(v_work, 'completed');`;

    await db.run(
      TASKS,
      check(`
  v_work := (better_supabase.generate_maintenance_tasks('${TENANT}') -> 0 ->> 'taskId')::uuid;
  ${REFUSED(complete)}${AS_ALICE}
  ${complete}${MOVED_ON}`),
    );
  });

  it("leaves the plan open when a task is canceled, whoever does it", async () => {
    await db.run(
      TASKS,
      check(`
  v_work := (better_supabase.generate_maintenance_tasks('${TENANT}') -> 0 ->> 'taskId')::uuid;
  perform better_supabase.close_task(v_work, 'canceled');
  if (select task_id from better_supabase.maintenance_plans where id = v_plan) is not null then
    raise exception 'the plan kept the canceled task';
  end if;`),
    );
  });

  it("needs the qualifications block", () => {
    expect(() =>
      renderBlocks(
        ["dispatch", "maintenance"],
        options({ requalifyOnCompletion: true }),
      ),
    ).toThrow("needs the qualifications block");
  });
});
