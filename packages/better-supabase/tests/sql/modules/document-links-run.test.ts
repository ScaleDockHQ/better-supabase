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

const HOST = `
create table public.orders (id uuid primary key default gen_random_uuid(), organization_id uuid not null, number text, status text not null default 'draft');
create table public.order_lines (id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id), qty numeric not null);
create table public.invoices (id uuid primary key default gen_random_uuid(), organization_id uuid not null, status text not null default 'draft');
create table public.invoice_lines (id uuid primary key default gen_random_uuid(), invoice_id uuid not null references public.invoices(id), qty numeric not null);
create function public.build_invoice(tenant uuid, source_type text, source_id text, lines jsonb, params jsonb) returns jsonb language plpgsql as $$
declare v_inv uuid; v_out jsonb := '[]'; l jsonb; v_line uuid;
begin
  insert into public.invoices (organization_id) values (tenant) returning id into v_inv;
  for l in select * from jsonb_array_elements(lines) loop
    insert into public.invoice_lines (invoice_id, qty) values (v_inv, (l->>'quantity')::numeric) returning id into v_line;
    v_out := v_out || jsonb_build_object('sourceLineId', l->>'sourceLineId', 'targetLineId', v_line::text);
  end loop;
  return jsonb_build_object('id', v_inv::text, 'lines', v_out);
end $$;
`;

const SCENARIO = `
do $$
declare
  t uuid := '11111111-1111-4111-8111-111111111111';
  v_order uuid; v_l1 uuid; v_l2 uuid; v jsonb; v_inv uuid; v_inv2 uuid; r jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into public.orders (organization_id, number) values (t, 'O-1') returning id into v_order;
  insert into public.order_lines (order_id, qty) values (v_order, 10) returning id into v_l1;
  insert into public.order_lines (order_id, qty) values (v_order, 2) returning id into v_l2;
  -- copy 6 of line 1
  r := better_supabase.copy_document(t, 'order', v_order::text, 'invoice', jsonb_build_array(jsonb_build_object('sourceLineId', v_l1::text, 'quantity', 6)), '{}');
  v_inv := (r->>'targetId')::uuid;
  -- copy 4 more
  r := better_supabase.copy_document(t, 'order', v_order::text, 'invoice', jsonb_build_array(jsonb_build_object('sourceLineId', v_l1::text, 'quantity', 4)), '{}');
  v_inv2 := (r->>'targetId')::uuid;
  begin
    perform better_supabase.copy_document(t, 'order', v_order::text, 'invoice', jsonb_build_array(jsonb_build_object('sourceLineId', v_l1::text, 'quantity', 1)), '{}');
    raise exception 'should be over quantity';
  exception when sqlstate 'PT409' then null; end;
  -- cancelling the order fails with a live link
  begin
    update public.orders set status = 'cancelled' where id = v_order;
    raise exception 'should be live';
  exception when sqlstate 'PT409' then null; end;
  -- cancelling the second invoice releases its 4
  update public.invoices set status = 'void' where id = v_inv2;
  if (select (x->>'open')::numeric from jsonb_array_elements(better_supabase.get_document_lines(t, 'order', v_order::text)) x where x->>'sourceLineId' = v_l1::text) <> 4 then
    raise exception 'open not restored: %', better_supabase.get_document_lines(t, 'order', v_order::text);
  end if;
  -- links are append-only
  begin delete from better_supabase.document_links; raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
  -- close without side effects, then copy fails
  v := better_supabase.close_document(t, 'order', v_order::text, 'done');
  begin
    perform better_supabase.copy_document(t, 'order', v_order::text, 'invoice', null, '{}');
    raise exception 'should be closed';
  exception when sqlstate 'PT409' then null; end;
  v := better_supabase.reopen_document(t, 'order', v_order::text);
  -- default copy takes every open line
  r := better_supabase.copy_document(t, 'order', v_order::text, 'invoice', null, '{}');
  -- release then cancel works once all targets are void
  update public.invoices set status = 'void' where id = v_inv;
  update public.invoices set status = 'void' where id = (r->>'targetId')::uuid;
  update public.orders set status = 'cancelled' where id = v_order;
end $$;
`;

const MODULES = ["memberships", "permissions", "document-links"];

const LAYOUT = {
  modules: {
    "document-links": {
      on: {
        order: {
          table: "public.orders",
          lines: {
            table: "public.order_lines",
            parent: "order_id",
            quantity: "qty",
          },
          cancel: { column: "status", values: ["cancelled"] },
        },
        invoice: {
          table: "public.invoices",
          lines: {
            table: "public.invoice_lines",
            parent: "invoice_id",
            quantity: "qty",
          },
          cancel: { column: "status", values: ["void"] },
          build: "public.build_invoice",
        },
      },
    },
  },
};

describe("document-links module", () => {
  it(
    "links by line, refuses over-quantity and live cancels, and closes",
    { timeout: 180_000 },
    async () => {
      const files = renderBlocks(MODULES, LAYOUT);
      const schema = files.filter((file) => file.kind === "schema");

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [ROLES, HOST, ...schema.map((file) => file.contents)],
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
