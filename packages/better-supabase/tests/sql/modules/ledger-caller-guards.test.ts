import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const text = renderBlocks(["ledger"])
  .map((file) => file.contents)
  .join("\n");

function body(name: string): string {
  const start = text.indexOf(`."${name}"(`);
  const open = text.indexOf("as $$", start);

  return text.slice(open, text.indexOf("$$;", open + 5));
}

describe("ledger caller guards", () => {
  it.each([
    "post_ledger_transaction",
    "reverse_ledger_transaction",
    "place_ledger_hold",
    "capture_ledger_hold",
    "release_ledger_hold",
  ])("%s refuses a read-only session", (name) => {
    expect(body(name)).toContain("ACTOR_READ_ONLY");
  });

  it("lists accounts without a tenant only in the caller's member tenants", () => {
    expect(body("list_ledger_accounts")).toMatch(
      /list_ledger_accounts\.tenant is not null or [\s\S]*member_organization_ids\(\)/,
    );
  });
});
