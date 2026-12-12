import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT_A = "11111111-1111-4111-8111-111111111111";
const TENANT_B = "22222222-2222-4222-8222-222222222222";
const ALICE = "33333333-3333-4333-8333-333333333333";
const BOB = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

// Alice manages tenant A; Bob only reads tenant B.
const ACCESS = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select (auth.uid() = '${ALICE}' and scope_id = '${TENANT_A}')
    or (auth.uid() = '${BOB}' and scope_id = '${TENANT_B}' and permission not like '%.manage')
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$
  select '${TENANT_A}'::uuid where auth.uid() = '${ALICE}'
  union all
  select '${TENANT_B}'::uuid where auth.uid() = '${BOB}' and permission not like '%.manage'
$$;
insert into auth.users (id) values ('${ALICE}'), ('${BOB}') on conflict do nothing;
grant usage on schema auth to authenticated;
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

const connect = (tenant: string, account: string, extra = "{}"): string =>
  `(better_supabase.upsert_connection('${tenant}', 'google', '${account}', '${extra}'::jsonb) ->> 'id')::uuid`;

const BOOT = { timeout: 60_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(["connections"], {});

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
      ACCESS,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("connections", BOOT, () => {
  it("leases a token refresh to one worker and records reauthorize", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid := ${connect(TENANT_A, "a@example.com", '{"credentialRef":{"provider":"vault","tenant":"x"},"tokenExpiresAt":"2000-01-01T00:00:00Z"}')};
  v_claim jsonb;
  v_again jsonb;
begin
  if (better_supabase.upsert_connection('${TENANT_A}', 'google', 'a@example.com', '{"label":"Work"}') ->> 'created')::boolean then
    raise exception 'the same account connected twice';
  end if;
  begin
    perform better_supabase.upsert_connection('${TENANT_A}', 'google', 'a@example.com', '{"label":"Old","expectedVersion":"2000-01-01T00:00:00Z"}');
    raise exception 'a stale expectedVersion was accepted';
  exception when sqlstate 'BS409' then
    null;
  end;
  if jsonb_array_length(better_supabase.due_connection_refreshes(300, 10)) <> 1 then
    raise exception 'the expired token is not due';
  end if;
  v_claim := better_supabase.claim_connection_refresh(v_id, 60);
  if v_claim ->> 'claim' is null or v_claim -> 'credentialRef' ->> 'provider' <> 'vault' then
    raise exception 'no claim: %', v_claim;
  end if;
  v_again := better_supabase.claim_connection_refresh(v_id, 60);
  if v_again is not null then
    raise exception 'a second worker claimed a held refresh';
  end if;
  if jsonb_array_length(better_supabase.due_connection_refreshes(300, 10)) <> 0 then
    raise exception 'a leased refresh is still due';
  end if;
  if better_supabase.complete_connection_refresh(v_id, gen_random_uuid(), now() + interval '1 hour') then
    raise exception 'a stale claim completed the refresh';
  end if;
  if not better_supabase.complete_connection_refresh(v_id, (v_claim ->> 'claim')::uuid, now() + interval '1 hour') then
    raise exception 'the claim could not complete';
  end if;
  if (select expires_at < now() or refresh_claim is not null from better_supabase.connections where id = v_id) then
    raise exception 'the expiry or the lease was not stored';
  end if;
  v_claim := better_supabase.claim_connection_refresh(v_id, 60);
  if not better_supabase.fail_connection_refresh(v_id, (v_claim ->> 'claim')::uuid, 'invalid_grant', true) then
    raise exception 'the claim could not fail';
  end if;
  if (select status from better_supabase.connections where id = v_id) <> 'reauthorize' then
    raise exception 'a refused grant did not ask to reauthorize';
  end if;
  if better_supabase.claim_connection_refresh(v_id, 60) is not null then
    raise exception 'a connection waiting for reauthorization was claimed';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("backs off failed syncs, disables them and resets them", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid := ${connect(TENANT_A, "a@example.com")};
  v_sync jsonb;
  v_failed jsonb;
begin
  v_sync := better_supabase.claim_connection_sync(v_id, 'primary', 'calendar', 'c1', 300, false);
  if not (v_sync ->> 'fullResync')::boolean or v_sync ->> 'targetId' <> 'c1' then
    raise exception 'a new sync does not start with a full listing: %', v_sync;
  end if;
  if better_supabase.claim_connection_sync(v_id, 'primary', null, null, 300, true) is not null then
    raise exception 'a leased sync was claimed again';
  end if;
  if not better_supabase.complete_connection_sync((v_sync ->> 'id')::uuid, (v_sync ->> 'claim')::uuid, 'token-1') then
    raise exception 'the run could not complete';
  end if;
  v_sync := better_supabase.claim_connection_sync(v_id, 'primary');
  if v_sync ->> 'cursor' <> 'token-1' or (v_sync ->> 'fullResync')::boolean then
    raise exception 'the cursor was not kept: %', v_sync;
  end if;
  v_failed := better_supabase.fail_connection_sync((v_sync ->> 'id')::uuid, (v_sync ->> 'claim')::uuid, 'boom', false, 3, 60, 3600);
  if (v_failed ->> 'failures')::int <> 1 or (v_failed ->> 'disabled')::boolean
    or (v_failed ->> 'nextAttemptAt')::timestamptz not between now() + interval '59 seconds' and now() + interval '61 seconds' then
    raise exception 'the first failure did not back off a minute: %', v_failed;
  end if;
  if better_supabase.claim_connection_sync(v_id, 'primary') is not null then
    raise exception 'a sync ran before its backoff passed';
  end if;
  v_sync := better_supabase.claim_connection_sync(v_id, 'primary', null, null, 300, true);
  v_failed := better_supabase.fail_connection_sync((v_sync ->> 'id')::uuid, (v_sync ->> 'claim')::uuid, 'gone', true, 3, 60, 3600);
  if (v_failed ->> 'nextAttemptAt')::timestamptz not between now() + interval '119 seconds' and now() + interval '121 seconds' then
    raise exception 'the second failure did not double the delay: %', v_failed;
  end if;
  if (select cursor is not null or not full_resync from better_supabase.connection_syncs where id = (v_sync ->> 'id')::uuid) then
    raise exception 'a dropped cursor did not ask for a full resync';
  end if;
  v_sync := better_supabase.claim_connection_sync(v_id, 'primary', null, null, 300, true);
  v_failed := better_supabase.fail_connection_sync((v_sync ->> 'id')::uuid, (v_sync ->> 'claim')::uuid, 'again', false, 3, 60, 3600);
  if not (v_failed ->> 'disabled')::boolean then
    raise exception 'the third failure did not disable the sync';
  end if;
  if better_supabase.claim_connection_sync(v_id, 'primary', null, null, 300, true) is not null then
    raise exception 'a disabled sync was claimed';
  end if;
  if better_supabase.reset_connection_sync((v_sync ->> 'id')::uuid, false) then
    raise exception 'a caller without the manage permission reset the sync';
  end if;
  set local role authenticated;
  ${as(ALICE)}
  if jsonb_array_length(better_supabase.list_connection_syncs(v_id)) <> 1 then
    raise exception 'the manager does not see the sync';
  end if;
  if not better_supabase.reset_connection_sync((v_sync ->> 'id')::uuid, false) then
    raise exception 'the manager could not reset the sync';
  end if;
  reset role;
  if better_supabase.claim_connection_sync(v_id, 'primary') is null then
    raise exception 'a reset sync was not claimable';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("reports only the mappings a batch changed", async () => {
    await expect(
      run(`do $$
declare
  v_id uuid := ${connect(TENANT_A, "a@example.com")};
  v_changed jsonb;
  v_started timestamptz := clock_timestamp();
begin
  v_changed := better_supabase.changed_connection_mappings(v_id, 'primary', '[{"externalId":"e1","etag":"1"},{"externalId":"e2","etag":"1"}]');
  if jsonb_array_length(v_changed) <> 2 then
    raise exception 'new items are not pending: %', v_changed;
  end if;
  v_changed := better_supabase.upsert_connection_mappings(v_id, 'primary',
    '[{"externalId":"e1","etag":"1","subjectType":"calendar_event","subjectId":"l1"},{"externalId":"e2","etag":"1","subjectType":"calendar_event","subjectId":"l2"}]');
  if jsonb_array_length(v_changed) <> 2 or not (v_changed -> 0 ->> 'created')::boolean then
    raise exception 'new mappings are not reported as created: %', v_changed;
  end if;
  v_changed := better_supabase.changed_connection_mappings(v_id, 'primary', '[{"externalId":"e1","etag":"1"},{"externalId":"e2","etag":"2"}]');
  if jsonb_array_length(v_changed) <> 1 or v_changed -> 0 ->> 'externalId' <> 'e2' or v_changed -> 0 ->> 'subjectId' <> 'l2' then
    raise exception 'only the changed etag is pending: %', v_changed;
  end if;
  v_changed := better_supabase.upsert_connection_mappings(v_id, 'primary', '[{"externalId":"e1","etag":"1"},{"externalId":"e2","etag":"2"}]');
  if jsonb_array_length(v_changed) <> 1 or (v_changed -> 0 ->> 'created')::boolean or v_changed -> 0 ->> 'subjectId' <> 'l2' then
    raise exception 'an unchanged mapping was reported, or the record was lost: %', v_changed;
  end if;
  v_changed := better_supabase.upsert_connection_mappings(v_id, 'primary', '[{"externalId":"e1","etag":"1","deleted":true}]');
  if jsonb_array_length(v_changed) <> 1 or not (v_changed -> 0 ->> 'deleted')::boolean then
    raise exception 'a deletion was not reported: %', v_changed;
  end if;
  if jsonb_array_length(better_supabase.changed_connection_mappings(v_id, 'primary', '[{"externalId":"e1","etag":"1"}]')) <> 1 then
    raise exception 'a deleted item that comes back is not pending';
  end if;
  if jsonb_array_length(better_supabase.find_connection_mappings(v_id, 'primary', array['e1', 'e2', 'e3'])) <> 2 then
    raise exception 'find does not return both mappings';
  end if;
  update better_supabase.connection_mappings set last_seen_at = now() - interval '1 day' where external_id = 'e2';
  v_changed := better_supabase.stale_connection_mappings(v_id, 'primary', v_started);
  if jsonb_array_length(v_changed) <> 1 or v_changed -> 0 ->> 'externalId' <> 'e2' then
    raise exception 'the unseen live mapping is not stale: %', v_changed;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("keeps each tenant's connections to its members", async () => {
    await expect(
      run(`do $$
declare
  v_a uuid := ${connect(TENANT_A, "a@example.com")};
  v_b uuid := ${connect(TENANT_B, "team@example.com")};
  v_own uuid := ${connect(TENANT_B, "bob@example.com", `{"userId":"${BOB}"}`)};
  v_sync jsonb := better_supabase.claim_connection_sync(v_a, 'primary');
  v_deleted jsonb;
begin
  perform better_supabase.upsert_connection_mappings(v_a, 'primary', '[{"externalId":"e1","etag":"1"}]');
  set local role authenticated;
  ${as(BOB)}
  if better_supabase.get_connection(v_a) is not null
    or jsonb_array_length(better_supabase.list_connections('${TENANT_A}')) <> 0
    or jsonb_array_length(better_supabase.list_connection_syncs(v_a)) <> 0
    or exists (select 1 from better_supabase.connection_mappings) then
    raise exception 'a member of another tenant sees tenant A''s connections';
  end if;
  if jsonb_array_length(better_supabase.list_connections('${TENANT_B}')) <> 2 then
    raise exception 'the reader does not see the tenant''s connections';
  end if;
  if better_supabase.delete_connection(v_a) is not null then
    raise exception 'another tenant''s member deleted a connection';
  end if;
  begin
    perform better_supabase.delete_connection(v_b);
    raise exception 'allowed';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform better_supabase.upsert_connection('${TENANT_B}', 'google', 'x', '{}');
    raise exception 'allowed';
  exception when insufficient_privilege then
    null;
  end;
  v_deleted := better_supabase.delete_connection(v_own);
  if v_deleted ->> 'accountId' <> 'bob@example.com' then
    raise exception 'a member could not disconnect their own account';
  end if;
  ${as(ALICE)}
  if jsonb_array_length(better_supabase.list_connections('${TENANT_A}')) <> 1
    or (select count(*) from better_supabase.connection_mappings) <> 1 then
    raise exception 'the manager does not see the tenant''s rows';
  end if;
  if better_supabase.delete_connection(v_a) is null then
    raise exception 'the manager could not disconnect';
  end if;
  reset role;
  if exists (select 1 from better_supabase.connection_syncs where connection_id = v_a)
    or exists (select 1 from better_supabase.connection_mappings where connection_id = v_a) then
    raise exception 'disconnecting left the sync state behind';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
