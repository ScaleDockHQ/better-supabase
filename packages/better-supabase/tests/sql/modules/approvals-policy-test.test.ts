import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (modules: readonly string[], layout: Layout = {}): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "approvals")
    .map((file) => file.contents)
    .join("\n");

const tenantPolicies: Layout = {
  modules: {
    approvals: {
      options: {
        tenantPolicies: true,
        policies: {
          invoice: { send: { steps: [{ approvers: { role: "admin" } }] } },
        },
      },
    },
  },
};

describe("approvals policy test (BS-I26)", () => {
  it("needs approvals.manage and never writes", () => {
    const sql = sqlOf(["approvals"]);
    const fn = sql.slice(sql.indexOf(`"approvals_policy_test"(`));
    const body = fn.slice(0, fn.indexOf("end;\n$$;"));

    expect(body).toContain("'approvals.manage'");
    expect(body).toContain("language plpgsql\nstable");
    expect(body).not.toMatch(/\b(insert into|update "|delete from)/u);
  });

  it("reports every finding kind", () => {
    const sql = sqlOf(["approvals"]);

    for (const kind of [
      "no_eligible_approver",
      "approver_not_member",
      "approver_lacks_permission",
      "limit_inversion",
      "delegation_cycle",
      "expired_delegation",
    ]) {
      expect(sql).toContain(`'${kind}'`);
    }
  });

  it("resolves a step's approvers from users, role, team, permission and manager", () => {
    const sql = sqlOf(["teams", "employees", "approvals"], tenantPolicies);
    const fn = sql.slice(sql.indexOf(`"approval_step_users"(`));

    expect(fn).toContain("jsonb_array_elements_text");
    expect(fn).toContain(`approvers ->> 'role'`);
    expect(fn).toContain(`"team_members"`);
    expect(fn).toContain("can_user");
    expect(fn).toContain(`approvers ->> 'manager'`);
  });

  it("is exposed to the client and hidden from anon", () => {
    const sql = sqlOf(["approvals"]);

    expect(sql).toMatch(
      /grant execute on function "better_supabase"\."approvals_policy_test"\(uuid, text, text, jsonb\) to authenticated/u,
    );
  });
});

describe("approvals overdue digest (BS-I26)", () => {
  it("lists each request once per approver and skips deciders", () => {
    const sql = sqlOf(["approvals"]);
    const fn = sql.slice(sql.indexOf(`"approval_overdue_digest"(`));

    expect(fn).toContain("select distinct *");
    expect(fn).toContain(`'delegated'`);
    expect(fn).toContain(
      `o."created_at" <= now() - approval_overdue_digest.after`,
    );
    expect(fn).toContain(`x."approver" = a.u`);
  });

  it("is a service function and a daily housekeeping job", () => {
    const sql = sqlOf(["approvals", "housekeeping"]);

    expect(sql).toMatch(
      /grant execute on function "better_supabase"\."send_approval_digest"\(interval, integer\) to service_role/u,
    );
    expect(sql).not.toMatch(
      /grant execute on function "better_supabase"\."approval_overdue_digest"\(interval, integer\) to authenticated/u,
    );
  });

  it("notifies once a day per approver when notifications are installed", () => {
    const sql = sqlOf(["notifications", "approvals"]);
    const fn = sql.slice(sql.indexOf(`"send_approval_digest"(`));

    expect(fn).toContain("'approval.digest'");
    expect(fn).toContain("current_date::text");
  });
});
