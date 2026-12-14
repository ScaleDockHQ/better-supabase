import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// PGlite has no pgcrypto; the hashes need sha256 over text and bytea.
const PGCRYPTO = `
create schema if not exists extensions;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create or replace function extensions.digest(data bytea, kind text) returns bytea
language sql immutable as $$ select sha256(data) $$;
`;

// Everyone may do everything in the tenant: these tests are about the proofs.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}'), ('${BOB}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner'), ('${TENANT}', '${BOB}', 'member');
insert into better_supabase.versions (id, tenant_id, subject_type, subject_id, number, content, content_hash)
values ('44444444-4444-4444-8444-444444444444', '${TENANT}', 'note', 'n1', 1, '{}'::jsonb, encode(extensions.digest('{}', 'sha256'), 'hex'));
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const AS = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${user}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

const NAMES = [
  "memberships",
  "permissions",
  "subjects",
  "outbox",
  "pipelines",
  "deals",
  "versions",
  "signatures",
];

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(NAMES, {});

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      PGCRYPTO,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      ALLOW,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const START = `
  v_req jsonb;
  v_id uuid;
  v_res jsonb;
  v_count integer;
begin
  ${SERVICE}
  v_req := better_supabase.create_signature_request('${TENANT}', 'note', 'n1', array['${ALICE}']::uuid[], '44444444-4444-4444-8444-444444444444');
  v_id := (v_req ->> 'id')::uuid;
  perform better_supabase.require_signature_verification(v_id, array['code'], 3600);
`;

describe("signature proofs in Postgres", BOOT, () => {
  it("waits for a one-time code, counts attempts and completes on the right code", async () => {
    await expect(
      run(`do $$
declare${START}
  perform better_supabase.issue_signature_code(v_id, '${ALICE}', 'email', 'a@example.com',
    better_supabase.signature_code_hash(v_id, '123456'), 600, 2);
  if (select count(*) from better_supabase.signature_proofs where code_hash = '123456') <> 0 then
    raise exception 'plain code stored';
  end if;
  ${AS(ALICE)}
  v_res := better_supabase.sign_signature(v_id, 'click');
  if v_res ->> 'requestStatus' <> 'awaiting_verification' then
    raise exception 'status %', v_res;
  end if;
  v_res := better_supabase.verify_signature_code(v_id, '000000');
  if (v_res ->> 'verified')::boolean or v_res ->> 'reason' <> 'mismatch' or (v_res ->> 'attemptsLeft')::int <> 1 then
    raise exception 'mismatch %', v_res;
  end if;
  v_res := better_supabase.verify_signature_code(v_id, '123456');
  if not (v_res ->> 'verified')::boolean or v_res ->> 'requestStatus' <> 'completed' then
    raise exception 'verified %', v_res;
  end if;
  if (select count(*) from better_supabase.outbox_events where type in ('signature_request.verification_started', 'signature_request.verified', 'signature_request.completed')) < 3 then
    raise exception 'events missing';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("locks a code after its attempts and expires a request that waited too long", async () => {
    await expect(
      run(`do $$
declare${START}
  perform better_supabase.issue_signature_code(v_id, '${ALICE}', 'sms', '+31600000000',
    better_supabase.signature_code_hash(v_id, '123456'), 600, 1);
  ${AS(ALICE)}
  perform better_supabase.sign_signature(v_id, 'click');
  v_res := better_supabase.verify_signature_code(v_id, '000000');
  if v_res ->> 'reason' <> 'locked' then
    raise exception 'locked %', v_res;
  end if;
  v_res := better_supabase.verify_signature_code(v_id, '123456');
  if (v_res ->> 'verified')::boolean or v_res ->> 'reason' <> 'no_code' then
    raise exception 'after lock %', v_res;
  end if;
  ${SERVICE}
  update better_supabase.signature_requests set verify_until = now() - interval '1 minute' where id = v_id;
  v_count := better_supabase.expire_signature_requests();
  if v_count <> 1
    or (select status from better_supabase.signature_requests where id = v_id) <> 'expired' then
    raise exception 'not expired % %', v_count, (select status || ' ' || coalesce(verify_until::text, '-') from better_supabase.signature_requests where id = v_id);
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("takes an iDIN result and a voicelog path as proofs", async () => {
    await expect(
      run(`do $$
declare${START.replace("array['code']", "array['idin', 'voicelog']")}
  ${AS(ALICE)}
  perform better_supabase.sign_signature(v_id, 'click');
  v_res := better_supabase.attach_signature_voicelog(v_id, 'tenant/voice/consent.ogg');
  if v_res ->> 'requestStatus' <> 'awaiting_verification' then
    raise exception 'voicelog alone completed %', v_res;
  end if;
  ${SERVICE}
  v_res := better_supabase.record_signature_idin(v_id, '${ALICE}', '{"status": "success", "transactionId": "t1"}'::jsonb);
  if v_res ->> 'requestStatus' <> 'completed' then
    raise exception 'idin %', v_res;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses a URL as a voicelog path", async () => {
    await expect(
      run(`do $$
declare${START.replace("array['code']", "array['voicelog']")}
  ${AS(ALICE)}
  perform better_supabase.attach_signature_voicelog(v_id, 'https://example.com/a.ogg');
end;
$$;`),
    ).rejects.toThrow(/not a URL/);
  });

  it("moves the deal the request is about to won once the proofs are in", async () => {
    await expect(
      run(`do $$
declare
  v_deal jsonb;
  v_id uuid;
  v_req jsonb;
  v_rid uuid;
  v_res jsonb;
begin
  ${SERVICE}
  v_deal := better_supabase.create_deal('${TENANT}', '{"name": "Acme", "closeOn": "2026-12-01", "amount": "5000", "currency": "eur"}'::jsonb, null);
  v_id := (v_deal ->> 'id')::uuid;
  insert into better_supabase.versions (id, tenant_id, subject_type, subject_id, number, content, content_hash)
  values ('55555555-5555-4555-8555-555555555555', '${TENANT}', 'deal', v_id::text, 1, '{}'::jsonb, encode(extensions.digest('{}', 'sha256'), 'hex'));
  v_req := better_supabase.create_signature_request('${TENANT}', 'deal', v_id::text, array['${ALICE}']::uuid[], '55555555-5555-4555-8555-555555555555');
  v_rid := (v_req ->> 'id')::uuid;
  perform better_supabase.require_signature_verification(v_rid, array['voicelog']);
  ${AS(ALICE)}
  perform better_supabase.sign_signature(v_rid, 'click');
  if (select outcome from better_supabase.deals where id = v_id) <> 'open' then
    raise exception 'won too early';
  end if;
  v_res := better_supabase.attach_signature_voicelog(v_rid, 'tenant/voice/a.ogg');
  if v_res ->> 'requestStatus' <> 'completed' or (select outcome from better_supabase.deals where id = v_id) <> 'won' then
    raise exception 'not won %', v_res;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
