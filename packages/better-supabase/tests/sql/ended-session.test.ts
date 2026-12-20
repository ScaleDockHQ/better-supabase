import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";

import { renderBlocks } from "./app-columns.ts";

const REFUSAL =
  "if not (select better_supabase.session_active()) then\n    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';";

const sqlOf = (
  module: string,
  installed: readonly string[],
  modules: AnyBlocksConfig = {},
): string =>
  renderBlocks([module, ...installed], { modules })
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

/** The body of `name`, from its `create` line to the end of its `$$`. */
function body(sql: string, name: string): string {
  const start = sql.search(
    new RegExp(`create or replace function [^(]*"?${name}"?\\(`),
  );

  expect(start).toBeGreaterThanOrEqual(0);

  const open = sql.indexOf("$$", start);

  return sql.slice(start, sql.indexOf("$$", open + 2));
}

const CASES = [
  {
    module: "tags",
    functions: [
      "create_tag",
      "tag",
      "update_tag",
      "delete_tag",
      "untag",
      "list_tags",
      "page_tags",
      "get_tag",
      "subject_tags",
    ],
  },
  {
    module: "webhooks",
    functions: [
      "create_webhook_endpoint",
      "update_webhook_endpoint",
      "list_webhook_endpoints",
      "delete_webhook_endpoint",
      "dispatch_webhook",
      "redeliver_webhook",
      "get_webhook_delivery",
      "rotate_webhook_secret",
    ],
  },
  {
    module: "invitations",
    functions: [
      "invite_member",
      "resend_invitation",
      "resend_invitations",
      "update_invitation",
      "revoke_invitation",
      "decline_invitation",
      "decline_invitation_by_id",
      "accept_invitation",
      "my_invitations",
    ],
  },
] as const;

describe.each(CASES)(
  "$module refuses an ended session",
  ({ module, functions }) => {
    it.each(functions)("checks the session in %s", (name) => {
      expect(body(sqlOf(module, ["sessions"]), name)).toContain(REFUSAL);
    });

    it("renders no check without the sessions block", () => {
      expect(sqlOf(module, [])).not.toContain("session_active");
    });

    it("renders no check when sessions.options.policies is false", () => {
      expect(
        sqlOf(module, ["sessions"], {
          sessions: { options: { policies: false } },
        }),
      ).not.toContain("session_active");
    });
  },
);

/**
 * User-callable definers without their own check: the first two call a function
 * that checks, `invitation_preview` answers before sign-in, and
 * `invitation_tenant_ids` only feeds the select policy, which the restrictive
 * session policy already guards.
 */
const UNCHECKED = new Set([
  "subjects_tags",
  "expense_self_decides",
  "invitation_preview",
  "invitation_tenant_ids",
]);

const COVERAGE = [
  { module: "tags", modules: {} },
  { module: "webhooks", modules: {} },
  { module: "invitations", modules: {} },
  { module: "hiring", modules: {} },
  { module: "expenses", modules: {} },
  {
    module: "expenses",
    modules: { expenses: { tables: { reports: null, lines: null } } },
  },
] as const;

/** The `security definer` functions of `sql` granted to `authenticated`. */
function userDefiners(sql: string): Map<string, string> {
  const found = new Map<string, string>();

  for (const match of sql.matchAll(
    /create or replace function "better_supabase"\."(\w+)"\(/g,
  )) {
    const name = match[1] ?? "";
    const open = sql.indexOf("as $$", match.index);
    const header = sql.slice(match.index, open);

    const granted = new RegExp(
      `grant execute on function "better_supabase"\\."${name}"\\([^)]*\\) to [^;]*\\bauthenticated\\b`,
    ).test(sql);

    if (
      granted &&
      /\bsecurity definer\b/.test(header) &&
      !/\breturns trigger\b/.test(header)
    ) {
      found.set(name, sql.slice(open, sql.indexOf("$$;", open + 5)));
    }
  }

  return found;
}

describe("every security definer function a user calls", () => {
  it.each(COVERAGE)("checks the session in $module", ({ module, modules }) => {
    const functions = userDefiners(sqlOf(module, ["sessions"], modules));

    const unchecked = [...functions]
      .filter(
        ([name, text]) =>
          !(UNCHECKED.has(name) || text.includes("session_active()")),
      )
      .map(([name]) => name);

    expect(functions.size).toBeGreaterThan(0);
    expect(unchecked).toStrictEqual([]);
  });

  it("checks the session in expense_report_state, which the write guards call", () => {
    expect(
      body(sqlOf("expenses", ["sessions"]), "expense_report_state"),
    ).toContain(REFUSAL);
  });

  it("follows sessions.options.policies in hiring and expenses", () => {
    for (const module of ["hiring", "expenses"]) {
      expect(
        sqlOf(module, ["sessions"], {
          sessions: { options: { policies: false } },
        }),
      ).not.toContain("session_active");
      expect(
        body(
          sqlOf(module, ["sessions"]),
          module === "hiring" ? "upsert_job" : "submit_expense_report",
        ),
      ).toContain(REFUSAL);
    }
  });
});
