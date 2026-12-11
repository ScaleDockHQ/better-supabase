import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OWNER = "22222222-2222-4222-8222-222222222222";
const MEMBER = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$ select decode(md5(random()::text), 'hex') $$;
create function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

const SEED = `
insert into auth.users (id) values ('${OWNER}'), ('${MEMBER}');
insert into better_supabase.organizations (id, name, slug) values ('${TENANT}', 'Acme', 'acme');
insert into better_supabase.memberships (organization_id, user_id, role) values
  ('${TENANT}', '${OWNER}', 'owner'), ('${TENANT}', '${MEMBER}', 'member');
`;

const AS_OWNER = `
  perform set_config('request.jwt.claims', '{"sub":"${OWNER}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${OWNER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
`;

const AS_MEMBER = `
  perform set_config('request.jwt.claims', '{"sub":"${MEMBER}","role":"authenticated","tenant_id":"${TENANT}"}', true);
  perform set_config('request.jwt.claim.sub', '${MEMBER}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
`;

const AS_SERVICE = `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
`;

const BODY = `
${AS_OWNER}
  v_conn := (better_supabase.connect_sync('${TENANT}', 'exact', 'main', '{"vault":"k1"}', array['invoices'], '{"division":7}', '{"invoice":"last_write_wins"}', true) ->> 'id')::uuid;
  v_conn2 := (better_supabase.connect_sync('${TENANT}', 'exact', 'main', null, '{}', '{"division":8}') ->> 'id')::uuid;
  assert v_conn = v_conn2, 'connecting again with the same provider and name updates the connection';
  assert (select count(*) from better_supabase.sync_connections) = 1, 'one connection row';

  begin
    perform better_supabase.connect_sync('${TENANT}', 'exact', 'main', null, '{}', '{}', '{}', false, '2000-01-01T00:00:00Z');
    assert false, 'a stale expected_version is refused';
  exception when sqlstate 'BS409' then null;
  end;
  begin
    perform better_supabase.set_sync_connection_status(v_conn, 'paused', '2000-01-01T00:00:00Z');
    assert false, 'a stale expected_version is refused on a status change';
  exception when sqlstate 'BS409' then null;
  end;
  perform better_supabase.connect_sync('${TENANT}', 'exact', 'main', null, '{}', '{"division":8}', '{}', false, (better_supabase.get_sync_connection(v_conn) ->> 'updatedAt')::timestamptz);
  perform better_supabase.set_sync_connection_status(v_conn, 'active', (better_supabase.get_sync_connection(v_conn) ->> 'updatedAt')::timestamptz);

  begin
    perform better_supabase.connect_sync('${TENANT}', 'exact', 'bad', null, '{}', '{"apiKey":"x"}');
    assert false, 'a secret in settings is refused';
  exception when others then
    assert sqlerrm like '%secret%' or sqlstate = '22023', 'secret refusal: ' || sqlerrm;
  end;

  assert (better_supabase.get_sync_connection(v_conn) ->> 'hasCredential')::boolean, 'the connection holds a credential reference';
  assert not (better_supabase.get_sync_connection(v_conn) ? 'credentialRef'), 'the credential reference is never returned to users';

  v_state := better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-1', 'h1');
  assert (v_state ->> 'status') = 'pending' and (v_state ->> 'queued')::boolean, 'a new record is pending: ' || v_state::text;
  v_state2 := better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-1', 'h1');
  assert (v_state2 ->> 'id') = (v_state ->> 'id'), 'asking twice keeps one state';
  perform better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-2', 'h2');
  perform better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-3', 'h3');

${AS_MEMBER}
  begin
    perform better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-9', 'h9');
    assert false, 'a member without sync.request cannot request';
  exception when insufficient_privilege then
    null;
  end;
  set local role authenticated;
  assert better_supabase.list_sync_connections('${TENANT}') = '[]'::jsonb, 'row level security hides connections from a member';
  assert (select count(*) from better_supabase.sync_connections) = 0, 'a member reads no connection rows';
  begin
    perform better_supabase.claim_sync_states(v_conn);
    assert false, 'a user cannot claim';
  exception when insufficient_privilege then
    null;
  end;
  reset role;

${AS_SERVICE}
  v_claims := better_supabase.claim_sync_states(v_conn, 10);
  assert jsonb_array_length(v_claims) = 3, 'three records are claimed: ' || v_claims::text;
  assert jsonb_array_length(better_supabase.claim_sync_states(v_conn, 10)) = 0, 'a claimed record is not claimed twice';

  -- inv-1 syncs and gets a remote id.
  select c into v_c1 from jsonb_array_elements(v_claims) c where c ->> 'localId' = 'inv-1';
  assert (v_c1 ->> 'idempotencyKey') = (v_c1 ->> 'id') || ':h1', 'the idempotency key joins the state id and the hash';
  perform better_supabase.complete_sync_state((v_c1 ->> 'id')::uuid, (v_c1 ->> 'claim')::uuid, 'R-1', 'v1', 'h1');
  begin
    perform better_supabase.complete_sync_state((v_c1 ->> 'id')::uuid, (v_c1 ->> 'claim')::uuid, 'R-1');
    assert false, 'a completed claim cannot complete again';
  exception when others then
    assert sqlerrm like '%claimed%', 'not held: ' || sqlerrm;
  end;

  -- inv-2 is rate limited for the record only; inv-3 still syncs.
  select c into v_c2 from jsonb_array_elements(v_claims) c where c ->> 'localId' = 'inv-2';
  select c into v_c3 from jsonb_array_elements(v_claims) c where c ->> 'localId' = 'inv-3';
  v_state := better_supabase.fail_sync_state((v_c2 ->> 'id')::uuid, (v_c2 ->> 'claim')::uuid, 'rate_limited', '429', 'slow down', 120);
  assert (v_state ->> 'status') = 'pending' and (v_state ->> 'nextAttemptAt')::timestamptz > now() + interval '100 seconds', 'a 429 retries after the provider delay: ' || v_state::text;
  perform better_supabase.complete_sync_state((v_c3 ->> 'id')::uuid, (v_c3 ->> 'claim')::uuid, 'R-3');
  assert (select blocked_until is null from better_supabase.sync_connections where id = v_conn), 'a record scoped 429 does not block the connection';
  assert jsonb_array_length(better_supabase.claim_sync_states(v_conn, 10)) = 0, 'the delayed record waits';

  -- New content for a synced record goes again with the remote id.
${AS_OWNER}
  v_state := better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-1', 'h1b');
  assert (v_state ->> 'status') = 'pending', 'new content resets to pending';
${AS_SERVICE}
  v_claims := better_supabase.claim_sync_states(v_conn, 10);
  assert jsonb_array_length(v_claims) = 1 and (v_claims -> 0 ->> 'remoteId') = 'R-1' and (v_claims -> 0 ->> 'remoteVersion') = 'v1', 'the second push updates the remote record: ' || v_claims::text;
  v_c1 := v_claims -> 0;
  perform better_supabase.complete_sync_state((v_c1 ->> 'id')::uuid, (v_c1 ->> 'claim')::uuid, 'R-1', 'v2', 'h1b');
  assert (select count(*) from better_supabase.sync_id_maps where entity = 'invoice') = 2, 'one map row per synced record';
  assert (better_supabase.lookup_sync_id(v_conn, 'invoice', 'inv-1', null) ->> 'remoteId') = 'R-1', 'lookup by local id';
  assert (better_supabase.lookup_sync_id(v_conn, 'invoice', null, 'R-3') ->> 'localId') = 'inv-3', 'lookup by remote id';

  begin
    perform better_supabase.link_sync_id(v_conn, 'invoice', 'inv-4', 'R-3');
    assert false, 'a remote id maps to one local record';
  exception when others then
    assert sqlerrm like '%maps%' or sqlerrm like '%remote id%', 'taken: ' || sqlerrm;
  end;
  perform better_supabase.link_sync_id(v_conn, 'invoice', 'inv-5', 'R-5', 'v1', 'h5');

  -- A connection scoped limit blocks every record until it passes.
${AS_OWNER}
  perform better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-6', 'h6');
${AS_SERVICE}
  v_claims := better_supabase.claim_sync_states(v_conn, 10);
  v_c1 := v_claims -> 0;
  perform better_supabase.fail_sync_state((v_c1 ->> 'id')::uuid, (v_c1 ->> 'claim')::uuid, 'rate_limited', '429', 'account limit', 600, 'connection');
  assert (select blocked_until > now() from better_supabase.sync_connections where id = v_conn), 'the connection is held back';
${AS_OWNER}
  perform better_supabase.request_sync('${TENANT}', v_conn, 'invoice', 'inv-7', 'h7');
${AS_SERVICE}
  assert jsonb_array_length(better_supabase.claim_sync_states(v_conn, 10)) = 0, 'a blocked connection claims nothing';

  -- Unauthorized puts the connection in needs_auth and refunds the attempt.
  update better_supabase.sync_connections set blocked_until = null where id = v_conn;
  v_claims := better_supabase.claim_sync_states(v_conn, 1);
  v_c1 := v_claims -> 0;
  v_state := better_supabase.fail_sync_state((v_c1 ->> 'id')::uuid, (v_c1 ->> 'claim')::uuid, 'unauthorized', '401', 'token expired');
  assert (select status from better_supabase.sync_connections where id = v_conn) = 'needs_auth', 'unauthorized needs a new credential';
  assert (v_state ->> 'attempts')::integer = 0, 'the attempt is given back';
  assert jsonb_array_length(better_supabase.claim_sync_states(v_conn, 10)) = 0, 'a connection that needs auth claims nothing';
  update better_supabase.sync_connections set status = 'active' where id = v_conn;

  -- A conflict waits for a decision; a permanent failure stops the record.
  update better_supabase.sync_states set next_attempt_at = now() where status = 'pending';
  v_claims := better_supabase.claim_sync_states(v_conn, 10);
  v_c1 := v_claims -> 0;
  v_c2 := v_claims -> 1;
  v_state := better_supabase.fail_sync_state((v_c1 ->> 'id')::uuid, (v_c1 ->> 'claim')::uuid, 'conflict', 'edited', 'changed on both sides');
  assert (v_state ->> 'status') = 'conflict', 'a conflict is recorded';
  v_state := better_supabase.fail_sync_state((v_c2 ->> 'id')::uuid, (v_c2 ->> 'claim')::uuid, 'permanent', 'bad', 'rejected');
  assert (v_state ->> 'status') = 'failed', 'a permanent failure stops the record';
${AS_OWNER}
  v_state := better_supabase.resolve_sync_state((v_c1 ->> 'id')::uuid, 'retry');
  assert (v_state ->> 'status') = 'pending', 'resolve retry queues the record again';
  v_state := better_supabase.resolve_sync_state((v_c2 ->> 'id')::uuid, 'skip');
  assert (v_state ->> 'status') = 'skipped', 'resolve skip drops it';
  assert jsonb_array_length(better_supabase.list_sync_states('${TENANT}', v_conn)) >= 5, 'states are listed';

  -- Cursors and webhook de-duplication.
${AS_SERVICE}
  assert better_supabase.get_sync_cursor(v_conn, 'invoices') is null, 'no cursor yet';
  perform better_supabase.advance_sync_cursor(v_conn, 'invoices', '{"page":2}');
  assert (better_supabase.get_sync_cursor(v_conn, 'invoices') ->> 'page') = '2', 'the cursor is stored';
  perform better_supabase.advance_sync_cursor(v_conn, 'invoices', null);
  assert better_supabase.get_sync_cursor(v_conn, 'invoices') is null, 'a null cursor clears it';
  assert better_supabase.record_sync_webhook(v_conn, 'evt-1'), 'the first delivery is new';
  assert not better_supabase.record_sync_webhook(v_conn, 'evt-1'), 'a repeated delivery is a duplicate';
  assert exists (select 1 from better_supabase.due_sync_connections(10)), 'a connection with pending work is due';
  assert (better_supabase.get_sync_credential(v_conn) -> 'credentialRef' ->> 'vault') = 'k1', 'the service reads the credential reference';

  -- Removing a connection returns the reference to revoke.
${AS_OWNER}
  assert (better_supabase.delete_sync_connection(v_conn) -> 'credentialRef' ->> 'vault') = 'k1', 'delete returns the credential reference';
  assert (select count(*) from better_supabase.sync_id_maps) = 0, 'the id maps go with the connection';
`;

describe("sync in Postgres", { timeout: 120_000 }, () => {
  it("syncs once, retries per record and keeps secrets away", async () => {
    const files = renderBlocks(
      ["memberships", "permissions", "organizations", "queue", "audit", "sync"],
      { modules: { queue: { options: { backend: "table" } } } },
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
        `
do $$
declare
  v_conn uuid;
  v_conn2 uuid;
  v_state jsonb;
  v_state2 jsonb;
  v_claims jsonb;
  v_c1 jsonb;
  v_c2 jsonb;
  v_c3 jsonb;
begin
${BODY}
end;
$$;
`,
      ],
    });

    expect(stack.url).toBeTruthy();
  });
});
