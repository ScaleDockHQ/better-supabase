import { describe, expect, it } from "vitest";

import type { BlockConfig } from "../../../src/config/blocks.ts";

import { resolveBlocks } from "../../../src/sql/registry.ts";
import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";
import { ownTablesOf } from "../../fixtures/own-tables.ts";

const support = (config: BlockConfig = {}) =>
  moduleBody("impersonation", { modules: { impersonation: config } })!;

const overApp = (
  config: BlockConfig,
  ownTables: Record<string, string> = ownTablesOf({ impersonation: config }),
) =>
  renderBlocks(["impersonation"], {
    modules: { impersonation: config },
    ownTables,
  })
    .filter((file) => file.module === "impersonation")
    .map((file) => file.contents)
    .join("\n");

describe("impersonation module", () => {
  it("owns its table and gates starts with is_platform", () => {
    const sql = support({
      permissions: { start: "system.users.manage", read: "system.audit.read" },
    });

    expect(sql).toContain(
      'create table "better_supabase"."support_sessions" (',
    );
    expect(sql).toContain(`"is_platform"('system.users.manage')`);
    expect(sql).toContain(`"is_platform"('system.audit.read')`);
    expect(sql).toContain("hint = 'IMPERSONATION_REASON_REQUIRED'");
    expect(sql).toContain("ttl_limit := '4 hours'::interval");
    expect(sql).toContain("ttl > ttl_limit");
    expect(sql).toContain("return claims;");
    expect(sql).toContain("'session_kind', session_kind");
    expect(sql).toContain("platform_support_authorizer");
    expect(sql).toContain("IMPERSONATION_AUTHORIZER_MISSING");
    expect(sql).toContain(
      "event_type => 'support_session.started',\n    category => 'security',",
    );
    expect(sql).toContain(
      'revoke execute on function "better_supabase"."support_target_claims"(uuid, uuid) from public, anon, authenticated;',
    );
  });

  it("allows platform targets and writes when the options say so", () => {
    const sql = support({
      options: { allowPlatformTargets: true, allowWrites: true },
    });

    expect(sql).not.toContain("IMPERSONATION_TARGET_PLATFORM");
    expect(sql).not.toContain("not coalesce(read_only, true)");
  });

  it("rejects an authorize entry and a deny list that are not lists", () => {
    expect(() => support({ options: { authorize: "nope" } })).toThrow(
      /authorize must be a list of schema.function names/,
    );
    expect(() =>
      support({
        options: { kinds: { support: { deny: { permissions: "nope" } } } },
      }),
    ).toThrow(/permissions must be a list of strings/);
  });

  it("records the session, admin and reason in the impersonation columns", () => {
    const sql = support();
    expect(sql).toContain(
      "    actor_id => admin,\n    support_session => session_id,\n    impersonated_by => admin,\n    impersonation_reason => reason\n  );",
    );
    expect(sql).toContain(
      "    support_session => session_id,\n    impersonated_by => (ended ->> 'admin_id')::uuid,\n    impersonation_reason => ended ->> 'reason'\n  );",
    );
  });

  it("expires sessions past their expiry for the service role only", () => {
    const sql = support();
    expect(sql).toContain(
      'create or replace function "better_supabase"."expire_support_sessions"()\nreturns setof jsonb',
    );
    expect(sql).toContain(
      `if "better_supabase"."end_support_session"(expired_id, 'expired') then`,
    );
    expect(sql).toContain(
      'where s."ended_at" is null and s."expires_at" <= now()',
    );
    expect(sql).toContain(
      'revoke execute on function "better_supabase"."expire_support_sessions"() from public, anon, authenticated;\ngrant execute on function "better_supabase"."expire_support_sessions"() to service_role;',
    );
  });

  it("calls the app's hooks and its access token hook", () => {
    const sql = support({
      hooks: {
        schema: "app",
        functions: { before_support_start: "check_ticket" },
      },
      options: {
        claimsHook: "public.custom_access_token_hook",
        requireReason: false,
        maxTtl: "1 hour",
        auditCategory: "users",
      },
    });

    expect(sql).toContain(
      `to_regprocedure('"app"."check_ticket"(uuid, uuid, text, jsonb)')`,
    );
    expect(sql).toContain(`to_regprocedure('"app"."after_support_end"(uuid)')`);
    expect(sql).toContain(
      "coalesce(public.custom_access_token_hook(base) -> 'claims', base -> 'claims')",
    );
    expect(sql).not.toContain("IMPERSONATION_REASON_REQUIRED'");
    expect(sql).toContain("'1 hour'::interval");
    expect(sql).toContain("category => 'users'");
  });

  it("runs over the app's sessions table without the optional columns", () => {
    const sql = overApp(
      {
        tables: { sessions: "public.impersonation_sessions" },
        columns: {
          sessions: {
            admin: "impersonator_id",
            tenant: null,
            readOnly: null,
            endedBy: null,
            metadata: null,
            kind: null,
            tenantScoped: null,
            grantRef: null,
          },
        },
      },
      { "public.impersonation_sessions": "app.sql" },
    );

    expect(sql).not.toContain(
      'create table if not exists "better_supabase"."support_sessions"',
    );
    expect(sql).toContain('create table "better_supabase"."support_requests"');
    expect(sql).toContain(
      'insert into "public"."impersonation_sessions" ("impersonator_id", "target_id", "reason", "expires_at")',
    );
    expect(sql).toContain("'read_only', true,");
    expect(sql).toContain("'metadata', '{}'::jsonb");
    expect(sql).toContain('set "ended_at" = now()\n');
  });

  it("uses the app's requests table without creating it", () => {
    const sql = overApp({
      tables: {
        sessions: "public.impersonation_sessions",
        requests: "public.impersonation_requests",
      },
    });

    expect(sql).not.toMatch(/create table if not exists "/);
    expect(sql).toContain('from "public"."impersonation_requests" x');
  });

  it("needs a second admin by default, in a table that refuses self-approval", () => {
    const sql = support();
    expect(sql).toContain(
      'constraint bsb_support_requests_distinct_approver check ("approved_by" <> "admin_id")',
    );
    expect(sql).toContain("hint = 'IMPERSONATION_APPROVAL_REQUIRED'");
    expect(sql).toContain("hint = 'IMPERSONATION_SELF_APPROVAL'");
    expect(sql).toContain('and x."approved_by" <> admin');
    expect(sql).toContain(
      'update "better_supabase"."support_requests" x set "session_id" = session_id where x."id" = approval_id;',
    );
    expect(sql).toContain("'request_id', approval_id, 'approved_by', approver");
    expect(sql).toContain("now() + '1 hour'::interval");
    // The requests table is read-only for clients: no insert or update grant.
    expect(sql).toContain(
      'revoke all on "better_supabase"."support_requests" from public, anon, authenticated;',
    );
    expect(sql).not.toMatch(/grant (insert|update)[^;]*support_requests/);
    expect(sql).toContain(
      `if not service and not "better_supabase"."is_platform"('impersonation.start') then`,
    );
    expect(sql).toContain(
      'grant execute on function "better_supabase"."approve_support_request"(uuid, uuid) to authenticated, service_role;',
    );
  });

  it("starts without a second admin under approval none", () => {
    const sql = support({
      options: { approval: "none", approvalTtl: "15 minutes" },
    });

    expect(sql).not.toContain("IMPERSONATION_APPROVAL_REQUIRED");
    expect(sql).not.toContain("approval_id");
    expect(sql).toContain("now() + '15 minutes'::interval");
  });

  it("checks the approval option and the requests table", () => {
    expect(() => support({ options: { approval: "self" } })).toThrow(
      /options.approval must be distinct or none, not "self"/,
    );
    expect(() => support({ tables: { requests: null } })).toThrow(
      /tables.requests is null/,
    );

    const sql = support({
      tables: { requests: null },
      options: { approval: "none" },
    });

    expect(sql).not.toContain("request_support_session");
  });

  it("writes nothing in custom mode and checks claimsHook", () => {
    expect(
      moduleBody("impersonation", {
        modules: { impersonation: { mode: "custom" } },
      }),
    ).toBeUndefined();
    expect(() =>
      support({ options: { claimsHook: "drop table x; --" } }),
    ).toThrow(/claimsHook must be schema.function/);
  });

  it("brings access and audit along", () => {
    const names = resolveBlocks(["impersonation"]).map((module) => module.name);

    expect(names).toEqual(
      expect.arrayContaining([
        "permissions",
        "audit",
        "housekeeping",
        "impersonation",
      ]),
    );

    for (const required of ["permissions", "audit"]) {
      expect(names.indexOf(required)).toBeLessThan(
        names.indexOf("impersonation"),
      );
    }
  });
});

describe("impersonation approvers from the provider", () => {
  const withApprover = (isApprover?: string) =>
    renderBlocks(["impersonation"], {
      modules: { permissions: { model: "provider" } },
      accessProvider: {
        ...moduleProvider,
        functions: {
          ...moduleProvider.functions,
          ...(isApprover === undefined ? {} : { isApprover }),
        },
      },
    }).find(
      (file) => file.module === "impersonation" && file.kind === "schema",
    )!.contents;

  it("asks isApprover with kind support-session and the request id", () => {
    const sql = withApprover(
      "authz.is_approver({kind}, {subject}, {tenant}, '{scope}')",
    );

    expect(sql).toContain(
      `if not service and not coalesce((authz.is_approver('support-session', v_row."id"::text, v_row."tenant_id", 'organization')), false) then`,
    );
    expect(sql).not.toContain("can_approve");
  });

  it("keeps the start permission without isApprover", () => {
    const sql = withApprover();
    expect(sql).not.toContain("can_approve");
    expect(sql).toContain(
      `if not service and not "better_supabase"."is_platform"('impersonation.start') then`,
    );
  });
});

describe("impersonation next to provider platform roles", () => {
  it("counts a row in the platform role table as a platform target", () => {
    const files = renderBlocks(["impersonation", "invitations"], {
      modules: {
        permissions: { model: "provider" },
        invitations: {
          options: {
            platformRoles: {
              table: "public.user_roles",
              user: "user_id",
              role: "role_id",
            },
          },
        },
      },
      accessProvider: moduleProvider,
    });

    const sql = files.find(
      (file) => file.module === "impersonation" && file.kind === "schema",
    )!.contents;

    expect(sql).toContain(
      'select 1 from "public"."user_roles" a where a."user_id" = target',
    );
  });

  it("counts only the roles that match platformRoles.through.where", () => {
    const files = renderBlocks(["impersonation", "invitations"], {
      modules: {
        permissions: { model: "provider" },
        invitations: {
          options: {
            platformRoles: {
              table: "public.user_roles",
              user: "user_id",
              role: "role_id",
              through: {
                table: "public.roles",
                id: "id",
                column: "name",
                where: "{row}.scope = 'system'",
              },
            },
          },
        },
      },
      accessProvider: moduleProvider,
    });

    const sql = files.find(
      (file) => file.module === "impersonation" && file.kind === "schema",
    )!.contents;

    expect(sql).toContain(
      `select 1 from "public"."user_roles" a
    join "public"."roles" r on r."id"::text = a."role_id"::text
    where a."user_id" = target and (r.scope = 'system')`,
    );
    expect(sql).not.toContain(
      'select 1 from "public"."user_roles" a where a."user_id" = target',
    );
  });
});
