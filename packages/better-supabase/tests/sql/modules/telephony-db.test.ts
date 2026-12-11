import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const ALICE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const BOB = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.contacts (
  id uuid primary key,
  organization_id uuid not null,
  mobile text,
  phone text
);`;

// Everyone may do everything: these checks are about calls, not access.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;`;

const SEED = `
insert into public.contacts values
  ('${ALICE}', '${TENANT}', '+1 (415) 555-0111', '+14155550112'),
  ('${BOB}', '${OTHER}', '+14155550111', null);`;

const schemaOf = (): readonly string[] =>
  renderBlocks(["memberships", "permissions", "subjects", "telephony"], {
    subjects: { contact: { table: "public.contacts", idType: "uuid" } },
    modules: {
      telephony: {
        options: { parties: { contact: { phone: ["mobile", "phone"] } } },
      },
    },
  })
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const TELEPHONY: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(), ALLOW],
  seed: [SEED],
};

const db = liteLayouts([TELEPHONY]);

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const check = (body: string, mode = "consent"): string => `do $$
declare
  v_number jsonb;
  v_call jsonb;
  v_result jsonb;
  v_hint text;
begin
  ${SERVICE}
  v_number := better_supabase.upsert_phone_number('${TENANT}', jsonb_build_object(
    'e164', '+14155550100', 'provider', 'twilio', 'label', 'Support', 'recordingMode', '${mode}'));
${body}
end $$;`;

const INBOUND = `jsonb_build_object('provider', 'twilio', 'providerCallId', 'CA1', 'direction', 'in',
  'status', 'ringing', 'from', '+14155550111', 'to', '+14155550100')`;

describe("telephony in Postgres", () => {
  it("registers a number once and refuses a bad one", async () => {
    await db.run(
      TELEPHONY,
      check(`
  if v_number ->> 'e164' <> '+14155550100' or v_number ->> 'recordingMode' <> 'consent' then raise exception 'number %', v_number; end if;
  begin
    perform better_supabase.upsert_phone_number('${OTHER}', jsonb_build_object('e164', '+14155550100', 'provider', 'x'));
    raise exception 'registered a number twice';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_NUMBER_TAKEN' then raise; end if;
  end;
  begin
    perform better_supabase.upsert_phone_number('${TENANT}', jsonb_build_object('e164', '0123', 'provider', 'x'));
    raise exception 'registered a bad number';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;
  v_result := better_supabase.upsert_phone_number('${TENANT}', jsonb_build_object('id', v_number ->> 'id', 'label', 'Sales', 'forwardTo', '+14155550199'));
  if v_result ->> 'label' <> 'Sales' or v_result ->> 'forwardTo' <> '+14155550199' or jsonb_array_length(better_supabase.list_phone_numbers('${TENANT}')) <> 1 then
    raise exception 'update %', v_result;
  end if;
  begin
    perform better_supabase.upsert_phone_number('${TENANT}', jsonb_build_object('id', v_number ->> 'id', 'label', 'Stale', 'expectedVersion', '2000-01-01T00:00:00Z'));
    raise exception 'a stale number write went through';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'STALE_WRITE' then raise; end if;
  end;
  v_result := better_supabase.upsert_phone_number('${TENANT}', jsonb_build_object('id', v_number ->> 'id', 'label', 'Fresh', 'expectedVersion', v_result ->> 'updatedAt'));
  if v_result ->> 'label' <> 'Fresh' then raise exception 'fresh version %', v_result; end if;
  if not better_supabase.delete_phone_number((v_number ->> 'id')::uuid) or better_supabase.delete_phone_number((v_number ->> 'id')::uuid) then
    raise exception 'delete';
  end if;`),
    );
  });

  it("writes a call from a webhook once, finds the organization by its number and links the contact", async () => {
    await db.run(
      TELEPHONY,
      check(`
  v_call := better_supabase.record_call(null, ${INBOUND});
  if v_call ->> 'organizationId' <> '${TENANT}' or v_call ->> 'subjectId' <> '${ALICE}' or v_call ->> 'subjectType' <> 'contact'
    or v_call ->> 'status' <> 'ringing' or v_call ->> 'numberId' <> v_number ->> 'id' then
    raise exception 'inbound %', v_call;
  end if;
  v_result := better_supabase.record_call(null, ${INBOUND} || jsonb_build_object('status', 'completed',
    'startedAt', '2026-01-01T10:00:00Z', 'answeredAt', '2026-01-01T10:00:05Z', 'endedAt', '2026-01-01T10:02:05Z'));
  if v_result ->> 'id' <> v_call ->> 'id' or v_result ->> 'status' <> 'completed' or (v_result ->> 'durationSeconds')::int <> 120 then
    raise exception 'update %', v_result;
  end if;
  if (select count(*) from better_supabase.calls) <> 1 then raise exception 'one row per provider call'; end if;
  begin
    perform better_supabase.record_call(null, jsonb_build_object('direction', 'in', 'from', '+1', 'to', '+19990000000'));
    raise exception 'recorded a call for no number';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_NUMBER_UNKNOWN' then raise; end if;
  end;
  if jsonb_array_length(better_supabase.calls_of('contact', '${ALICE}')) <> 1 or jsonb_array_length(better_supabase.calls_of('contact', '${BOB}')) <> 0 then
    raise exception 'calls_of';
  end if;`),
    );
  });

  it("matches an outbound call to a contact's second phone column and keeps an unmatched call unlinked", async () => {
    await db.run(
      TELEPHONY,
      check(`
  v_call := better_supabase.record_call('${TENANT}', jsonb_build_object('providerCallId', 'CA2', 'direction', 'out',
    'status', 'completed', 'from', '+14155550100', 'to', '+14155550112'));
  if v_call ->> 'subjectId' <> '${ALICE}' then raise exception 'second column %', v_call; end if;
  v_call := better_supabase.record_call('${TENANT}', jsonb_build_object('providerCallId', 'CA3', 'direction', 'out',
    'status', 'missed', 'from', '+14155550100', 'to', '+14155559999'));
  if v_call ->> 'subjectId' is not null then raise exception 'unmatched %', v_call; end if;
  v_result := better_supabase.update_call((v_call ->> 'id')::uuid, jsonb_build_object('summary', 'Left a voicemail',
    'subjectType', 'contact', 'subjectId', '${BOB}'));
  if v_result ->> 'subjectId' <> '${BOB}' or v_result ->> 'summary' <> 'Left a voicemail' then raise exception 'link %', v_result; end if;
  v_result := better_supabase.update_call((v_call ->> 'id')::uuid, jsonb_build_object('subjectType', null, 'subjectId', null));
  if v_result ->> 'subjectId' is not null then raise exception 'unlink %', v_result; end if;
  begin
    perform better_supabase.update_call((v_call ->> 'id')::uuid, jsonb_build_object('summary', 'Stale', 'expectedVersion', '2000-01-01T00:00:00Z'));
    raise exception 'a stale call write went through';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'STALE_WRITE' then raise; end if;
  end;
  v_result := better_supabase.update_call((v_call ->> 'id')::uuid, jsonb_build_object('summary', 'Fresh', 'expectedVersion', v_result ->> 'updatedAt'));
  if v_result ->> 'summary' <> 'Fresh' then raise exception 'fresh call version %', v_result; end if;
  begin
    perform better_supabase.update_call((v_call ->> 'id')::uuid, jsonb_build_object('subjectType', 'contact'));
    raise exception 'half a link';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;`),
    );
  });

  it("keeps a recording only as the number's mode and the caller's consent allow", async () => {
    await db.run(
      TELEPHONY,
      check(`
  v_call := better_supabase.record_call(null, ${INBOUND} || jsonb_build_object('recordingPath', 'recordings/ca1.mp3'));
  if v_call ->> 'recordingPath' is not null then raise exception 'kept without consent %', v_call; end if;
  v_call := better_supabase.record_call(null, ${INBOUND} || jsonb_build_object('recordingPath', 'recordings/ca1.mp3', 'recordingConsent', true));
  if v_call ->> 'recordingPath' <> 'recordings/ca1.mp3' then raise exception 'dropped with consent %', v_call; end if;
  begin
    perform better_supabase.record_call(null, ${INBOUND} || jsonb_build_object('recordingPath', 'https://example.com/a.mp3', 'recordingConsent', true));
    raise exception 'stored a URL';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;`),
    );
    await db.run(
      TELEPHONY,
      check(
        `
  v_call := better_supabase.record_call(null, ${INBOUND} || jsonb_build_object('recordingPath', 'recordings/ca1.mp3', 'recordingConsent', true));
  if v_call ->> 'recordingPath' is not null then raise exception 'kept with recording off %', v_call; end if;`,
        "off",
      ),
    );
    await db.run(
      TELEPHONY,
      check(
        `
  v_call := better_supabase.record_call(null, ${INBOUND} || jsonb_build_object('recordingPath', 'recordings/ca1.mp3'));
  if v_call ->> 'recordingPath' <> 'recordings/ca1.mp3' then raise exception 'dropped with always %', v_call; end if;`,
        "always",
      ),
    );
  });

  it("logs a call by hand, pages the log and validates", async () => {
    await db.run(
      TELEPHONY,
      check(`
  v_call := better_supabase.log_call('${TENANT}', jsonb_build_object('direction', 'out', 'from', '+14155550100', 'to', '+14155550111',
    'subjectType', 'contact', 'subjectId', '${ALICE}', 'durationSeconds', 61, 'summary', 'Followed up'));
  if v_call ->> 'provider' <> 'manual' or v_call ->> 'status' <> 'completed' or (v_call ->> 'durationSeconds')::int <> 61 then
    raise exception 'manual %', v_call;
  end if;
  perform better_supabase.record_call(null, ${INBOUND});
  v_result := better_supabase.page_calls('${TENANT}', '{"callDirection": "in"}');
  if jsonb_array_length(v_result -> 'items') <> 1 or v_result -> 'items' -> 0 ->> 'providerCallId' <> 'CA1' then
    raise exception 'page %', v_result;
  end if;
  if jsonb_array_length(better_supabase.page_calls('${TENANT}', '{"search": "Followed"}') -> 'items') <> 1 then
    raise exception 'search';
  end if;
  if better_supabase.get_call((v_call ->> 'id')::uuid) ->> 'summary' <> 'Followed up' then raise exception 'get'; end if;
  begin
    perform better_supabase.log_call('${TENANT}', jsonb_build_object('direction', 'sideways', 'from', '+1', 'to', '+2'));
    raise exception 'bad direction';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;
  begin
    perform better_supabase.log_call('${TENANT}', jsonb_build_object('direction', 'out', 'from', '+14155550100', 'to', '+2', 'subjectType', 'contact'));
    raise exception 'half a link';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;
  begin
    perform better_supabase.log_call('${TENANT}', jsonb_build_object('direction', 'out', 'from', '+14155550100', 'to', '+2', 'status', 'dancing'));
    raise exception 'bad status';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;
  begin
    perform better_supabase.log_call('${TENANT}', jsonb_build_object('direction', 'out', 'from', '', 'to', '+2'));
    raise exception 'no from';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CALL_INVALID' then raise; end if;
  end;`),
    );
  });
});
