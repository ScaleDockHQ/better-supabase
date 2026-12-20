import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { resolveBlocks } from "../../../src/sql/registry.ts";
import { ownTablesOf } from "../../fixtures/own-tables.ts";
import { moduleBody, renderBlocks } from "../app-columns.ts";

const LARGE_APP: AnyBlocksConfig = {
  profiles: {
    tables: { profiles: "public.profiles" },
    columns: {
      profiles: {
        key: "user_id",
        fullName: null,
        avatar: "avatar_path",
        activeTenant: "active_organization_id",
        onboarding: null,
      },
    },
    hooks: {
      schema: "public",
      functions: { after_profile_sync: "create_contact_profile" },
    },
    options: {
      syncTrigger: false,
      usernameMaxLength: 30,
      metadata: { first_name: "first_name", last_name: "last_name" },
    },
  },
};

const body = (modules: AnyBlocksConfig) => moduleBody("profiles", { modules })!;

const overApp = (modules: AnyBlocksConfig) =>
  moduleBody("profiles", { modules, ownTables: ownTablesOf(modules) })!;

describe("profiles module", () => {
  it("keeps a locale column users may update, on a managed table only", () => {
    const sql = body({});

    expect(sql).toContain('  "locale" text,');
    expect(sql).toContain('"locale" text');
    expect(sql).toContain(
      `"locale" = case when update_my_profile.attrs ? 'locale' then update_my_profile.attrs ->> 'locale' else p."locale" end`,
    );

    const appTable = overApp({
      profiles: {
        tables: { profiles: "public.profiles" },
        options: { columnGrants: true },
      },
    });

    expect(appTable).not.toContain("attrs ? 'locale'");
    expect(
      overApp({
        profiles: {
          tables: { profiles: "public.profiles" },
          columns: { profiles: { locale: "language" } },
          options: { columnGrants: true },
        },
      }),
    ).toMatch(/grant update \([^)]*"language"/);
  });

  it("casts the locale into the app's column type, so it can be an enum", () => {
    const sql = overApp({
      profiles: {
        tables: { profiles: "public.profiles" },
        columns: { profiles: { locale: "locale" } },
        options: { metadata: { locale: "locale" } },
      },
    });

    expect(sql).toContain(
      `"locale" = case when update_my_profile.attrs ? 'locale' then better_supabase.as_column_type(update_my_profile.attrs ->> 'locale', (null::"public"."profiles")."locale") else p."locale" end`,
    );
    expect(sql).toContain(
      `better_supabase.try_column_type(nullif(btrim(coalesce(meta ->> 'locale')), ''), (null::"public"."profiles")."locale")`,
    );
    expect(sql).not.toContain(
      "create or replace function better_supabase.as_column_type(",
    );
    expect(body({})).not.toContain("_column_type(");
  });

  it("keeps an avatar_path column that auth metadata never writes", () => {
    const sql = body({});

    expect(sql).toContain('  "avatar_path" text,');
    expect(sql).toContain('"avatar_path" text');
    expect(sql).not.toMatch(/insert into[^;]*"avatar_path"/);
    expect(sql).toContain(
      `"avatar_path" = case when update_my_profile.attrs ? 'avatar_path' then update_my_profile.attrs ->> 'avatar_path' else p."avatar_path" end`,
    );
    expect(() =>
      body({ profiles: { options: { metadata: { picture: "avatar_path" } } } }),
    ).toThrow(/avatar_path holds a Storage object path/);
    expect(
      body({ profiles: { options: { metadata: { picture: "avatar_url" } } } }),
    ).toContain("meta ->> 'picture'");

    const appTable = overApp({
      profiles: {
        tables: { profiles: "public.profiles" },
        options: { columnGrants: true },
      },
    });

    expect(appTable).not.toContain("attrs ? 'avatar_path'");
    expect(appTable).not.toMatch(/grant update \([^)]*"avatar_path"/);
    expect(
      overApp({
        profiles: {
          tables: { profiles: "public.profiles" },
          columns: { profiles: { avatarPath: "avatar_object" } },
          options: { columnGrants: true },
        },
      }),
    ).toMatch(/grant update \([^)]*"avatar_object"/);
    expect(
      overApp({
        profiles: {
          tables: { profiles: "public.profiles" },
          columns: { profiles: { avatarPath: "avatar_object" } },
        },
      }),
    ).toContain(
      `"avatar_object" = case when update_my_profile.attrs ? 'avatar_object'`,
    );
    expect(
      body({ profiles: { columns: { profiles: { avatarPath: null } } } }),
    ).not.toContain("avatar_path");
  });

  it("adds the active organization and team columns only next to their modules", () => {
    const alone = body({});

    for (const name of ["active_organization_id", "active_team_id"]) {
      expect(alone).not.toContain(name);
    }

    const tenant = renderBlocks(["profiles", "memberships", "teams"], {
      modules: { profiles: {}, memberships: {}, teams: {} },
    })
      .filter((file) => file.module === "profiles")
      .map((file) => file.contents)
      .join("\n");

    expect(tenant).toContain('"active_organization_id" uuid');
    expect(tenant).toContain('"active_team_id" uuid');
    expect(tenant).toContain(
      'new."active_organization_id" is distinct from old."active_organization_id"',
    );
  });

  it("owns its table with grants, a guard and the auth triggers", () => {
    const sql = body({});

    expect(sql).toContain('create table "better_supabase"."profiles" (');
    expect(sql).toContain(
      'grant update ("full_name", "first_name", "last_name", "avatar_url", "avatar_path", "locale", "username", "onboarding", "updated_at") on "better_supabase"."profiles" to authenticated;',
    );
    expect(sql).toContain("hint = 'PROFILE_COLUMN_READONLY'");
    expect(sql).toContain(
      'create trigger "bsb_profile_sync" after insert on auth.users',
    );
    expect(sql).toContain(
      'create trigger "bsb_profile_email" after update of email on auth.users',
    );
    expect(sql).toContain("meta ->> 'full_name', meta ->> 'name'");
    expect(sql).toContain('"better_supabase"."allocate_username"(');
    expect(sql).toContain("add constraint bsb_profiles_username_check check (");
    // `between` inside the `and` chain nests differently once stored, so a
    // pg-delta sync would drop and re-add the check on every run.
    expect(sql).toContain(
      'length("username") >= 3\n    and length("username") <= 32',
    );
    expect(sql).not.toMatch(/length\("username"\) between/);
    expect(sql).toContain("lower(\"username\") <> all (array['admin'");
    expect(sql).toContain("while candidate = any(array['admin'");
    expect(sql).toMatch(
      /if created then\s+declare\s+v_hook regprocedure := to_regprocedure\('"public"\."after_profile_sync"\(uuid\)'\)/,
    );
    expect(sql).toContain(
      "exception when others then\n    raise warning 'No profile for user %",
    );
    expect(sql).toContain('"id" = (select auth.uid())');
    // jsonb `onboarding` must stay jsonb; `->>` makes plpgsql reject the CASE.
    expect(sql).toContain("attrs -> 'onboarding'");
    expect(sql).not.toContain("attrs ->> 'onboarding'");
  });

  it("runs over the large app's profiles without touching its table or grants", () => {
    const sql = renderBlocks(["profiles"], {
      modules: LARGE_APP,
      ownTables: ownTablesOf(LARGE_APP),
    }).find((file) => file.module === "profiles")!.contents;

    expect(sql).not.toContain('create table if not exists "public"."profiles"');
    expect(sql).not.toContain("revoke update");
    expect(sql).toContain(
      'insert into "public"."profiles" ("user_id", "first_name", "last_name", "email", "username")',
    );
    expect(sql).toContain(
      `left(regexp_replace(lower(coalesce(base, '')), '[^a-z0-9_]+', '', 'g'), 26)`,
    );
    expect(sql).toContain(
      `to_regprocedure('"public"."create_contact_profile"(uuid)')`,
    );
    expect(sql).toContain('new."active_organization_id" is distinct from');
    expect(sql).not.toContain("onboarding");
  });

  it("adds extra columns and a members read policy", () => {
    const sql = renderBlocks(["memberships", "profiles"], {
      modules: {
        profiles: {
          options: {
            extraColumns: { locale: "text not null default 'en'" },
            readPolicy: "members",
          },
        },
      },
    }).findLast(
      (file) => file.kind === "schema" && file.module === "profiles",
    )!.contents;

    expect(sql).toContain(
      `alter table "better_supabase"."profiles" add column "locale" text not null default 'en';`,
    );
    expect(sql).toContain('"locale", "updated_at") on');
    expect(sql).toContain(
      '"id" = any(array(select "better_supabase"."profile_peer_ids"()))',
    );
    expect(sql).toContain(
      'revoke select on "better_supabase"."profiles" from authenticated;',
    );

    const grant =
      /grant select \(([^)]*)\) on "better_supabase"\."profiles"/.exec(
        sql,
      )?.[1];

    expect(grant).toContain('"username"');
    expect(grant).toContain('"locale"');
    expect(grant).not.toContain('"email"');
    expect(sql).toContain('"better_supabase"."my_profile"()');
    expect(sql).not.toMatch(
      /create or replace function "better_supabase"\."my_profile"\(\)\s+returns setof/,
    );
    expect(sql).not.toMatch(
      /drop function if exists "better_supabase"\."my_profile"\(\);\s+create or replace function "better_supabase"\."my_profile"\(\)\s+returns jsonb/,
    );
  });

  it("lets update_my_profile write the extra columns users may update", () => {
    const sql = body({
      profiles: {
        options: {
          extraColumns: { locale: "text", seats: "integer not null default 1" },
          updatable: ["full_name", "locale"],
        },
      },
    });

    expect(sql).toContain(
      `"locale" = case when update_my_profile.attrs ? 'locale' then (jsonb_populate_record(null::"better_supabase"."profiles", update_my_profile.attrs))."locale" else p."locale" end`,
    );
    expect(sql).not.toContain(`"seats" = case when`);
    expect(
      body({ profiles: { options: { extraColumns: { seats: "integer" } } } }),
    ).toContain(`"seats" = case when update_my_profile.attrs ? 'seats'`);
  });

  it("calls before_profile_update and after_profile_update around updates", () => {
    const sql = body({});

    expect(sql).toContain(
      `to_regprocedure('"public"."before_profile_update"(jsonb, uuid)')`,
    );
    expect(sql).toContain(
      `to_regprocedure('"public"."after_profile_update"(uuid)')`,
    );
    expect(sql.indexOf("before_profile_update")).toBeLessThan(
      sql.indexOf("get diagnostics updated"),
    );
  });

  it("honours updatable, serviceColumns and turning features off", () => {
    const sql = body({
      profiles: {
        columns: { profiles: { email: null } },
        options: {
          updatable: ["full_name"],
          serviceColumns: [],
          username: false,
          splitName: false,
        },
      },
    });

    expect(sql).toContain(
      'grant update ("full_name", "updated_at") on "better_supabase"."profiles" to authenticated;',
    );
    expect(sql).not.toContain('drop trigger if exists "bsb_profile_guard"');
    expect(sql).not.toContain('allocate_username"(coalesce');
    expect(sql).not.toContain("split_part(nullif");
  });

  it("writes nothing in custom mode", () => {
    expect(
      moduleBody("profiles", { modules: { profiles: { mode: "custom" } } }),
    ).toBeUndefined();
  });

  it("rejects bad options", () => {
    expect(() =>
      body({ profiles: { options: { readPolicy: "everyone" } } }),
    ).toThrow(/readPolicy/);
    expect(() =>
      body({ profiles: { options: { readPolicy: "members" } } }),
    ).toThrow(/needs the tenant module/);
    expect(() =>
      body({ profiles: { options: { metadata: { name: "Bad Column" } } } }),
    ).toThrow(/not a valid column name/);
    expect(() =>
      body({ profiles: { options: { metadata: { name: 1 } } } }),
    ).toThrow(/must be a column name/);
    expect(() => body({ profiles: { options: { metadata: [] } } })).toThrow(
      /must be an object/,
    );
  });

  it("joins metadata names into a username and adds a platform read policy", () => {
    const sql = renderBlocks(["profiles"], {
      modules: {
        profiles: {
          options: {
            usernameFrom: [
              { names: ["first_name", "last_name"], separator: "." },
              "user_name",
            ],
            readPolicy: { platform: "platform.user.read" },
          },
        },
      },
    }).find(
      (file) => file.module === "profiles" && file.kind === "schema",
    )!.contents;

    expect(sql).toContain(
      "case when nullif(btrim(coalesce(meta ->> 'first_name')), '') is not null and nullif(btrim(coalesce(meta ->> 'last_name')), '') is not null then concat_ws('.',",
    );
    expect(sql).toContain("better_supabase.is_platform('platform.user.read')");
    expect(sql).toContain("create policy bsb_profiles_platform_read");
    expect(
      resolveBlocks(["profiles"], {
        modules: { profiles: { options: { readPolicy: { platform: "x" } } } },
      }).map((module) => module.name),
    ).toContain("permissions");
    expect(
      body({ profiles: { options: { usernameFrom: [{ names: ["nick"] }] } } }),
    ).toContain("concat_ws('_', nullif(btrim(coalesce(meta ->> 'nick')), ''))");
    expect(() =>
      body({ profiles: { options: { readPolicy: { members: "yes" } } } }),
    ).toThrow(/readPolicy must be/);
    expect(() =>
      body({ profiles: { options: { usernameFrom: "user_name" } } }),
    ).toThrow(/must be a list/);
    expect(() =>
      body({ profiles: { options: { usernameFrom: [{ names: [] }] } } }),
    ).toThrow(/entries are metadata keys/);
    expect(() =>
      body({
        profiles: {
          options: { usernameFrom: [{ names: ["a"], separator: "; drop" }] },
        },
      }),
    ).toThrow(/separator/);
  });

  it("joins profile columns into a username and keeps its separators", () => {
    const sql = body({
      profiles: {
        options: {
          usernameFrom: [
            { columns: ["first_name", "last_name"], separator: "." },
            "user_name",
          ],
        },
      },
    });

    expect(sql).toContain(
      "then concat_ws('.', nullif(btrim((coalesce(nullif(btrim(coalesce(meta ->> 'first_name', meta ->> 'given_name')), ''),",
    );
    expect(sql).toContain(
      "regexp_replace(lower(coalesce(base, '')), '[^a-z0-9_.]+', '', 'g')",
    );
    expect(sql).toContain(`"username" ~* '^[a-z][a-z0-9_.]*$'`);
    expect(
      body({
        profiles: {
          options: { usernameFrom: [{ names: ["a", "b"], separator: "-" }] },
        },
      }),
    ).toContain("'[^a-z0-9_-]+'");
    expect(body({})).toContain("'[^a-z0-9_]+'");
    expect(() =>
      body({
        profiles: { options: { usernameFrom: [{ columns: ["username"] }] } },
      }),
    ).toThrow(/is not a profile column sync_profile fills/);
  });

  it("leaves updated_at to the app's table's own trigger", () => {
    const appTable = overApp({
      profiles: {
        ...LARGE_APP["profiles"],
        options: {
          ...LARGE_APP["profiles"]!.options,
          serviceColumns: ["email", "updated_at"],
        },
      },
    });

    const guard = appTable.slice(appTable.indexOf("guard_profile"));

    expect(guard).toContain('new."email" is distinct from old."email"');
    expect(guard).not.toContain('new."updated_at" is distinct from');
    expect(guard).not.toContain(":= now()");
    expect(body({})).toContain('new."updated_at" := now();');
  });

  it("needs no other module", () => {
    expect(resolveBlocks(["profiles"]).map((module) => module.name)).toEqual([
      "profiles",
    ]);
  });
});

describe("profile guard values", () => {
  const guardOf = (modules: AnyBlocksConfig): string => {
    const sql = renderBlocks(["profiles"], {
      modules,
      ownTables: ownTablesOf(modules),
    })
      .filter((file) => file.module === "profiles")
      .map((file) => file.contents)
      .join("\n");

    const start = sql.indexOf(`"guard_profile"()`);

    return sql.slice(start, sql.indexOf("$$;", start));
  };

  it("refuses a reserved username on the app's table, which has no check of the block's", () => {
    const guard = guardOf({
      profiles: { tables: { profiles: "public.profiles" } },
    });

    expect(guard).toContain(`lower(new."username") = any (array['admin'`);
    expect(guard).toContain("PROFILE_USERNAME_RESERVED");
  });

  it("leaves reserved usernames to the check constraint on the block's table", () => {
    expect(guardOf({})).not.toContain("PROFILE_USERNAME_RESERVED");
  });

  it("refuses an avatar path that is a URL or leaves its folder", () => {
    const guard = guardOf({});

    expect(guard).toContain(
      `new."avatar_path" ~ '^[a-zA-Z][a-zA-Z0-9+.-]*:' or new."avatar_path" ~ '^[/\\\\]' or new."avatar_path" ~ '(^|[/\\\\])\\.\\.([/\\\\]|$)'`,
    );
    expect(guard).toContain("PROFILE_AVATAR_PATH_INVALID");
  });
});
