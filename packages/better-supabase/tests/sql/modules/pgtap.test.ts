import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const body = (): string =>
  renderBlocks(["pgtap"], {})
    .filter((file) => file.module === "pgtap")
    .map((file) => file.contents)
    .join("\n");

describe("pgtap module", () => {
  it("looks users up in security definer helpers so an authenticated test can switch users", () => {
    const sql = body();

    expect(sql).toMatch(
      /function tests\._user_id_by_email\(user_email text\)\s+returns uuid\s+language sql\s+stable\s+security definer/u,
    );
    expect(sql).toMatch(
      /function tests\._email_of\(user_id uuid\)\s+returns text\s+language sql\s+stable\s+security definer/u,
    );
    expect(sql).toContain("found_id := tests._user_id_by_email(user_email);");
    expect(sql).not.toMatch(
      /from auth\.users u where u\.email = user_email;\n\s*if/u,
    );
  });

  it("writes the import fixtures with the installed imports block's column names", () => {
    const sql = renderBlocks(["imports", "pgtap"], {
      modules: {
        imports: {
          columns: {
            runs: { tenant: "organization_id" },
            records: { subjectUpdatedAt: "imported_at" },
          },
        },
      },
    })
      .filter((file) => file.module === "pgtap")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain(
      `insert into "better_supabase"."import_runs" ("id", "organization_id", "source", "status", "plan", "lease_expires_at", "heartbeat_at")`,
    );
    expect(sql).toContain(`set "imported_at" = now() - interval '1 day'`);
    expect(sql).toContain(
      `set "lease_expires_at" = now() - age_import_run.age, "heartbeat_at" = now() - age_import_run.age`,
    );
  });

  it("renders the claim helpers without a role switch, and authenticate_as on top of them", () => {
    const sql = body();

    const helper = (name: string): string => {
      const start = sql.indexOf(`function tests.${name}(`);

      expect(start).toBeGreaterThan(-1);

      return sql.slice(start, sql.indexOf("$$;", start));
    };

    expect(helper("set_claims")).toContain("'request.jwt.claims'");
    expect(helper("set_claims")).not.toMatch(/\brole\s+authenticated;/u);
    expect(helper("set_service_claims")).not.toContain("set local role");
    expect(helper("authenticate_as")).toContain(
      "perform tests.set_claims(user_id, claims);\n  set local role authenticated;",
    );
    expect(helper("authenticate_as_service")).toContain(
      "perform tests.set_service_claims();\n  set local role service_role;",
    );
  });

  it("keeps authenticate_as itself security invoker, since set role is refused in a definer", () => {
    expect(body()).toMatch(
      /function tests\.authenticate_as\(user_email text\)\s+returns void\s+language plpgsql\s+set search_path/u,
    );
  });
});

/** Lite migrates PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

// The pgtap extension is not in PGlite, and the helpers only call it in bodies.
const EXTENSION = /^create extension if not exists pgtap[^;]*;$/m;

const SETUP = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated;
  end if;
end;
$$;
create schema if not exists extensions;
create schema if not exists better_supabase;
create function extensions.is(anyelement, anyelement, text) returns text language sql as $f$ select 'ok' $f$;
create function extensions.plan(integer) returns text language sql as $f$ select 'ok' $f$;
create function extensions.pass(text) returns text language sql as $f$ select 'ok' $f$;
create function extensions.finish() returns setof text language sql as $f$ select 'ok' $f$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text);
`;

// The columns of the imports block's tables that the fixtures write.
const IMPORT_TABLES = `
create table better_supabase.import_runs (
  id uuid primary key,
  tenant_id uuid not null,
  source text not null,
  status text not null,
  plan jsonb not null,
  lease_expires_at timestamptz,
  heartbeat_at timestamptz
);
create table better_supabase.import_records (
  id uuid primary key default gen_random_uuid(),
  entity text not null,
  subject_imported_updated_at timestamptz
);
insert into better_supabase.import_records (entity) values ('invoice'), ('invoice'), ('quote');
`;

describe("pgtap module in Postgres", BOOT, () => {
  it("loads with only the pgtap block installed", async () => {
    const files = renderBlocks(["pgtap"], {});

    expect(files.length).toBeGreaterThan(0);

    await using stack = await liteStack({
      driver: "pglite",
      seed: [
        SETUP,
        ...files.map((file) => file.contents.replace(EXTENSION, "")),
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("runs the import fixtures against the import tables", async () => {
    const files = renderBlocks(["pgtap"], {});

    await using stack = await liteStack({
      driver: "pglite",
      seed: [
        SETUP,
        IMPORT_TABLES,
        ...files.map((file) => file.contents.replace(EXTENSION, "")),
        `do $$
declare
  v_run uuid;
begin
  v_run := tests.import_run_fixture('csv', '{}'::jsonb, 'stale');
  if (select status from better_supabase.import_runs where id = v_run) <> 'running'
    or (select lease_expires_at from better_supabase.import_runs where id = v_run) > now() then
    raise exception 'stale run %', (select to_jsonb(r) from better_supabase.import_runs r where id = v_run);
  end if;
  if tests.bulk_touch_subjects('invoice', 5) <> 2 then
    raise exception 'touched other records';
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("sets user and service claims without switching the role", async () => {
    const files = renderBlocks(["pgtap"], {});

    await using stack = await liteStack({
      driver: "pglite",
      seed: [
        SETUP,
        ...files.map((file) => file.contents.replace(EXTENSION, "")),
        `insert into auth.users (id, email) values ('00000000-0000-4000-8000-000000000001', 'owner@acme.test');
do $$
declare
  v_role text := current_user;
  v_claims jsonb;
begin
  perform tests.set_claims('00000000-0000-4000-8000-000000000001', '{"tenant_id": "t1"}');
  v_claims := current_setting('request.jwt.claims')::jsonb;
  if current_user <> v_role then
    raise exception 'set_claims switched the role to %', current_user;
  end if;
  if v_claims <> '{"sub": "00000000-0000-4000-8000-000000000001", "role": "authenticated", "email": "owner@acme.test", "aud": "authenticated", "tenant_id": "t1"}'::jsonb then
    raise exception 'user claims %', v_claims;
  end if;
  perform tests.set_service_claims();
  if current_user <> v_role or current_setting('request.jwt.claims')::jsonb <> '{"role": "service_role"}'::jsonb then
    raise exception 'service claims % as %', current_setting('request.jwt.claims'), current_user;
  end if;
  perform tests.set_service_claims('{"sub": "00000000-0000-4000-8000-000000000001"}');
  if current_setting('request.jwt.claims')::jsonb ->> 'sub' <> '00000000-0000-4000-8000-000000000001' then
    raise exception 'extra service claims %', current_setting('request.jwt.claims');
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("keeps age_import_run in plpgsql so its table is read on first call", () => {
    const text = renderBlocks(["pgtap"], {})
      .map((file) => file.contents)
      .join("\n");

    const start = text.indexOf("function tests.age_import_run");

    expect(start).toBeGreaterThan(-1);
    expect(text.slice(start, start + 200)).toContain("language plpgsql");
  });
});
