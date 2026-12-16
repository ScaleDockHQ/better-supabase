import { describe, expect, it } from "vitest";

import { customContracts, renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create or replace function extensions.digest(data bytea, kind text) returns bytea
language sql immutable as $$ select sha256(data) $$;`;

const MODULES = ["versions", "qualifications", "signatures"];

const ON = {
  modules: { signatures: { options: { qualifications: true } } },
} as const;

const files = renderBlocks(MODULES, ON);

const LAYOUT = {
  migrations: [
    PRELUDE,
    ...files
      .filter((file) => file.kind === "schema")
      .map((file) => file.contents),
  ],
  seed: [
    ...files
      .filter((file) => file.kind === "data")
      .map((file) => file.contents),
    `insert into auth.users (id) values ('${ALICE}'), ('${BOB}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner'), ('${TENANT}', '${BOB}', 'member');
insert into better_supabase.versions (id, tenant_id, subject_type, subject_id, number, content, content_hash)
values ('44444444-4444-4444-8444-444444444444', '${TENANT}', 'note', 'n1', 1, '{}'::jsonb, encode(extensions.digest('{}', 'sha256'), 'hex'));`,
  ],
};

const db = liteLayouts([LAYOUT]);

const SERVICE = `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const AS = (user: string): string => `
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${user}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

const refused = (call: string, hint: string): string => `
  begin
    perform ${call};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm;
    end if;
  end;`;

const check = (body: string): string => `do $$
declare
  v_id uuid;
  v_row jsonb;
  v_grant jsonb;
  v_hint text;
begin${SERVICE}
  perform better_supabase.upsert_qualification_type('${TENANT}', 'release', 'Release to service', array['member'], 12);
  v_id := (better_supabase.create_signature_request('${TENANT}', 'note', 'n1', array['${ALICE}', '${BOB}']::uuid[], '44444444-4444-4444-8444-444444444444') ->> 'id')::uuid;
${body}
end $$;`;

const REQUIRE = `
  v_row := better_supabase.require_signature_qualifications(v_id, array['release', 'release']);`;

describe("qualifications a signature requires", () => {
  it("are checked on the day each signer signs", async () => {
    await db.run(
      LAYOUT,
      check(`${REQUIRE}
  if v_row -> 'requiredQualifications' <> '["release"]'::jsonb then
    raise exception 'required %', v_row;
  end if;
  v_grant := better_supabase.grant_qualification('${TENANT}', 'release', 'member', '${ALICE}');
  ${AS(BOB)}${refused("better_supabase.sign_signature(v_id, 'click')", "SIGNATURE_UNQUALIFIED")}
  ${AS(ALICE)}
  perform better_supabase.sign_signature(v_id, 'click');
  ${SERVICE}
  perform better_supabase.grant_qualification('${TENANT}', 'release', 'member', '${BOB}', current_date - 400);
  ${AS(BOB)}${refused("better_supabase.sign_signature(v_id, 'click')", "SIGNATURE_UNQUALIFIED")}
  ${SERVICE}
  perform better_supabase.grant_qualification('${TENANT}', 'release', 'member', '${BOB}');
  ${AS(BOB)}
  v_row := better_supabase.sign_signature(v_id, 'click');
  if v_row ->> 'requestStatus' <> 'completed' then
    raise exception 'status %', v_row;
  end if;`),
    );
  });

  it("are refused once the qualification is revoked", async () => {
    await db.run(
      LAYOUT,
      check(`${REQUIRE}
  v_grant := better_supabase.grant_qualification('${TENANT}', 'release', 'member', '${ALICE}');
  perform better_supabase.revoke_qualification((v_grant ->> 'id')::uuid, 'Left the team');
  ${AS(ALICE)}${refused("better_supabase.sign_signature(v_id, 'click')", "SIGNATURE_UNQUALIFIED")}`),
    );
  });

  it("are set before the first signature, by the requester, from known types", async () => {
    await db.run(
      LAYOUT,
      check(`
  ${refused("better_supabase.require_signature_qualifications(v_id, array['nope'])", "SIGNATURE_QUALIFICATION_INVALID")}
  ${refused("better_supabase.require_signature_qualifications(v_id, array[]::text[])", "SIGNATURE_QUALIFICATION_INVALID")}
  ${AS(BOB)}${refused("better_supabase.require_signature_qualifications(v_id, array['release'])", "SIGNATURE_FORBIDDEN")}
  perform better_supabase.sign_signature(v_id, 'click');
  ${SERVICE}${refused("better_supabase.require_signature_qualifications(v_id, array['release'])", "SIGNATURE_REQUEST_CLOSED")}`),
    );
  });
});

describe("options.qualifications", () => {
  it("adds nothing unless it is on", () => {
    const off = renderBlocks(MODULES)
      .filter((file) => file.module === "signatures")
      .map((file) => file.contents)
      .join("\n");

    expect(off).not.toContain("ualifications");
    expect(
      customContracts(["versions", "qualifications", "signatures"], {
        modules: {
          signatures: { mode: "custom", options: { qualifications: true } },
        },
      })[0]?.functions.map((fn) => fn.name),
    ).toContain("require_signature_qualifications");
  });

  it("needs the qualifications block and the request column", () => {
    expect(() => renderBlocks(["versions", "signatures"], ON)).toThrow(
      "needs the qualifications block",
    );
    expect(() =>
      renderBlocks(MODULES, {
        modules: {
          signatures: {
            options: { qualifications: true },
            columns: { requests: { requiredQualifications: null } },
          },
        },
      }),
    ).toThrow("requiredQualifications column");
  });
});
