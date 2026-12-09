import { describe, expect, it } from "vitest";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const OPTIONS = {
  modules: {
    queue: { options: { backend: "table" } },
    imports: { options: { mappingProfiles: true } },
  },
};

async function run(check: string): Promise<void> {
  const files = renderBlocks(["imports"], OPTIONS);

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
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("stored import mappings", { timeout: 90_000 }, () => {
  it("adds nothing unless mappingProfiles is on", () => {
    expect(
      moduleBody("imports", {
        modules: { queue: { options: { backend: "table" } } },
      }),
    ).not.toContain("import_mappings");
    expect(moduleBody("imports", OPTIONS)).toContain("import_mappings");
  });

  it("refuses a value other than a boolean", () => {
    expect(() =>
      moduleBody("imports", {
        modules: { imports: { options: { mappingProfiles: "yes" } } },
      }),
    ).toThrow(/mappingProfiles/);
  });

  it("guards every function on imports.manage of the tenant", () => {
    const sql = moduleBody("imports", OPTIONS) ?? "";

    for (const name of [
      "get_import_mapping",
      "save_import_mapping",
      "delete_import_mapping",
    ]) {
      const start = sql.indexOf(`"better_supabase"."${name}"(`);
      const body = sql.slice(start, sql.indexOf("$$;", start));

      expect(body).toContain("security definer");
      expect(body).toContain("set search_path = ''");
      expect(body).toContain(`${name}.tenant, 'imports.manage')`);
      expect(body).toContain("IMPORT_FORBIDDEN");
    }

    expect(sql).toContain("create policy bsb_import_mappings_read");
  });

  it("saves, versions and deletes a mapping per tenant and source", async () => {
    await expect(
      run(`do $$
declare
  v_saved jsonb;
begin
  ${SERVICE}
  if better_supabase.get_import_mapping('${TENANT}', 'legacy') is not null then
    raise exception 'a mapping before any save';
  end if;
  v_saved := better_supabase.save_import_mapping('${TENANT}', 'legacy', '{"Klant": "name"}'::jsonb, null);
  if (v_saved ->> 'version')::int <> 1 or v_saved -> 'mapping' ->> 'Klant' <> 'name' then
    raise exception 'first save %', v_saved;
  end if;
  begin
    perform better_supabase.save_import_mapping('${TENANT}', 'legacy', '{}'::jsonb, null);
    raise exception 'a second first save was accepted';
  exception when sqlstate 'PT409' then
    null;
  end;
  v_saved := better_supabase.save_import_mapping('${TENANT}', 'legacy', '{"Klant": "displayName"}'::jsonb, 1);
  if (v_saved ->> 'version')::int <> 2 then
    raise exception 'second save %', v_saved;
  end if;
  begin
    perform better_supabase.save_import_mapping('${TENANT}', 'legacy', '{}'::jsonb, 1);
    raise exception 'a stale version was accepted';
  exception when sqlstate 'PT409' then
    null;
  end;
  if better_supabase.get_import_mapping('${OTHER}', 'legacy') is not null then
    raise exception 'another tenant sees the mapping';
  end if;
  begin
    perform better_supabase.delete_import_mapping('${TENANT}', 'legacy', 1);
    raise exception 'a stale delete was accepted';
  exception when sqlstate 'PT409' then
    null;
  end;
  if not better_supabase.delete_import_mapping('${TENANT}', 'legacy', 2) then
    raise exception 'the delete found nothing';
  end if;
  if better_supabase.delete_import_mapping('${TENANT}', 'legacy', 2) then
    raise exception 'a second delete found a row';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a signed-in user without imports.manage the same for every tenant", async () => {
    await expect(
      run(`do $$
begin
  ${SERVICE}
  perform better_supabase.save_import_mapping('${TENANT}', 'legacy', '{}'::jsonb, null);
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"33333333-3333-4333-8333-333333333333"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '33333333-3333-4333-8333-333333333333', true);
  begin
    perform better_supabase.get_import_mapping('${TENANT}', 'legacy');
    raise exception 'an outsider read a stored mapping';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform better_supabase.get_import_mapping('${OTHER}', 'missing');
    raise exception 'an outsider read a missing mapping';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform better_supabase.save_import_mapping('${TENANT}', 'legacy', '{}'::jsonb, 1);
    raise exception 'an outsider saved a mapping';
  exception when insufficient_privilege then
    null;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
