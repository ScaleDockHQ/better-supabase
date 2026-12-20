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
