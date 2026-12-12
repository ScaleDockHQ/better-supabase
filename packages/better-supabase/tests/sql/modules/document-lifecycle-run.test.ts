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
create table public.orders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  number text not null unique,
  status text not null default 'draft',
  total bigint not null default 0,
  note text
);
create table public.order_lines (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id),
  qty integer not null
);
`;

const SCENARIO = `
do $$
declare
  v jsonb; v2 jsonb; v_order uuid; v_new jsonb;
begin
  insert into public.orders (organization_id, number, total) values ('11111111-1111-4111-8111-111111111111', 'Q-0042', 100) returning id into v_order;
  insert into public.order_lines (order_id, qty) values (v_order, 3);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  v := better_supabase.submit_document('order', v_order::text);
  if (v->>'docstatus')::int <> 1 or v->>'name' <> 'Q-0042' then raise exception 'submit: %', v; end if;
  begin update public.orders set total = 5 where id = v_order; raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
  update public.orders set note = 'x' where id = v_order; -- note is not frozen
  begin insert into public.order_lines (order_id, qty) values (v_order, 1); raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
  begin delete from public.orders where id = v_order; raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
  v := better_supabase.cancel_document('order', v_order::text, 'wrong');
  if (v->>'docstatus')::int <> 2 then raise exception 'cancel: %', v; end if;
  v2 := better_supabase.amend_document('order', v_order::text);
  if v2->>'name' <> 'Q-0042-1' or (v2->>'amendedFrom') <> (v->>'id') then raise exception 'amend: %', v2; end if;
  if (select count(*) from public.order_lines where order_id = (v2->>'documentId')::uuid) <> 1 then raise exception 'children not copied'; end if;
  if (select number from public.orders where id = (v2->>'documentId')::uuid) <> 'Q-0042-1' then raise exception 'name col'; end if;
  begin perform better_supabase.amend_document('order', v_order::text); raise exception 'should fail'; exception when sqlstate 'PT409' then null; end;
  v_new := better_supabase.submit_document('order', v2->>'documentId');
  v_new := better_supabase.cancel_document('order', v2->>'documentId');
  v_new := better_supabase.amend_document('order', v2->>'documentId');
  if v_new->>'name' <> 'Q-0042-2' then raise exception 'second amend: %', v_new; end if;
end $$;
`;

const MODULES = ["memberships", "permissions", "document-lifecycle"];

const LAYOUT = {
  modules: {
    "document-lifecycle": {
      on: {
        order: {
          table: "public.orders",
          freeze: ["total"],
          name: "number",
          children: [{ table: "public.order_lines", key: "order_id" }],
        },
      },
    },
  },
};

describe("document-lifecycle module", () => {
  it(
    "submits, locks, cancels and amends a record",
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
