import { describe, expect, it } from "vitest";

import type { LiteLayout } from "../../support/lite-layouts.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "99999999-9999-4999-8999-999999999999";
const ALICE = "22222222-2222-4222-8222-222222222222";
const BOB = "33333333-3333-4333-8333-333333333333";
const ITEM_ALICE = "44444444-4444-4444-8444-444444444441";
const ITEM_EMPTY = "44444444-4444-4444-8444-444444444442";
const ITEM_BOB = "44444444-4444-4444-8444-444444444443";
const ITEM_OTHER = "44444444-4444-4444-8444-444444444444";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const APP = `
create table public.items (
  id uuid primary key,
  organization_id uuid not null,
  owner_id uuid not null
);
`;

const AS_ALICE = `
  perform set_config('request.jwt.claims', '{"sub":"${ALICE}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${ALICE}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
`;

const AS_SERVICE = `
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
`;

const layoutOf = (
  files: ReturnType<typeof renderBlocks>,
  seed: string,
): LiteLayout => ({
  migrations: [
    ROLES,
    APP,
    ...files
      .filter((file) => file.kind === "schema")
      .map((file) => file.contents),
  ],
  seed: [
    ...files
      .filter((file) => file.kind === "data")
      .map((file) => file.contents),
    seed,
  ],
});

const RECORD_FILES = renderBlocks(["audit", "subjects", "custom-fields"], {
  subjects: {
    item: {
      table: "public.items",
      idType: "uuid",
      permissions: { read: { key: "items.read", owner: "owner_id" } },
      auditReads: true,
    },
  },
  modules: {
    "custom-fields": { options: { readAccess: "record" } },
    subjects: { options: { reads: { collapseSeconds: 0 } } },
  },
});

const RECORD_SEED = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select permission <> 'items.read' $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
create or replace function better_supabase.member_organization_ids()
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into public.items (id, organization_id, owner_id) values
  ('${ITEM_ALICE}', '${TENANT}', '${ALICE}'),
  ('${ITEM_EMPTY}', '${TENANT}', '${ALICE}'),
  ('${ITEM_BOB}', '${TENANT}', '${BOB}'),
  ('${ITEM_OTHER}', '${OTHER}', '${ALICE}');
`;

const INLINE_FILES = renderBlocks(["audit", "custom-fields"], {
  modules: {
    audit: { options: { blockTables: "none" } },
    "custom-fields": {
      options: {
        layout: "inline",
        auditReads: true,
        valueWrite: { contact: "contacts.update" },
      },
    },
  },
});

const INLINE_SEED = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select scope_id = '${TENANT}'::uuid $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
create or replace function better_supabase.member_organization_ids()
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
`;

const RECORD_LAYOUT = layoutOf(RECORD_FILES, RECORD_SEED);
const INLINE_LAYOUT = layoutOf(INLINE_FILES, INLINE_SEED);

const db = liteLayouts([RECORD_LAYOUT, INLINE_LAYOUT]);

describe("custom-fields batch reads", () => {
  it("applies per-record access checks and logs subject reads once per distinct nonempty record", async () => {
    await expect(
      db.run(
        RECORD_LAYOUT,
        `do $$
declare
  v_plain uuid;
  v_secret uuid;
  v_batch jsonb;
  v_logged text[];
begin
  ${AS_SERVICE}
  v_plain := (better_supabase.upsert_field_definition('${TENANT}', 'item', 'color', 'Color', 'text', false) ->> 'id')::uuid;
  v_secret := (better_supabase.upsert_field_definition('${TENANT}', 'item', 'pin', 'PIN', 'text', true) ->> 'id')::uuid;
  perform better_supabase.set_field_value('${TENANT}', 'item', '${ITEM_ALICE}', v_plain, 'blue');
  perform better_supabase.set_field_value('${TENANT}', 'item', '${ITEM_ALICE}', v_secret, '1234');
  perform better_supabase.set_field_value('${TENANT}', 'item', '${ITEM_BOB}', v_plain, 'red');
  perform better_supabase.set_field_value('${OTHER}', 'item', '${ITEM_OTHER}', v_plain, 'green');
  delete from better_supabase.audit_events;

  ${AS_ALICE}
  v_batch := better_supabase.get_field_values_for_subjects(
    '${TENANT}',
    'item',
    array['${ITEM_ALICE}', '${ITEM_BOB}', '${ITEM_EMPTY}', '${ITEM_OTHER}', '${ITEM_ALICE}']
  );

  if jsonb_array_length(v_batch -> '${ITEM_ALICE}') <> 1
    or v_batch -> '${ITEM_ALICE}' -> 0 ->> 'key' <> 'color'
    or v_batch -> '${ITEM_ALICE}' -> 0 ->> 'text' <> 'blue' then
    raise exception 'alice item wrong: %', v_batch -> '${ITEM_ALICE}';
  end if;
  if v_batch -> '${ITEM_BOB}' <> '[]'::jsonb then
    raise exception 'bob item should be denied: %', v_batch -> '${ITEM_BOB}';
  end if;
  if v_batch -> '${ITEM_EMPTY}' <> '[]'::jsonb then
    raise exception 'empty item should be []: %', v_batch -> '${ITEM_EMPTY}';
  end if;
  if v_batch -> '${ITEM_OTHER}' <> '[]'::jsonb then
    raise exception 'other tenant item should be []: %', v_batch -> '${ITEM_OTHER}';
  end if;

  select coalesce(array_agg(record_id order by record_id), '{}'::text[]) into v_logged
  from better_supabase.audit_events
  where event_type = 'subject.accessed' and metadata ->> 'function' = 'get_field_values_for_subjects';

  if v_logged <> array['${ITEM_ALICE}'] then
    raise exception 'expected read log only for alice item, got %', v_logged;
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("audits inline batch reads once per distinct nonempty record and keeps id/text rows", async () => {
    await expect(
      db.run(
        INLINE_LAYOUT,
        `do $$
declare
  v_batch jsonb;
  v_audited text[];
begin
  ${AS_ALICE}
  perform better_supabase.set_field_value('${TENANT}', 'contact', 'c-1', gen_random_uuid(), 'first');
  perform better_supabase.set_field_value('${TENANT}', 'contact', 'c-1', gen_random_uuid(), 'second');
  perform better_supabase.set_field_value('${TENANT}', 'contact', 'c-2', gen_random_uuid(), 'third');
  delete from better_supabase.audit_events;

  v_batch := better_supabase.get_field_values_for_subjects(
    '${TENANT}',
    'contact',
    array['c-1', 'c-2', 'c-empty', 'c-1']
  );

  if jsonb_array_length(v_batch -> 'c-1') <> 2
    or (v_batch -> 'c-1' -> 0 ? 'definitionId')
    or jsonb_array_length(v_batch -> 'c-2') <> 1
    or v_batch -> 'c-empty' <> '[]'::jsonb then
    raise exception 'inline batch wrong: %', v_batch;
  end if;

  select coalesce(array_agg(record_id order by record_id), '{}'::text[]) into v_audited
  from better_supabase.audit_events
  where event_type = 'field_value.viewed' and category = 'read';

  if v_audited <> array['c-1', 'c-2'] then
    raise exception 'expected inline audit for c-1 and c-2 only, got %', v_audited;
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});
