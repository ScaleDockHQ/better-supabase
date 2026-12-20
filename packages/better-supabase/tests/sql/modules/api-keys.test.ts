import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/render.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";

const render = (
  options: Record<string, unknown>,
  permissionCatalog?: readonly string[],
) =>
  moduleBody("api-keys", {
    modules: { "api-keys": { options } },
    ...(permissionCatalog ? { permissionCatalog } : {}),
  })!;

describe("api-keys module", () => {
  it.each([
    "list_api_keys",
    "page_api_keys",
    "revoke_api_key",
    "rotate_api_key",
  ])(
    "lets a delegated token reach its user's own keys in %s only with api_keys.own",
    (name) => {
      const sql = render({});
      const start = sql.indexOf(`function "better_supabase"."${name}"(`);

      const body = sql.slice(
        start,
        sql.indexOf("$$;", sql.indexOf("$$", start) + 2),
      );

      expect(body).toContain(
        "\"user_id\" = auth.uid() and better_supabase.cap_allows('api_keys.own'))",
      );
      expect(body).not.toMatch(/"user_id" = auth\.uid\(\)\)/);
    },
  );

  it("limits scopes to the provider's permissions", () => {
    const sql = render({ scopes: "catalog" }, [
      "invoice.read",
      "apiKey.manage",
    ]);

    expect(sql).toContain(`'{invoice.read,apiKey.manage}'::text[]`);
    expect(() => render({ scopes: "catalog" })).toThrow(
      /no authorization.permissions to read/,
    );
    expect(render({ scopes: ["deal.read", "deals:write"] })).toContain(
      `'{deal.read,deals:write}'::text[]`,
    );
    expect(() => render({ scopes: ["bad scope"] })).toThrow(/is not a scope/);
  });

  it("refuses interactive-only keys as scopes", () => {
    const sql = moduleBody("api-keys", {
      modules: {
        "api-keys": {},
        permissions: { interactiveOnly: ["billing.manage"] },
      },
    })!;

    expect(sql).toContain(
      "where s = any ('{billing.manage}'::text[])) then\n    raise exception 'Only a signed-in user may use this permission",
    );
    expect(render({})).not.toContain("Only a signed-in user");
  });

  it("keeps keys a token creates or rotates within the token's own scopes", () => {
    const sql = render({});

    expect(
      sql.split("A token may only give a key the scopes it holds itself"),
    ).toHaveLength(3);
    expect(sql).toContain("better_supabase.scope_permissions(t.scope)");
    expect(sql).toContain("?| array['*', s]");
  });

  it("refuses a scope the creator does not hold, on create and on rotate", () => {
    const sql = render({});

    expect(sql.split("API_KEY_SCOPE_NOT_HELD")).toHaveLength(3);
    // The key's tenant, or every tenant for a personal key without one.
    expect(sql).toContain(
      "select tenant where tenant is not null\n          union all\n          select m.id from better_supabase.member_organization_ids() as m(id) where tenant is null",
    );
    expect(sql).toContain(
      `select old."tenant_id" where old."tenant_id" is not null`,
    );
    expect(sql).toContain(
      "else coalesce(better_supabase.can_reach('tenant', t.id, s), false)",
    );
    // * and prefix.* need every catalog key they stand for.
    expect(sql).toContain(
      `select p."key"::text as scope_key from "better_supabase"."permissions" p`,
    );
    expect(
      moduleBody("api-keys", {
        modules: { "api-keys": {}, permissions: { model: "catalog" } },
      }),
    ).toContain(`r."scope" is distinct from 'platform'`);
    expect(sql).toContain(
      "select coalesce(bool_and(coalesce(better_supabase.can_reach('tenant', t.id, k.scope_key), false)), false)",
    );
  });

  it("expands a pattern scope from the provider's catalog, or refuses it", () => {
    const listed = moduleBody("api-keys", {
      modules: {
        "api-keys": { options: { scopes: "catalog" } },
        permissions: { model: "provider" },
      },
      accessProvider: moduleProvider,
      permissionCatalog: ["invoice.read", "invoice.write"],
    })!;

    expect(listed).toContain(
      "unnest('{invoice.read,invoice.write}'::text[]) c(scope_key)",
    );

    const unlisted = moduleBody("api-keys", {
      modules: { permissions: { model: "provider" } },
      accessProvider: moduleProvider,
    })!;

    expect(unlisted).toContain("(s <> '*' and right(s, 2) <> '.*' and");
  });

  it("adds the kind column, checks it against the kinds option and takes it on create", () => {
    const sql = render({ kinds: ["client", "admin", "export", "feed"] });

    expect(sql).toContain(
      `alter table "better_supabase"."api_keys" add column "kind" text;`,
    );
    expect(sql).toContain(
      `"kind" is null or "kind" = any ('{client,admin,export,feed}'::text[])`,
    );
    expect(sql).toContain("kind text default null");
    expect(sql).not.toMatch(
      /drop function if exists "better_supabase"\."create_api_key"\(text, text, text, uuid, boolean, text\[\], timestamptz, integer, text\);/,
    );
    expect(sql).toContain(`'kind', k."kind"`);
    expect(() => render({ kinds: ["Bad Kind"] })).toThrow(/is not a kind/);
  });

  it("refuses the * scope under the provider model", () => {
    const sql = moduleBody("api-keys", {
      modules: { permissions: { model: "provider" } },
      accessProvider: moduleProvider,
    })!;

    expect(sql).toContain("API_KEY_SCOPE_WILDCARD");
    expect(render({})).not.toContain("API_KEY_SCOPE_WILDCARD");
  });

  it("returns each key's state and successor by the database clock", () => {
    const sql = render({});

    expect(sql).toContain(
      `when k."revoked_at" is not null and k."revoked_at" <= now() then 'revoked'`,
    );
    expect(sql).toContain(
      `when k."expires_at" is not null and k."expires_at" <= now() then 'expired'`,
    );
    expect(sql).toContain(`when k."revoked_at" is not null then 'grace'`);
    expect(sql).toContain(
      `'successor_id', (select s."id" from "better_supabase"."api_keys" s where s."rotated_from" = k."id" order by s."created_at" desc limit 1)`,
    );

    const verify = sql.slice(sql.indexOf('verify_api_key"(public_id text'));

    expect(verify.slice(0, verify.indexOf("$$;"))).not.toContain(
      "successor_id",
    );
  });

  it("needs the own permission in every tenant for a personal key without a tenant", () => {
    const sql = moduleBody("api-keys", {
      modules: { "api-keys": { permissions: { own: "apiKey.own" } } },
    })!;

    const create = sql.slice(sql.indexOf('create_api_key"('));

    expect(create.slice(0, create.indexOf("$$;"))).toContain(
      `if personal and tenant is null and exists (
      select 1 from better_supabase.member_organization_ids() as m(id)
      where m.id not in (select better_supabase.tenant_ids_with('apiKey.own'))
    ) then`,
    );
  });

  it("refuses a personal key whose user is banned or deleted", () => {
    const sql = render({});
    const verify = sql.slice(sql.indexOf('verify_api_key"(public_id text'));

    expect(verify.slice(0, verify.indexOf("$$;"))).toContain(
      `where u.id = found."user_id" and (u.banned_until > now() or u.deleted_at is not null)`,
    );
  });

  it("defaults the token prefix from options.prefix", () => {
    expect(render({})).toContain("prefix text default 'bs'");
    expect(render({ prefix: "pdk" })).toContain("prefix text default 'pdk'");
    expect(() => render({ prefix: "Bad" })).toThrow(/lowercase/);
  });
});
