import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;

create schema if not exists extensions;
create function extensions.digest(data bytea, type text) returns bytea
language sql immutable as $$ select sha256(data) $$;
`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$ select '${TENANT}'::uuid $$;
insert into auth.users (id) values ('${ALICE}');
insert into better_supabase.memberships (organization_id, user_id, role) values ('${TENANT}', '${ALICE}', 'owner');
`;

const SCENARIO = `
do $$
declare
  t uuid := '11111111-1111-4111-8111-111111111111';
  le uuid;
  v jsonb; v_head jsonb; v_rec jsonb; v_res jsonb; v_id uuid;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v := better_supabase.create_legal_entity(t, 'NL1', 'Acme BV');
  le := (v->>'id')::uuid;
  -- no format yet
  begin
    perform better_supabase.resolve_print_format(t, 'invoice', le, 'nl');
    raise exception 'should have no format';
  exception when sqlstate 'P0002' then null; end;
  -- organization letterhead and format
  v_head := better_supabase.upsert_letterhead(t, 'default', null, '{"senderName":"Org"}');
  if (v_head->>'version')::int <> 1 then raise exception 'version 1 expected'; end if;
  v := better_supabase.upsert_print_format(t, 'invoice', '{"paper":"A4"}');
  v_res := better_supabase.resolve_print_format(t, 'invoice', le, 'nl');
  if v_res->'letterhead'->>'senderName' <> 'Org' then raise exception 'org letterhead expected: %', v_res; end if;
  -- same content again keeps the version
  v_head := better_supabase.upsert_letterhead(t, 'default', null, '{"senderName":"Org"}');
  if (v_head->>'version')::int <> 1 then raise exception 'unchanged save must keep the version'; end if;
  v := better_supabase.upsert_print_format(t, 'invoice', '{"paper":"A4"}');
  if (v->>'version')::int <> 1 then raise exception 'unchanged format keeps the version'; end if;
  -- a stale expectedVersion is refused, the current one is accepted
  begin
    perform better_supabase.upsert_letterhead(t, 'default', null, '{"senderName":"Late","expectedVersion":"2000-01-01T00:00:00Z"}');
    raise exception 'stale letterhead should fail';
  exception when sqlstate 'BS409' then null; end;
  begin
    perform better_supabase.upsert_print_format(t, 'invoice', '{"paper":"A5","expectedVersion":"2000-01-01T00:00:00Z"}');
    raise exception 'stale format should fail';
  exception when sqlstate 'BS409' then null; end;
  perform better_supabase.upsert_letterhead(t, 'default', null, jsonb_build_object('senderName', 'Org', 'expectedVersion', v_head->>'updatedAt'));
  perform better_supabase.upsert_print_format(t, 'invoice', jsonb_build_object('paper', 'A4', 'expectedVersion', v->>'updatedAt'));
  -- entity letterhead beats the organization's
  perform better_supabase.upsert_letterhead(t, 'default', le, '{"senderName":"Entity"}');
  v_res := better_supabase.resolve_print_format(t, 'invoice', le, 'nl');
  if v_res->'letterhead'->>'senderName' <> 'Entity' then raise exception 'entity letterhead expected: %', v_res; end if;
  -- entity format with a locale beats the org format
  perform better_supabase.upsert_print_format(t, 'invoice', '{"paper":"Letter"}', le, 'nl');
  v_res := better_supabase.resolve_print_format(t, 'invoice', le, 'nl');
  if v_res->>'paper' <> 'Letter' then raise exception 'entity locale format expected: %', v_res; end if;
  v_res := better_supabase.resolve_print_format(t, 'invoice', null, 'nl');
  if v_res->>'paper' <> 'A4' then raise exception 'org format expected without an entity: %', v_res; end if;
  if jsonb_array_length(better_supabase.list_letterheads(t)) <> 2 then raise exception 'two letterheads expected'; end if;
  if jsonb_array_length(better_supabase.list_print_formats(t, 'invoice')) <> 2 then raise exception 'two formats expected'; end if;
  -- print, then edit the letterhead: the snapshot stays
  v_rec := better_supabase.record_printed_document(t, 'invoice', 'INV-1', repeat('a', 64), repeat('b', 64), 'docs/inv-1.pdf', 1200, 'test', le, 'nl');
  perform better_supabase.upsert_letterhead(t, 'default', le, '{"senderName":"Renamed"}');
  v_rec := better_supabase.list_printed_documents(t, 'invoice', 'INV-1')->0;
  if v_rec->'letterhead'->>'senderName' <> 'Entity' then raise exception 'snapshot must not change: %', v_rec; end if;
  v_res := better_supabase.resolve_print_format(t, 'invoice', le, 'nl');
  if v_res->'letterhead'->>'senderName' <> 'Renamed' or (v_res->'letterhead'->>'version')::int <> 2 then raise exception 'new version expected: %', v_res; end if;
  -- printed documents are append-only
  begin delete from better_supabase.printed_documents; raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
  begin update better_supabase.printed_documents set renderer = 'x'; raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
end $$;
`;

const MODULES = [
  "memberships",
  "permissions",
  "legal-entities",
  "print-formats",
];

describe("print-formats module", () => {
  it(
    "resolves entity before organization and keeps printed snapshots",
    { timeout: 180_000 },
    async () => {
      const files = renderBlocks(MODULES, {});
      const schema = files.filter((file) => file.kind === "schema");

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [ROLES, ...schema.map((file) => file.contents)],
        seed: [
          ...files
            .filter((file) => file.kind === "data")
            .map((file) => file.contents),
          ALLOW,
          SCENARIO,
        ],
      });

      expect(stack.url).not.toBe("");
    },
  );
});
