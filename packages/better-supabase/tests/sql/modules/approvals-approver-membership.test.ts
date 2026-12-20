import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const render = (options: Record<string, unknown> = {}): string =>
  renderBlocks(["approvals", "teams"], { modules: { approvals: { options } } })
    .map((file) => file.contents)
    .join("\n");

function body(text: string, name: string): string {
  const start = text.indexOf(
    `create or replace function "better_supabase"."${name}"(`,
  );

  const open = text.indexOf("as $$", start);

  return text.slice(open, text.indexOf("$$;", open + 5));
}

const MEMBER = "= any(array(select better_supabase.member_organization_ids()))";

describe("approval requests per tenant", () => {
  const text = render();

  it("keeps one pending request per tenant, subject and action", () => {
    expect(text).toContain(
      '"approval_requests_pending_tenant_idx" on "better_supabase"."approval_requests" ("tenant_id", "subject_type", "subject_id", "action") nulls not distinct where "status" = \'pending\'',
    );
    expect(text).not.toMatch(/"approval_requests_pending_idx" on/);
  });

  it("answers is_approved from the caller's member tenants", () => {
    expect(body(text, "is_approved")).toContain(MEMBER);
  });
});

describe("approvers are active members", () => {
  const text = render();

  it("checks membership for named users and delegates", () => {
    const eligible = body(text, "approval_eligible");

    expect(eligible).toMatch(
      /'users', '\[\]'::jsonb\) \? v_me::text and \(v_req\."tenant_id" is null or \(v_req\."tenant_id" is not null and v_req\."tenant_id" = any/,
    );
    expect(eligible).toMatch(/"delegate_to" = v_me\s*\) and \(v_req/);
  });

  it("scopes roles and teams to the request's tenant", () => {
    const fact = body(text, "approval_fact");

    expect(fact).toContain(`approval_fact.tenant ${MEMBER}`);
    expect(fact).toContain('tt."tenant_id" = approval_fact.tenant');
  });

  it("applies the same rules to the set form", () => {
    const set = body(text, "approval_eligible_ids_in");

    expect(set).toContain(`q."tenant_id" ${MEMBER}`);
  });

  it("lets outside approvers in with externalApprovers", () => {
    const eligible = body(
      render({ externalApprovers: true }),
      "approval_eligible",
    );

    expect(eligible).not.toMatch(
      /\? v_me::text and \(v_req\."tenant_id" is null or \(v_req\."tenant_id" is not null/,
    );
  });
});

describe("open_approval's conflict target", () => {
  it("names the pending index, so other unique errors still raise", () => {
    const text = body(render(), "open_approval");

    expect(text).toContain(
      `on conflict ("tenant_id", "subject_type", "subject_id", "action") where "status" = 'pending' do nothing`,
    );
    expect(text).not.toContain("on conflict do nothing");
  });
});
