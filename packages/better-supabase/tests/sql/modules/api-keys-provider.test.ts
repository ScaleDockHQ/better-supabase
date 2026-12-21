import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const user = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";

const files = renderBlocks(["api-keys"], {
  modules: { permissions: { model: "provider" } },
  accessProvider: {
    name: "test",
    scope: "organization",
    idType: "uuid",
    functions: {
      idsWith: "authz.ids_with({permission})",
      idsReaching: "authz.reaching({permission})",
      isPlatform: "false",
    },
  },
});

// The provider returns text, including ids which must not be coerced to uuid.
const provider = `
do $$ begin
  if not exists (select from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema authz;
create table authz.grants (tenant text, permission text, source text);
create function authz.ids_with(p text) returns setof text language plpgsql stable as $$
begin
  if p <> 'api_keys.own' then
    perform set_config('test.lookups', (current_setting('test.lookups')::int + 1)::text, true);
  end if;
  return query select tenant from authz.grants where permission = p and source in ('direct', 'inherited')
    except select tenant from authz.grants where permission = p and source = 'denied';
end $$;
create function authz.reaching(p text) returns setof text language sql stable as $$
  select tenant from authz.grants where permission = p and source = 'share'
    except select tenant from authz.grants where permission = p and source = 'denied'
$$;`;

const layout = {
  migrations: [
    provider,
    ...files.filter((f) => f.kind === "schema").map((f) => f.contents),
  ],
  seed: [
    ...files.filter((f) => f.kind === "data").map((f) => f.contents),
    `insert into auth.users (id) values ('${user}');
    insert into better_supabase.memberships (organization_id, user_id)
      select md5(i::text)::uuid, '${user}' from generate_series(1, 11) i;
    insert into authz.grants
      select organization_id::text, 'api_keys.own', 'direct' from better_supabase.memberships;
    alter function better_supabase.can_reach(text, uuid, text) set schema authz;
    create function better_supabase.can_reach(scope text, scope_id uuid, permission text)
    returns boolean language plpgsql stable as $$
    begin
      perform set_config('test.fallbacks', (current_setting('test.fallbacks')::int + 1)::text, true);
      return authz.can_reach(scope, scope_id, permission);
    end $$;`,
  ],
};

const db = liteLayouts([layout]);

const session = `
select set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '${user}', true);
select set_config('test.lookups', '0', true);
select set_config('test.fallbacks', '0', true);`;

const create = (scopes: string, tenant = "null") =>
  `select better_supabase.create_api_key('Personal', '0123456789abcdef', repeat('a', 64),
    ${tenant}, true, ${scopes})`;

const shared = `insert into authz.grants
  select organization_id::text, 'notes.read', 'inherited' from better_supabase.memberships;`;

describe("provider personal key scope checks", () => {
  it("looks up each direct set once and checks only missing memberships for shares", async () => {
    await db.run(
      layout,
      `${session}
      insert into authz.grants
        select organization_id::text, 'notes.' || i,
          case when i <= 150 and organization_id = md5('1')::uuid then 'share' else 'direct' end
        from better_supabase.memberships cross join generate_series(1, 242) i;
      create index on authz.grants(permission);
      ${create("array(select 'notes.' || i from generate_series(1, 242) i)")};
      do $$ begin
        if current_setting('test.fallbacks')::int <> 150 or current_setting('test.lookups')::int <> 242 + 150 then
          raise exception 'Expected 150 fallbacks and 392 lookups, got % and %',
            current_setting('test.fallbacks'), current_setting('test.lookups');
        end if;
      end $$;`,
    );
  });

  it.each([
    "delete from authz.grants where permission = 'notes.read' and tenant = md5('1')::uuid::text",
    "insert into authz.grants values (md5('1')::uuid::text, 'notes.read', 'denied')",
    "update authz.grants set tenant = upper(tenant) where permission = 'notes.read'",
    "update authz.grants set tenant = 'invalid' where permission = 'notes.read'",
    "update authz.grants set tenant = null where permission = 'notes.read'",
    "delete from better_supabase.memberships",
  ])("refuses a missing grant after %s", async (change) => {
    await expect(
      db.run(
        layout,
        `${session}${shared}${change}; ${create("'{notes.read}'")}`,
      ),
    ).rejects.toThrow(
      "A key may only carry scopes its creator holds in its tenant",
    );
  });

  it("does not substitute a grant outside the current memberships", async () => {
    await expect(
      db.run(
        layout,
        `${session}${shared}
        update authz.grants set tenant = md5('12')::uuid::text
          where permission = 'notes.read' and tenant = md5('1')::uuid::text;
        ${create("'{notes.read}'")}`,
      ),
    ).rejects.toThrow(
      "A key may only carry scopes its creator holds in its tenant",
    );
  });

  it("honors a permission cap even for an interactive session", async () => {
    await expect(
      db.run(
        layout,
        `${session}${shared}
        select set_config('request.jwt.claims',
          '{"sub":"${user}","role":"authenticated","bsb_permission_cap":["api_keys.own"]}', true);
        ${create("'{notes.read}'")}`,
      ),
    ).rejects.toThrow(
      "A key may only carry scopes its creator holds in its tenant",
    );
  });

  it("uses scalar checks for an authorized delegated caller", async () => {
    await db.run(
      layout,
      `${session}${shared}
      select set_config('request.jwt.claims',
        '{"sub":"${user}","role":"authenticated","api_key":{"scopes":["api_keys.own","notes.read"]}}', true);
      ${create("'{notes.read}'")};
      do $$ begin
        if current_setting('test.fallbacks') <> '11' or current_setting('test.lookups') <> '11' then
          raise exception 'Expected eleven scalar checks';
        end if;
      end $$;`,
    );
  });

  it("checks revocation on rotation even after a successful creation", async () => {
    await expect(
      db.run(
        layout,
        `${session}${shared}${create("'{notes.read}'")};
        delete from authz.grants where permission = 'notes.read';
        select better_supabase.rotate_api_key(id, '0123456789abcdee', repeat('b', 64))
          from better_supabase.api_keys;`,
      ),
    ).rejects.toThrow(
      "A key may only carry scopes its creator holds in its tenant",
    );
  });

  it("keeps the token cap ahead of direct and row grants", async () => {
    await expect(
      db.run(
        layout,
        `${session}${shared}
        select set_config('request.jwt.claims',
          '{"sub":"${user}","role":"authenticated","api_key":{"scopes":["api_keys.own"]}}', true);
        ${create("'{notes.read}'")}`,
      ),
    ).rejects.toThrow("A token may only give a key the scopes it holds itself");
  });

  it("checks a tenant-bound key only in the requested tenant", async () => {
    await db.run(
      layout,
      `${session}
      insert into authz.grants values (md5('1')::uuid::text, 'notes.read', 'direct');
      ${create("'{notes.read}'", "md5('1')::uuid")};
      do $$ begin
        if current_setting('test.fallbacks') <> '1' or current_setting('test.lookups') <> '1' then
          raise exception 'Expected one scalar check';
        end if;
      end $$;`,
    );
  });
});
