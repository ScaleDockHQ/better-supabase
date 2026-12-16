import { describe, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const ALICE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1";
const BOB = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2";
const CAROL = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3";

const PRELUDE = `do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create table public.contacts (
  id uuid primary key,
  organization_id uuid not null,
  email text,
  mobile text,
  first_name text
);`;

// Everyone may do everything: these checks are about sending, not access.
const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;`;

// The segment is evaluated by the segments module, which has its own tests; here
// the members are inserted by hand and the evaluation leaves them alone.
const STUB = `
create or replace function better_supabase.evaluate_segment(segment uuid)
returns jsonb language sql as $$ select '{}'::jsonb $$;
create or replace function better_supabase.consent_missing(tenant uuid, subject_type text, subject_id text, purpose_key text)
returns boolean language sql stable as $$ select subject_id = '${CAROL}' $$;`;

const SEED = `
insert into public.contacts values
  ('${ALICE}', '${TENANT}', 'Alice@Example.com ', '+14155550101', 'Alice'),
  ('${BOB}', '${TENANT}', null, '+14155550102', 'Bob'),
  ('${CAROL}', '${TENANT}', 'carol@example.com', null, 'Carol');`;

const schemaOf = (): readonly string[] =>
  renderBlocks(
    [
      "memberships",
      "permissions",
      "subjects",
      "automations",
      "segments",
      "consents",
      "campaigns",
    ],
    {
      subjects: { contact: { table: "public.contacts", idType: "uuid" } },
      modules: {
        campaigns: {
          options: {
            addresses: {
              contact: {
                email: "email",
                sms: "mobile",
                variables: { firstName: "first_name" },
              },
            },
          },
        },
      },
    },
  )
    .filter((file) => file.kind === "schema")
    .map((file) =>
      file.contents
        .replaceAll(
          /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
          "",
        )
        .replaceAll(/^create index[^;]*using gist[^;]*;$/gimu, ""),
    );

const CAMPAIGNS: LiteLayout = {
  migrations: [PRELUDE, ...schemaOf(), ALLOW, STUB],
  seed: [SEED],
};

const db = liteLayouts([CAMPAIGNS]);

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

// A draft email campaign to a segment of the three contacts.
const check = (body: string, channel = "email"): string => `do $$
declare
  v_segment uuid := gen_random_uuid();
  v_campaign jsonb;
  v_id uuid;
  v_result jsonb;
  v_claims jsonb;
  v_hint text;
begin
  ${SERVICE}
  insert into better_supabase.segments (id, tenant_id, name, subject_type, conditions)
  values (v_segment, '${TENANT}', 'Everyone', 'contact', '{}'::jsonb);
  insert into better_supabase.segment_members (segment_id, tenant_id, subject_id)
  values (v_segment, '${TENANT}', '${ALICE}'), (v_segment, '${TENANT}', '${BOB}'), (v_segment, '${TENANT}', '${CAROL}');
  v_campaign := better_supabase.upsert_campaign('${TENANT}', jsonb_build_object(
    'key', 'spring', 'name', 'Spring sale', 'channel', '${channel}', 'segmentId', v_segment,
    'subjectLine', 'Hello {{firstName}}', 'bodyText', 'Hi {{firstName}}', 'consentPurpose', 'marketing_email'));
  v_id := (v_campaign ->> 'id')::uuid;
${body}
end $$;`;

const statusOf = (who: string): string =>
  `(select r.status || ':' || coalesce(r.reason, '') from better_supabase.campaign_recipients r where r.campaign_id = v_id and r.subject_id = '${who}')`;

describe("campaigns in Postgres", () => {
  it("builds recipients from the segment and skips a record without an address", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  if v_campaign ->> 'status' <> 'draft' then raise exception 'draft %', v_campaign; end if;
  v_result := better_supabase.launch_campaign(v_id);
  if v_result ->> 'status' <> 'sending' or (v_result ->> 'recipientCount')::int <> 2 or v_result ->> 'subjectType' <> 'contact' then
    raise exception 'launch %', v_result;
  end if;
  if ${statusOf(ALICE)} <> 'queued:' or ${statusOf(BOB)} <> 'skipped:no_address' then
    raise exception 'recipients % %', ${statusOf(ALICE)}, ${statusOf(BOB)};
  end if;
  if (select r.address from better_supabase.campaign_recipients r where r.campaign_id = v_id and r.subject_id = '${ALICE}') <> 'alice@example.com' then
    raise exception 'address not normalised';
  end if;
  if (select r.variables ->> 'firstName' from better_supabase.campaign_recipients r where r.campaign_id = v_id and r.subject_id = '${ALICE}') <> 'Alice' then
    raise exception 'variables';
  end if;
  begin
    perform better_supabase.launch_campaign(v_id);
    raise exception 'launched twice';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_STATE' then raise; end if;
  end;
  begin
    perform better_supabase.upsert_campaign('${TENANT}', jsonb_build_object('id', v_id, 'name', 'Changed'));
    raise exception 'changed a launched campaign';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_STATE' then raise; end if;
  end;`),
    );
  });

  it("holds back a suppressed address and a record without consent when it claims", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  perform better_supabase.launch_campaign(v_id);
  perform better_supabase.add_campaign_suppression('${TENANT}', ' Alice@Example.com', '*', 'manual');
  v_claims := better_supabase.claim_campaign_batch(v_id);
  if jsonb_array_length(v_claims) <> 0 then raise exception 'claimed %', v_claims; end if;
  if ${statusOf(ALICE)} <> 'skipped:suppressed' or ${statusOf(CAROL)} <> 'skipped:no_consent' then
    raise exception 'held back % %', ${statusOf(ALICE)}, ${statusOf(CAROL)};
  end if;
  if (select status from better_supabase.campaigns where id = v_id) <> 'sent' then
    raise exception 'a campaign with nothing left to send settles';
  end if;`),
    );
  });

  it("sends within the throttle and settles the campaign when the last recipient is done", async () => {
    await db.run(
      CAMPAIGNS,
      `do $$
declare
  v_segment uuid := gen_random_uuid();
  v_id uuid;
  v_claims jsonb;
  v_first uuid;
  v_second uuid;
begin
  ${SERVICE}
  insert into better_supabase.segments (id, tenant_id, name, subject_type, conditions)
  values (v_segment, '${TENANT}', 'Everyone', 'contact', '{}'::jsonb);
  insert into better_supabase.segment_members (segment_id, tenant_id, subject_id)
  values (v_segment, '${TENANT}', '${ALICE}'), (v_segment, '${TENANT}', '${CAROL}');
  v_id := (better_supabase.upsert_campaign('${TENANT}', jsonb_build_object(
    'key', 'slow', 'name', 'Slow', 'channel', 'email', 'segmentId', v_segment,
    'subjectLine', 'Hi', 'bodyText', 'Hi', 'throttlePerMinute', 1)) ->> 'id')::uuid;
  perform better_supabase.launch_campaign(v_id);
  v_claims := better_supabase.claim_campaign_batch(v_id);
  if jsonb_array_length(v_claims) <> 1 or v_claims -> 0 ->> 'bodyText' <> 'Hi' or v_claims -> 0 ->> 'channel' <> 'email' then
    raise exception 'first claim %', v_claims;
  end if;
  v_first := (v_claims -> 0 ->> 'id')::uuid;
  if jsonb_array_length(better_supabase.claim_campaign_batch(v_id)) <> 0 then
    raise exception 'throttle';
  end if;
  perform better_supabase.record_campaign_delivery(v_first, 'sent', 'msg-1', 'resend');
  if (select status from better_supabase.campaigns where id = v_id) <> 'sending' then
    raise exception 'settled early';
  end if;
  update better_supabase.campaign_recipients set claimed_at = now() - interval '2 minutes' where campaign_id = v_id;
  v_claims := better_supabase.claim_campaign_batch(v_id);
  v_second := (v_claims -> 0 ->> 'id')::uuid;
  perform better_supabase.record_campaign_delivery(v_second, 'failed', null, null, 'boom');
  if (select status from better_supabase.campaigns where id = v_id) <> 'sent' then
    raise exception 'not settled';
  end if;
  if better_supabase.record_campaign_delivery(v_first, 'sent') is not null then
    raise exception 'recorded a delivery twice';
  end if;
  if (better_supabase.campaign_stats(v_id) -> 'byStatus' ->> 'failed') <> '1' then
    raise exception 'stats %', better_supabase.campaign_stats(v_id);
  end if;
end $$;`,
    );
  });

  it("suppresses on a bounce, a complaint and an unsubscribe, and records opens", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  perform better_supabase.launch_campaign(v_id);
  update better_supabase.campaign_recipients set status = 'sent', provider = 'resend', provider_message_id = 'm-' || subject_id, sent_at = now()
  where campaign_id = v_id and status = 'queued';
  v_result := better_supabase.record_campaign_feedback('resend', 'm-${ALICE}', 'open');
  if v_result ->> 'openedAt' is null then raise exception 'open %', v_result; end if;
  v_result := better_supabase.record_campaign_feedback('resend', 'm-${ALICE}', 'bounce', '{"type": "hard"}');
  if v_result ->> 'status' <> 'bounced'
    or not exists (select 1 from better_supabase.campaign_suppressions where address = 'alice@example.com' and channel = 'email' and reason = 'bounce') then
    raise exception 'bounce %', v_result;
  end if;
  v_result := better_supabase.record_campaign_feedback('resend', 'm-${CAROL}', 'complaint');
  if not exists (select 1 from better_supabase.campaign_suppressions where address = 'carol@example.com' and channel = '*' and reason = 'complaint') then
    raise exception 'complaint';
  end if;
  if better_supabase.record_campaign_feedback('resend', 'unknown', 'click') is not null then
    raise exception 'unknown message';
  end if;
  v_result := better_supabase.unsubscribe_campaign_address('${TENANT}', 'Dan@Example.com', 'email', v_id);
  if v_result ->> 'address' <> 'dan@example.com' or v_result ->> 'reason' <> 'unsubscribed' then
    raise exception 'unsubscribe %', v_result;
  end if;
  if better_supabase.unsubscribe_campaign_address('${TENANT}', 'dan@example.com', 'email') ->> 'id' <> v_result ->> 'id' then
    raise exception 'unsubscribe is not idempotent';
  end if;
  if jsonb_array_length(better_supabase.list_campaign_suppressions('${TENANT}', 'email')) <> 2 then
    raise exception 'list %', better_supabase.list_campaign_suppressions('${TENANT}');
  end if;
  if not better_supabase.remove_campaign_suppression((v_result ->> 'id')::uuid)
    or better_supabase.remove_campaign_suppression((v_result ->> 'id')::uuid) then
    raise exception 'remove';
  end if;`),
    );
  });

  it("credits a conversion to the last campaign that reached the record, once per reference", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  perform better_supabase.launch_campaign(v_id);
  update better_supabase.campaign_recipients set status = 'sent', sent_at = now() - interval '2 days'
  where campaign_id = v_id and subject_id = '${ALICE}';
  v_result := better_supabase.record_campaign_conversion('${TENANT}', 'contact', '${ALICE}', 'order-1', 4900, 'eur');
  if v_result ->> 'campaignId' <> v_id::text or v_result ->> 'currency' <> 'EUR' or (v_result ->> 'value')::int <> 4900 then
    raise exception 'conversion %', v_result;
  end if;
  if better_supabase.record_campaign_conversion('${TENANT}', 'contact', '${ALICE}', 'order-1', 4900, 'EUR') ->> 'id' <> v_result ->> 'id' then
    raise exception 'not idempotent';
  end if;
  if better_supabase.record_campaign_conversion('${TENANT}', 'contact', '${ALICE}', 'order-2', null, null, 'other') is not null
    or better_supabase.record_campaign_conversion('${TENANT}', 'contact', '${ALICE}', 'order-3', null, null, null, 1) is not null
    or better_supabase.record_campaign_conversion('${TENANT}', 'contact', '${BOB}', 'order-4') is not null then
    raise exception 'credited outside the key or the window or without a message';
  end if;
  v_result := better_supabase.campaign_stats(v_id);
  if (v_result ->> 'conversions')::int <> 1 or (v_result -> 'conversionValue' ->> 'EUR')::int <> 4900 then
    raise exception 'stats %', v_result;
  end if;`),
    );
  });

  it("cancels a campaign, skips what was queued and validates a draft", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  perform better_supabase.launch_campaign(v_id);
  v_result := better_supabase.cancel_campaign(v_id);
  if v_result ->> 'status' <> 'cancelled' or ${statusOf(ALICE)} <> 'skipped:cancelled' then
    raise exception 'cancel % %', v_result, ${statusOf(ALICE)};
  end if;
  begin
    perform better_supabase.cancel_campaign(v_id);
    raise exception 'cancelled twice';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_STATE' then raise; end if;
  end;
  begin
    perform better_supabase.upsert_campaign('${TENANT}', jsonb_build_object('key', 'x', 'name', 'X', 'channel', 'email', 'bodyText', 'Hi'));
    raise exception 'email without a subject';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_INVALID' then raise; end if;
  end;
  begin
    perform better_supabase.upsert_campaign('${TENANT}', jsonb_build_object('key', 'spring', 'name', 'Again', 'channel', 'sms', 'bodyText', 'Hi'));
    raise exception 'duplicate key';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_KEY_TAKEN' then raise; end if;
  end;
  if (better_supabase.page_campaigns('${TENANT}', '{"status": "cancelled"}') -> 'items' -> 0 ->> 'key') <> 'spring' then
    raise exception 'page %', better_supabase.page_campaigns('${TENANT}', '{}');
  end if;
  if better_supabase.get_campaign(v_id) ->> 'key' <> 'spring' or better_supabase.list_campaign_recipients(v_id, 'skipped') is null then
    raise exception 'get';
  end if;`),
    );
  });

  it("previews the audience without writing recipients", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  v_result := better_supabase.preview_campaign_audience(v_id, 10);
  if (v_result ->> 'total')::int <> 3 or (v_result ->> 'reachable')::int <> 1
    or (v_result -> 'heldBack' ->> 'no_address')::int <> 1 or (v_result -> 'heldBack' ->> 'no_consent')::int <> 1
    or v_result -> 'sample' -> 0 ->> 'subjectId' <> '${ALICE}' or v_result -> 'sample' -> 0 ->> 'reason' is not null
    or jsonb_array_length(v_result -> 'sample') <> 3 then
    raise exception 'preview %', v_result;
  end if;
  if exists (select 1 from better_supabase.campaign_recipients r where r.campaign_id = v_id) then
    raise exception 'a preview wrote recipients';
  end if;
  perform better_supabase.add_campaign_suppression('${TENANT}', 'alice@example.com', 'email', 'manual');
  v_result := better_supabase.preview_campaign_audience(v_id, 0);
  if (v_result ->> 'reachable')::int <> 0 or (v_result -> 'heldBack' ->> 'suppressed')::int <> 1
    or jsonb_array_length(v_result -> 'sample') <> 0 then
    raise exception 'suppressed preview %', v_result;
  end if;`),
    );
  });

  it("refuses a launch when the audience grew past the confirmed count", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  begin
    perform better_supabase.launch_campaign(v_id, null, 0);
    raise exception 'launched past the confirmed count';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_AUDIENCE_CHANGED' then raise; end if;
  end;
  if (select status from better_supabase.campaigns where id = v_id) <> 'draft'
    or exists (select 1 from better_supabase.campaign_recipients r where r.campaign_id = v_id) then
    raise exception 'a refused launch left rows behind';
  end if;
  v_result := better_supabase.launch_campaign(v_id, null, 1);
  if v_result ->> 'status' <> 'sending' then raise exception 'confirmed launch %', v_result; end if;`),
    );
  });

  it("claims a test send that never becomes a recipient, within its limits", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  v_result := better_supabase.claim_campaign_test_send(v_id, array[' Me@Example.com', 'me@example.com', 'you@example.com']);
  if jsonb_array_length(v_result -> 'addresses') <> 2 or not (v_result -> 'addresses' ? 'me@example.com')
    or v_result ->> 'subjectLine' <> 'Hello {{firstName}}' or v_result ->> 'channel' <> 'email' then
    raise exception 'test send %', v_result;
  end if;
  if exists (select 1 from better_supabase.campaign_recipients r where r.campaign_id = v_id)
    or exists (select 1 from better_supabase.campaign_suppressions) then
    raise exception 'a test send wrote recipients or suppressions';
  end if;
  begin
    perform better_supabase.claim_campaign_test_send(v_id, array['a@x.io', 'b@x.io', 'c@x.io', 'd@x.io', 'e@x.io', 'f@x.io']);
    raise exception 'six addresses';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_INVALID' then raise; end if;
  end;
  begin
    perform better_supabase.claim_campaign_test_send(v_id);
    raise exception 'no address';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_TEST_NO_ADDRESS' then raise; end if;
  end;
  insert into better_supabase.campaign_test_sends (campaign_id, tenant_id, address)
  select v_id, '${TENANT}', 'x' || g || '@example.com' from generate_series(1, 17) g;
  begin
    perform better_supabase.claim_campaign_test_send(v_id, array['late@example.com', 'later@example.com']);
    raise exception 'past the hourly limit';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_TEST_RATE_LIMITED' then raise; end if;
  end;
  perform better_supabase.claim_campaign_test_send(v_id, array['last@example.com']);`),
    );
  });

  it("needs no launch approval without the option", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  begin
    perform better_supabase.request_campaign_launch_approval(v_id, 1);
    raise exception 'filed an approval';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'CAMPAIGN_APPROVAL_NOT_REQUIRED' then raise; end if;
  end;`),
    );
  });

  it("keeps another organization's campaigns out of a page", async () => {
    await db.run(
      CAMPAIGNS,
      check(`
  if jsonb_array_length(better_supabase.page_campaigns('${OTHER}', '{}') -> 'items') <> 0 then
    raise exception 'saw another organization';
  end if;`),
    );
  });
});
