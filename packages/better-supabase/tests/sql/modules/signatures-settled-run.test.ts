import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../../src/sql/module-types.ts";
import type { LiteStack } from "../../../src/testing/lite.ts";

import { resolveBlocks } from "../../../src/sql/registry.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

// PGlite has no pgcrypto; the hashes need sha256 over text and bytea.
const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create or replace function extensions.digest(data bytea, kind text) returns bytea
language sql immutable as $$ select sha256(data) $$;
`;

// Everyone may do everything in the tenant: these tests are about the flow.
const SEED = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');
create function public.run_undone(body text) returns void language plpgsql security definer as $$
begin
  begin
    execute body;
    raise exception using errcode = 'UNDON';
  exception when sqlstate 'UNDON' then
    null;
  end;
end;
$$;
`;

const as = (claims: Record<string, unknown>): string =>
  `perform set_config('request.jwt.claims', '${JSON.stringify(claims)}', true);
  perform set_config('request.jwt.claim.role', '${String(claims["role"])}', true);
  perform set_config('request.jwt.claim.sub', '${String(claims["sub"] ?? "")}', true);`;

const SERVICE = as({ role: "service_role" });
const PERSON = as({ role: "authenticated", sub: ALICE });

const AGENT = as({
  role: "authenticated",
  sub: ALICE,
  act: { sub: "agent", kind: "agent", read_only: false },
});

const contractIs = (status: string, when: string): string => `
  select x.status into v_status from better_supabase.contracts x where x.id = v_contract;
  if v_status is distinct from '${status}' then raise exception 'the contract is % ${when}', v_status; end if;`;

/** A contract Alice signed while the request still waits for a voicelog. */
const SIGNED = `
  ${SERVICE}
  v_contract := (better_supabase.create_contract('${TENANT}', '{"title":"Hosting"}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.transition_contract(v_contract, 'submit');
  perform better_supabase.send_contract_for_signature(v_contract, array['${ALICE}']::uuid[]);
  select x.signature_request_id into v_request from better_supabase.contracts x where x.id = v_contract;
  perform better_supabase.require_signature_verification(v_request, array['voicelog'], 3600);
  ${PERSON}
  perform better_supabase.sign_signature(v_request, 'click');${contractIs("out_for_signature", "while the request waits for its proofs")}`;

const DECLARE = `
declare
  v_contract uuid;
  v_request uuid;
  v_plan uuid;
  v_version uuid;
  v_status text;
  v_hint text;`;

// PGlite has no pgmq.
const LAYOUT: BlockSqlLayout = {
  modules: { queue: { options: { backend: "table" } } },
};

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 120_000 };

describe("what follows a signature request that waits for proofs", BOOT, () => {
  let stack: LiteStack;

  beforeAll(async () => {
    const files = renderBlocks(
      resolveBlocks(["contracts", "care-plans", "signatures"], LAYOUT).map(
        ({ name }) => name,
      ),
      LAYOUT,
    );

    const sql = (kind: string): string[] =>
      files.filter((file) => file.kind === kind).map((file) => file.contents);

    stack = await liteStack({
      driver: "pglite",
      migrations: [ROLES, ...sql("schema")],
      seed: [...sql("data"), SEED],
    });
  }, BOOT.timeout);

  afterAll(() => stack.close());

  const check = async (body: string): Promise<void> => {
    const { error } = await stack.admin.rpc("run_undone", {
      body: `do $do$ ${DECLARE} begin ${body} end; $do$`,
    });

    expect(error).toBeNull();
  };

  it("activates the contract once the last proof is in", () =>
    check(`${SIGNED}
  perform better_supabase.attach_signature_voicelog(v_request, 'tenant/voice/a.ogg');${contractIs("active", "after its proofs")}`));

  it("leaves the last proof of a contract to a person", () =>
    check(`${SIGNED}
  ${AGENT}
  begin
    perform better_supabase.attach_signature_voicelog(v_request, 'tenant/voice/a.ogg');
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  if v_hint is distinct from 'ACTOR_APPROVAL_FORBIDDEN' then raise exception 'an agent got %', v_hint; end if;${contractIs("out_for_signature", "after an agent tried")}`));

  it("returns the contract to review when the proofs stay out", () =>
    check(`${SIGNED}
  ${SERVICE}
  update better_supabase.signature_requests set verify_until = now() - interval '1 minute' where id = v_request;
  perform better_supabase.expire_signature_requests();${contractIs("in_review", "after the wait ended")}`));

  it("recalls a contract whose request waits for proofs", () =>
    check(`${SIGNED}
  perform better_supabase.transition_contract(v_contract, 'recall');${contractIs("in_review", "after a recall")}
  select x.status into v_status from better_supabase.signature_requests x where x.id = v_request;
  if v_status <> 'cancelled' then raise exception 'the request is %', v_status; end if;`));

  it("marks a care plan agreed once the last proof is in", () =>
    check(`${SERVICE}
  insert into better_supabase.versions (tenant_id, subject_type, subject_id, number, content, content_hash)
  values ('${TENANT}', 'care_plan', 'p1', 1, '{}'::jsonb, encode(extensions.digest('{}', 'sha256'), 'hex')) returning id into v_version;
  v_request := (better_supabase.create_signature_request('${TENANT}', 'care_plan', 'p1', array['${ALICE}']::uuid[], v_version) ->> 'id')::uuid;
  insert into better_supabase.care_plans (tenant_id, subject_type, subject_id, title, status, published_at, signature_id)
  values ('${TENANT}', 'client', 'c1', 'Plan', 'active', now(), v_request) returning id into v_plan;
  perform better_supabase.require_signature_verification(v_request, array['voicelog'], 3600);
  ${PERSON}
  perform better_supabase.sign_signature(v_request, 'click');
  perform better_supabase.attach_signature_voicelog(v_request, 'tenant/voice/a.ogg');
  if not exists (select 1 from better_supabase.care_plans x where x.id = v_plan and x.agreed_at is not null) then
    raise exception 'the plan is not agreed';
  end if;`));
});
