import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const READER = "22222222-2222-4222-8222-222222222222";
const EMPLOYEE = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const modules = {
  employees: { options: { sensitiveColumns: ["offboardReason"] } },
};

describe("employees.options.sensitiveColumns", { timeout: 60_000 }, () => {
  it("leaves the listed columns out without the sensitive key", () => {
    const sql = renderBlocks(["employees"], { modules })
      .filter((file) => file.module === "employees")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain(`- '{offboard_reason}'::text[] end)`);
    expect(() =>
      renderBlocks(["employees"], {
        modules: { employees: { options: { sensitiveColumns: ["a; drop"] } } },
      }),
    ).toThrow(/is not a column name/);
  });

  it("returns the offboard reason only to holders of read_sensitive", async () => {
    const files = renderBlocks(["employees"], { modules });

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        ROLES,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...files
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        `create table public.denied (permission text);
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select not exists (select 1 from public.denied d where d.permission = can.permission) $$;
insert into better_supabase.employees (id, tenant_id, name, offboard_reason) values ('${EMPLOYEE}', '${TENANT}', 'Dana', 'misconduct');
do $$
begin
  perform set_config('request.jwt.claims', '{"sub":"${READER}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  if better_supabase.get_employee('${EMPLOYEE}') ->> 'offboard_reason' <> 'misconduct' then
    raise exception 'a holder lost the reason';
  end if;
  insert into public.denied values ('employees.read_sensitive');
  if better_supabase.get_employee('${EMPLOYEE}') ? 'offboard_reason'
    or better_supabase.page_employees('${TENANT}') -> 'items' -> 0 ? 'offboard_reason' then
    raise exception 'a reader without the key saw the reason';
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });
});
