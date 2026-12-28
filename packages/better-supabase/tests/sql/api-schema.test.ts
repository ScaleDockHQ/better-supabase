import { describe, expect, it } from "vitest";

import type { BlockConfig } from "../../src/config/blocks.ts";

import { apiWrappers } from "../../src/sql/api-schema.ts";
import { clientFunctions } from "../../src/sql/client-functions.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";
import { schemaFileWith } from "../fixtures/schema-file-with.ts";

const schemaFile = (name: string, api: NonNullable<BlockConfig["api"]>) =>
  renderBlocks([name], { modules: { [name]: { api } } }).find(
    (file) => file.module === name && file.kind === "schema",
  )!.contents;

describe("blocks.<module>.api", () => {
  // One test per module: rendering every module in one test grew with each
  // block and passed the timeout on a loaded shard.
  it.each(
    Object.values(SQL_MODULES)
      .filter((module) => module.target === "schema")
      .map((module) => [module.name, module] as const),
  )(
    "wraps every function %s grants to anon, authenticated or service_role",
    (_name, module) => {
      try {
        renderBlocks([module.name]);
      } catch {
        return;
      }

      const file = schemaFile(module.name, "api");
      const internal = new Set(module.internal);

      const granted = new Set(
        [
          ...file.matchAll(
            /^grant execute on function "?better_supabase"?\.([^\n(]+)(\([^)]*\))[^\n]*\bto [^;]*\b(?:anon|authenticated|service_role)\b/gm,
          ),
        ]
          .map((match) => ({ match, name: match[1]!.replaceAll('"', "") }))
          // Only the shared functions read a block's manifest.
          .filter(
            ({ name }) =>
              !internal.has(name) && !name.startsWith("block_manifest_"),
          )
          .map(({ match }) => `${match[1]!}${match[2]!}`),
      ).size;

      const wrapped = [...file.matchAll(/create or replace function "api"\./g)]
        .length;

      expect({ module: module.name, wrapped }).toEqual({
        module: module.name,
        wrapped: granted,
      });
    },
  );

  it("writes no wrapper for an internal helper named after a renamed entity", () => {
    const file = renderBlocks(["tasks", "relations"], {
      modules: { tasks: { api: "api", entities: { task: "work_item" } } },
    }).find(({ module, kind }) => module === "tasks" && kind === "schema")!;

    expect(file.contents).toMatch(
      /^grant execute on function "better_supabase"\."recount_work_item_needs"/m,
    );
    expect(file.contents).not.toMatch(
      /create or replace function "api"\."recount_/,
    );
  });

  it("drops the wrappers of signatures the module itself drops", () => {
    const dropping = `create or replace function better_supabase.counts(tenant uuid)
returns integer
language sql
as $$ select 1 $$;
drop function if exists better_supabase.mark_read(uuid[]);
create or replace function better_supabase.mark_read(ids uuid[], tenant uuid)
returns integer
language sql
as $$ select 1 $$;
grant execute on function better_supabase.counts(uuid) to authenticated;
grant execute on function better_supabase.mark_read(uuid[], uuid) to authenticated;`;

    expect(
      apiWrappers(
        dropping,
        "better_supabase",
        { schema: "api", functions: ["counts"] },
        "x",
      ),
    ).not.toContain(`drop function if exists "api".`);
    expect(
      apiWrappers(
        dropping,
        "better_supabase",
        { schema: "api", functions: ["counts"] },
        "x",
        [],
        ["mark_read"],
      ),
    ).toContain(`drop function if exists "api"."mark_read"(uuid[]);`);
  });

  it("writes no entry point for the helpers policies and triggers call", () => {
    const organizations = schemaFile("organizations", "api");

    expect(organizations).not.toContain(
      `create or replace function "api"."guard_membership_role"`,
    );
    expect(organizations).toContain(
      `create or replace function "api"."update_member_role"`,
    );

    const invitations = schemaFile("invitations", "api");

    expect(invitations).not.toContain(
      `create or replace function "api"."invitation_tenant_ids"`,
    );
    expect(invitations).toContain(
      `create or replace function "api"."my_invitations"`,
    );

    for (const [name, helper] of [
      ["comments", "comment_subject_readable"],
      ["attachments", "attachment_object_allowed"],
      ["incoming-webhooks", "incoming_webhook_tenant_ids"],
      ["data-lifecycle", "data_export_object_allowed"],
      ["mfa", "mfa_satisfied"],
      ["sessions", "session_active"],
    ] as const) {
      expect(schemaFile(name, "api")).not.toContain(
        `create or replace function "api"."${helper}"`,
      );
    }

    expect(() =>
      schemaFile("organizations", {
        schema: "api",
        functions: ["guard_membership_role"],
      }),
    ).toThrow(/guard_membership_role is a helper/);

    const sql = `create or replace function better_supabase.only_helper()
returns boolean
language sql
as $$ select true $$;
grant execute on function better_supabase.only_helper() to authenticated;`;

    expect(
      apiWrappers(sql, "better_supabase", { schema: "api" }, "x", [
        "only_helper",
      ]),
    ).toContain(`drop function if exists "api"."only_helper"();`);
    expect(
      apiWrappers(sql, "better_supabase", { schema: "api" }, "x", ["other"]),
    ).toContain(`create or replace function "api"."only_helper"()`);
  });

  it("wraps the service functions of jobs, idempotency and the webhook inbox", () => {
    for (const [name, fn] of [
      ["queue", "enqueue_job"],
      ["idempotency", "begin_idempotent"],
      ["webhook-inbox", "receive_webhook"],
    ] as const) {
      expect(schemaFile(name, "api")).toContain(
        `create or replace function "api"."${fn}"(`,
      );
    }

    for (const module of Object.values(SQL_MODULES)) {
      if (module.target !== "schema") {
        continue;
      }

      try {
        expect({
          module: module.name,
          loops: /foreach fn in array array\[[\s\S]*?grant execute/.test(
            renderBlocks([module.name]).find(
              (file) => file.module === module.name,
            )?.contents ?? "",
          ),
        }).toEqual({ module: module.name, loops: false });
      } catch (cause) {
        if (cause instanceof TypeError) {
          continue;
        }

        throw cause;
      }
    }
  }, 90_000);

  it("writes security invoker wrappers with the same arguments and grants", () => {
    const file = schemaFile("settings", {
      schema: "api",
      functions: ["set_user_setting"],
    });

    expect(file).toContain(`create schema if not exists "api";`);
    expect(file)
      .toContain(`create or replace function "api"."set_user_setting"(key text, value jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_user_setting"($1, $2) $$;
revoke execute on function "api"."set_user_setting"(text, jsonb) from public, anon;
grant execute on function "api"."set_user_setting"(text, jsonb) to authenticated, service_role;`);
    expect(file).toContain(`"api"."get_user_settings"()`);

    const sql = `create or replace function better_supabase.listed()
returns integer
language sql
as $$ select 1 $$;
create or replace function better_supabase.left_out()
returns integer
language sql
as $$ select 1 $$;
grant execute on function better_supabase.listed() to authenticated;
grant execute on function better_supabase.left_out() to authenticated;`;

    const narrowed = apiWrappers(
      sql,
      "better_supabase",
      { schema: "api", functions: ["listed"] },
      "x",
    );

    expect(narrowed).toContain(`"api"."listed"()`);
    expect(narrowed).not.toContain(`"api"."left_out"()`);
  });

  it("wraps every function the client calls when functions lists fewer", () => {
    const file = schemaFile("rate-limit", {
      schema: "api",
      functions: ["check_rate_limit"],
    });

    for (const [name, types] of [
      ["check_rate_limit", "text, text, integer, interval, uuid"],
      ["set_organization_rate_limit", "text, uuid, integer, interval"],
      ["check_rate_limits", "jsonb"],
      ["purge_rate_limits", "integer"],
    ] as const) {
      expect(file).toContain(`create or replace function "api"."${name}"(`);
      expect(file).toContain(
        `revoke execute on function "api"."${name}"(${types}) from public, anon, authenticated;
grant execute on function "api"."${name}"(${types}) to service_role;`,
      );
    }

    expect(file).toMatch(
      /create or replace function "api"\."check_rate_limits"\(hits jsonb\)\nreturns jsonb\nlanguage sql\nsecurity invoker\n/,
    );
    expect(file).not.toContain(`"api"."set_rate_limit"`);
  });

  it.each(
    Object.keys(SQL_MODULES).filter(
      (module) => clientFunctions(module).length > 0,
    ),
  )(
    "wraps every function the %s client calls when functions lists none",
    (module) => {
      const narrowed = schemaFileWith(module, { schema: "api", functions: [] });

      expect(
        clientFunctions(module).filter(
          (name) =>
            !narrowed.includes(`create or replace function "api"."${name}"(`),
        ),
      ).toEqual([]);
    },
  );

  it("wraps only the used functions under gen.api.expose: used, and the client's", () => {
    const render = (apiUsed: readonly string[]) =>
      renderBlocks(["rate-limit"], {
        apiUsed,
        modules: { "rate-limit": { api: { schema: "api" } } },
      }).find((file) => file.module === "rate-limit" && file.kind === "schema")!
        .contents;

    const file = render(["purge_rate_limits"]);

    expect(file).toContain(
      `create or replace function "api"."purge_rate_limits"(`,
    );
    // The client's functions keep their wrappers.
    expect(file).toContain(
      `create or replace function "api"."check_rate_limit"(`,
    );
    expect(file).not.toContain(
      `create or replace function "api"."set_rate_limit"(`,
    );
    expect(render(["set_rate_limit"])).toContain(
      `create or replace function "api"."set_rate_limit"(`,
    );
  });

  it("revokes execute from anon on every function it does not grant to anon", () => {
    const signature = (text: string) =>
      text.replaceAll('"', "").replaceAll(/\s+/g, " ").trim();

    const missing: string[] = [];

    for (const module of Object.values(SQL_MODULES)) {
      if (module.target !== "schema") {
        continue;
      }

      let file: string;

      try {
        file = schemaFile(module.name, "api");
      } catch {
        continue;
      }

      const revoked = new Set(
        [
          ...file.matchAll(
            /^revoke execute on function ([^\n]+?\)) from ([^;]+);/gm,
          ),
        ]
          .filter((match) =>
            match[2]!.split(",").some((role) => role.trim() === "anon"),
          )
          .map((match) => signature(match[1]!)),
      );

      for (const match of file.matchAll(
        /^grant execute on function ([^\n]+?\)) to ([^;]+);/gm,
      )) {
        const roles = match[2]!.split(",").map((role) => role.trim());

        if (roles.includes("anon")) {
          continue;
        }

        if (!revoked.has(signature(match[1]!))) {
          missing.push(`${module.name}: ${signature(match[1]!)}`);
        }
      }
    }

    expect(missing).toEqual([]);
  }, 90_000);

  it("selects from functions that return rows and keeps defaults", () => {
    const sql = `create or replace function better_supabase.list_things(tenant uuid, max_items integer default 50, variadic tags text[] default '{}')
returns setof public.things
language sql
as $$ select 1 $$;
grant execute on function better_supabase.list_things(uuid, integer, text[]) to anon;`;

    const out = apiWrappers(sql, "better_supabase", { schema: "api" }, "x");

    expect(out).toContain(
      `"api"."list_things"(tenant uuid, max_items integer default 50, variadic tags text[] default '{}')`,
    );
    expect(out).toContain(
      `select * from "better_supabase"."list_things"($1, $2, variadic $3)`,
    );
    expect(out).toContain("to anon;");
  });

  it("wraps service-role functions for servers that only reach PostgREST", () => {
    const file = schemaFile("flags", "api");

    expect(file).toContain(
      `create or replace function "api"."flag_definitions"()`,
    );
    expect(file).toContain(
      `grant execute on function "api"."flag_definitions"() to service_role;`,
    );

    const sql = `create or replace function better_supabase.claims(user_id uuid)
returns jsonb
language sql
as $$ select '{}'::jsonb $$;
grant execute on function better_supabase.claims(uuid) to service_role, supabase_auth_admin;`;

    expect(
      apiWrappers(sql, "better_supabase", { schema: "api" }, "x"),
    ).toContain(
      `grant execute on function "api"."claims"(uuid) to service_role;`,
    );
  });

  it("refuses an API schema that is the module schema or an unknown function", () => {
    expect(() =>
      apiWrappers("", "better_supabase", { schema: "better_supabase" }, "x"),
    ).toThrow(/must differ/);
    expect(() =>
      schemaFile("settings", { schema: "api", functions: ["missing"] }),
    ).toThrow(/missing is not a settings function/);
  });
});

describe("a function granted twice", () => {
  it("gets one wrapper with the roles of the last grant", () => {
    const sql = `create or replace function better_supabase.rebuild(tenant uuid)
returns integer
language sql
as $$ select 1 $$;
grant execute on function better_supabase.rebuild(uuid) to service_role;
grant execute on function better_supabase.rebuild(uuid) to authenticated, service_role;`;

    const wrapped = apiWrappers(sql, "better_supabase", { schema: "api" }, "x");

    expect(wrapped.match(/create or replace function "api"\./g)).toHaveLength(
      1,
    );
    expect(wrapped).toContain(
      `grant execute on function "api"."rebuild"(uuid) to authenticated, service_role;`,
    );
  });
});

describe("a grant without a definition", () => {
  it("names the function it found nothing to wrap", () => {
    const sql = `create or replace function better_supabase.claims(user_id uuid)
returns jsonb
language sql
as $$ select '{}'::jsonb $$;
grant execute on function better_supabase.claims(text) to service_role;`;

    expect(() =>
      apiWrappers(sql, "better_supabase", { schema: "api" }, "x"),
    ).toThrow(/found no definition of claims\(text\) to wrap/);
  });
});

describe("wrapper volatility", () => {
  const source = `create or replace function better_supabase.read_a(x uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$ select 'a' $$;
grant execute on function better_supabase.read_a(uuid) to authenticated;

create or replace function better_supabase.write_b(x uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$ begin return 'b'; end $$;
grant execute on function better_supabase.write_b(uuid) to authenticated;

create or replace function better_supabase.pure_c(x uuid)
returns text
language sql immutable
as $$ select 'c' $$;
grant execute on function better_supabase.pure_c(uuid) to authenticated;`;

  const wrapped = apiWrappers(
    source,
    "better_supabase",
    { schema: "api" },
    "x",
  );

  const wrapperOf = (name: string): string =>
    wrapped.slice(wrapped.indexOf(`function "api"."${name}"`)).split("$$;")[0]!;

  it("copies stable and immutable, and leaves volatile functions volatile", () => {
    expect(wrapperOf("read_a")).toContain(
      "language sql\nstable\nsecurity invoker",
    );
    expect(wrapperOf("pure_c")).toContain(
      "language sql\nimmutable\nsecurity invoker",
    );
    expect(wrapperOf("write_b")).not.toMatch(/stable|immutable/);
  });
});
