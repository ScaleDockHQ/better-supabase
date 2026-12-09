import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";
const CAROL = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;

-- PGlite loads no pgcrypto here; link tokens need random bytes and sha256.
create schema if not exists extensions;
create function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text) || md5(random()::text), 'hex') $$;
create function extensions.digest(data bytea, type text) returns bytea
language sql immutable as $$ select sha256(data) $$;
create function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

const BLOCKS: AnyBlocksConfig = {
  approvals: {
    options: {
      emailLinks: {
        expiresIn: "2 days",
        stepUp: {
          "invoice.pay": { amountKey: "amount", threshold: 1000 },
          "invoice.wire": { amountKey: "amount", threshold: 0, mfa: true },
        },
      },
    },
  },
};

const SEED = `
insert into auth.users (id) values ('${ALICE}'), ('${BOB}'), ('${CAROL}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${ALICE}', 'owner'), ('${TENANT}', '${BOB}', 'member'), ('${TENANT}', '${CAROL}', 'member');
`;

const claims = (json: string): string =>
  `perform set_config('request.jwt.claims', '${json}', true);`;

const service = `${claims('{"role":"service_role"}')}
  perform set_config('request.jwt.claim.sub', '', true);`;

/** A signed-in user whose sign-in was `ago` seconds ago, at the given aal. */
const user = (id: string, ago = 0, aal = "aal1"): string =>
  `${claims(
    `{"sub":"${id}","role":"authenticated","aal":"${aal}","iat":' || (extract(epoch from now())::bigint - ${ago}) || ',"amr":[{"method":"password","timestamp":' || (extract(epoch from now())::bigint - ${ago}) || '}]}`,
  )}
  perform set_config('request.jwt.claim.sub', '${id}', true);`;

const POLICY = (who: string): string =>
  `jsonb_build_object('steps', jsonb_build_array(jsonb_build_object('approvers', jsonb_build_object('users', jsonb_build_array('${who}')), 'required', 1)), 'selfApproval', false, 'expiresIn', null, 'run', null)`;

const open = (action: string, id: string, amount: number): string =>
  `v_req := (better_supabase.open_approval('${TENANT}', 'invoice', '${id}', '${action}', ${POLICY(BOB)}, null, jsonb_build_object('amount', ${amount}), '${ALICE}') ->> 'id')::uuid;`;

const link = (
  decision = "approved",
  approver = BOB,
  expires = "null",
): string =>
  `v_link := better_supabase.issue_approval_link(v_req, '${approver}', '${decision}', ${expires}) ->> 'token';`;

const expectHint = (call: string, expected: string): string =>
  `begin
    perform better_supabase.${call};
    raise exception 'no error' using hint = 'NONE';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${expected}' then
      raise exception 'expected ${expected}, got % (%)', v_hint, sqlerrm;
    end if;
  end;`;

const status = `(select status::text from better_supabase.approval_requests where id = v_req)`;

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(
    ["approvals", "memberships", "permissions", "organizations"],
    { modules: BLOCKS },
  );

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
      SEED,
      `do $$
declare
  v_req uuid;
  v_link text;
  v_hint text;
begin
  ${check}
end;
$$;`,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("approval links", BOOT, () => {
  it("opens a request for its approver and confirms it once", async () => {
    await run(`${service}
  ${open("approve", "i1", 50)}
  ${link()}
  ${service}
  ${expectHint("open_approval_link('x')", "APPROVAL_LINK_SIGNIN_REQUIRED")}
  ${user(CAROL)}
  ${expectHint("open_approval_link(v_link)", "APPROVAL_LINK_FORBIDDEN")}
  ${expectHint("confirm_approval_link(v_link)", "APPROVAL_LINK_FORBIDDEN")}
  ${user(BOB)}
  if (better_supabase.open_approval_link(v_link) -> 'stepUp' ->> 'required')::boolean then
    raise exception 'step-up should not be needed below the threshold';
  end if;
  if better_supabase.open_approval_link(v_link) ->> 'decision' <> 'approved' then
    raise exception 'the link proposes the decision it was issued for';
  end if;
  if ${status} <> 'pending' then
    raise exception 'opening decides nothing';
  end if;
  perform better_supabase.confirm_approval_link(v_link);
  if ${status} <> 'approved' then
    raise exception 'confirming approves, got %', ${status};
  end if;
  ${expectHint("confirm_approval_link(v_link)", "APPROVAL_LINK_USED")}
  ${expectHint("open_approval_link(v_link)", "APPROVAL_LINK_USED")}`);
  });

  it("rejects from a reject link and refuses an unknown token", async () => {
    await run(`${service}
  ${open("approve", "i2", 50)}
  ${link("rejected")}
  ${user(BOB)}
  ${expectHint("open_approval_link('nope')", "APPROVAL_LINK_NOT_FOUND")}
  perform better_supabase.confirm_approval_link(v_link, 'too high');
  if ${status} <> 'rejected' then
    raise exception 'the reject link rejects, got %', ${status};
  end if;`);
  });

  it("refuses a link for a request that changed after it was sent", async () => {
    await run(`${service}
  ${open("approve", "i3", 50)}
  ${link()}
  update better_supabase.approval_requests set payload = jsonb_build_object('amount', 5000) where id = v_req;
  ${user(BOB)}
  ${expectHint("open_approval_link(v_link)", "APPROVAL_LINK_STALE")}
  ${expectHint("confirm_approval_link(v_link)", "APPROVAL_LINK_STALE")}
  if ${status} <> 'pending' then
    raise exception 'a stale link decides nothing';
  end if;`);
  });

  it("refuses an expired link and one from a closed request", async () => {
    await run(`${service}
  ${open("approve", "i4", 50)}
  ${link()}
  update better_supabase.approval_links set expires_at = now() - interval '1 second';
  ${user(BOB)}
  ${expectHint("open_approval_link(v_link)", "APPROVAL_LINK_EXPIRED")}
  ${service}
  ${open("approve", "i5", 50)}
  ${link()}
  perform better_supabase.cancel_approval(v_req);
  ${user(BOB)}
  ${expectHint("confirm_approval_link(v_link)", "APPROVAL_LINK_STALE")}`);
  });

  it("only the service role issues links", async () => {
    await run(`${service}
  ${open("approve", "i6", 50)}
  ${user(ALICE)}
  ${expectHint(`issue_approval_link(v_req, '${BOB}')`, "APPROVAL_FORBIDDEN")}
  ${service}
  ${expectHint(`issue_approval_link(v_req, '${BOB}', 'maybe')`, "APPROVAL_LINK_INVALID")}`);
  });

  it("asks for a recent sign-in above the amount threshold", async () => {
    await run(`${service}
  ${open("pay", "i7", 5000)}
  ${link()}
  ${user(BOB, 3600)}
  if not (better_supabase.open_approval_link(v_link) -> 'stepUp' ->> 'required')::boolean then
    raise exception 'step-up is needed above the threshold';
  end if;
  ${expectHint("confirm_approval_link(v_link)", "APPROVAL_STEP_UP_REQUIRED")}
  if ${status} <> 'pending' or exists (select 1 from better_supabase.approval_links where used_at is not null) then
    raise exception 'a refused step-up uses nothing';
  end if;
  ${user(BOB, 30)}
  perform better_supabase.confirm_approval_link(v_link);
  if ${status} <> 'approved' then
    raise exception 'a recent sign-in confirms, got %', ${status};
  end if;
  ${service}
  ${open("pay", "i8", 200)}
  ${link()}
  ${user(BOB, 3600)}
  perform better_supabase.confirm_approval_link(v_link);
  if ${status} <> 'approved' then
    raise exception 'below the threshold an older sign-in is enough';
  end if;`);
  });

  it("asks for a second factor where the kind wants one", async () => {
    await run(`${service}
  ${open("wire", "i9", 10)}
  ${link()}
  ${user(BOB, 5)}
  ${expectHint("confirm_approval_link(v_link)", "APPROVAL_STEP_UP_REQUIRED")}
  ${user(BOB, 5, "aal2")}
  perform better_supabase.confirm_approval_link(v_link);
  if ${status} <> 'approved' then
    raise exception 'aal2 confirms, got %', ${status};
  end if;`);
  });
});
