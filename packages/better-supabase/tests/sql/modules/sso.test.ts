import { describe, expect, it } from "vitest";

import { SSO } from "../../../src/sql/modules/sso.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { unnamedChecks } from "../unnamed-checks.ts";

const sqlOf = (
  names: readonly string[],
  options?: Readonly<Record<string, unknown>>,
  extra: Readonly<Record<string, unknown>> = {},
): string =>
  renderBlocks(names, {
    modules: { ...(options ? { sso: { options } } : {}), ...extra },
  })
    .filter((file) => file.module === "sso" || file.module === "unscoped")
    .map((file) => file.contents)
    .join("\n");

describe("sso module", () => {
  it("adds scim_sync_log and its functions only with options.syncLog", () => {
    const sql = sqlOf(["sso"], { syncLog: true });

    expect(sql).toContain(`create table "better_supabase"."scim_sync_log" (`);
    expect(sql).toContain("scim_log_sync");
    expect(sql).toContain("purge_scim_sync_log");
    expect(sqlOf(["sso"])).not.toContain("scim_sync_log");
  });

  it("creates domains, providers and SCIM tables with role defaults", () => {
    const sql = sqlOf(["sso"]);

    expect(unnamedChecks(sql)).toContain(
      `"auto_join_role" text check ("auto_join_role" = any (array['admin', 'member', 'viewer']::text[]))`,
    );
    expect(sql).toContain("'_better-supabase.' || ");
    expect(sql).toContain("'member') into v_role");
    expect(sql).toContain("if v_current = 'owner' then");
    expect(sql).toContain("after insert on auth.identities");
    expect(sql).not.toContain("after insert or update of email");
    expect(sql).not.toContain('lower(x."display_name")) = any');
    expect(sql).toContain("'sso.manage'");
    expect(sql).not.toContain("emit_event");
  });

  it("maps groups to roles and emits membership events with the outbox", () => {
    const sql = sqlOf(["organizations", "outbox", "sso"], {
      txtPrefix: "_acme-verify",
      defaultRole: "viewer",
      roleOrder: ["admin", "viewer"],
      groupRoles: { Engineering: "viewer", "IT Admins": "admin" },
      groupRolesByName: true,
    });

    expect(sql).toContain(
      "values ('engineering', 'viewer'), ('it admins', 'admin')",
    );
    expect(sql).toContain("'_acme-verify.' || ");
    expect(sql).toContain("'viewer') into v_role");
    expect(sql).toMatch(/emit_event\('organization\.member_added'/);
    expect(sql).toMatch(/emit_event\('sso_domain\.verified'/);
  });

  it("assigns catalog role ids", () => {
    const sql = sqlOf(["sso"], undefined, {
      permissions: { model: "catalog" },
    });

    expect(sql).toMatch(/values \(v_tenant, v_user, \(select r\."id"/);
  });

  it("renders nothing in custom mode", () => {
    const sql = renderBlocks(["sso"], { modules: { sso: { mode: "custom" } } })
      .filter((file) => file.module === "sso")
      .map((file) => file.contents)
      .join("");

    expect(sql.trim()).toBe("");
  });

  it.each([
    [{ txtPrefix: "acme" }, /start with an underscore/],
    [{ roleOrder: ["owner", "member"] }, /must not include the owner role/],
    [{ defaultRole: "guest" }, /defaultRole "guest" must be one of roleOrder/],
    [{ groupRoles: [] }, /must map SCIM group names to roles/],
    [{ groupRoles: { Ops: "owner" } }, /groupRoles\["Ops"\] must be one of/],
    [{ groupRoles: { Ops: "admin" } }, /Set groupRolesByName: true/],
  ])("rejects %j", (options, message) => {
    expect(() => sqlOf(["sso"], options)).toThrow(message);
  });

  it("needs roleOrder under the provider and custom models", () => {
    const custom = {
      permissions: {
        model: "custom",
        functions: {
          can: "app.can",
          tenantIdsWith: "app.tenant_ids_with",
          isPlatform: "app.is_platform",
          canAssign: "app.can_assign",
        },
      },
    };

    expect(() => sqlOf(["sso"], undefined, custom)).toThrow(
      /list the roles SCIM and auto-join may assign in blocks.sso.options.roleOrder/,
    );

    const sql = sqlOf(
      ["sso"],
      { roleOrder: ["manager", "staff"], defaultRole: "staff" },
      custom,
    );

    expect(sql).toContain("array['manager', 'staff']::text[]");
    expect(sql).toContain("hint = 'SSO_ROLE_FORBIDDEN'");
    expect(sql).toContain(
      'better_supabase.can_assign(v_row."tenant_id", update_organization_domain.auto_join_role)',
    );
  });

  it("links and auto-joins only through the organization's SAML providers", () => {
    const sql = sqlOf(["sso"]);

    const link = sql.slice(
      sql.indexOf(
        'create or replace function "better_supabase"."sso_on_auth_user"',
      ),
    );

    expect(link).toContain("if tg_table_name <> 'identities' then");
    expect(link).toContain("v_provider := substr(new.provider, 5)::uuid;");
    expect(link).toContain('"external_id" = new.provider_id');
    expect(link).not.toContain("email_confirmed_at");
    expect(sql).toContain("where i.provider in (select 'sso:' || sp.");
    expect(sql).not.toContain("au.email_confirmed_at is not null");
  });

  it("enforces SSO only for the domain organization's providers", () => {
    const sql = sqlOf(["sso"]);

    const check = sql.slice(
      sql.indexOf('"sso_access_token_check"(event jsonb)'),
    );

    expect(check).toContain(
      "and ('sso:' || (a.entry ->> 'provider')) in (select 'sso:' || sp.",
    );
    expect(check).toContain("i.user_id = v_user and i.provider in");
    expect(check).not.toContain(
      "event ->> 'authentication_method' = 'sso/saml'\n    or",
    );
  });

  it("refuses to deprovision the only owner and deprovisions everyone else", () => {
    const sql = sqlOf(["sso"]);

    expect(sql).toContain("hint = 'SCIM_SOLE_OWNER'");
    expect(sql).toContain("errcode = 'PT409'");
    expect(sql).toContain(
      'perform "better_supabase"."deprovision_member"(v_tenant, v_user);',
    );
    expect(sql).not.toContain("end_sessions(v_user)");

    const withSessions = sqlOf(["sso", "sessions"]);

    expect(withSessions).toContain(
      "perform better_supabase.end_sessions(v_user);",
    );
  });

  it("drops the auth.users trigger when upgrading from version 2", () => {
    const step = SSO.upgrades?.find((each) => each.from === 2);

    expect(step?.description).toContain("auth.identities");
  });

  it("accepts IDNA labels and refuses other reserved hyphen labels", () => {
    const sql = sqlOf(["sso"]);

    expect(sql).toContain("|xn--[a-z0-9]([a-z0-9-]{0,57}[a-z0-9])?)$'");
    expect(sql).toContain("!~ '(^|[.])(?!xn--)[a-z0-9]{2}--'");
    expect(sql).toContain("if not (length(v_domain) <= 253 and v_domain ~");
  });
});
