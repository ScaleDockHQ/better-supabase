import { describe, expect, it } from "vitest";

import {
  actorApprovalForbidden,
  CALLER_IS_PRINCIPAL,
  CALLER_IS_PRINCIPAL_FUNCTION,
  extraColumnDefault,
  insertExtraColumns,
} from "../../src/sql/shared.ts";

describe("extraColumnDefault", () => {
  it.each([
    ["text not null default 'en'", "'en'"],
    ["numeric(5, 2) not null default 8", "8"],
    ["uuid[] default '{}'::uuid[]", "'{}'::uuid[]"],
    ["text default 'not null' not null", "'not null'"],
    ["timestamptz not null default now()", "now()"],
    ["integer default 0 check (value > 0)", "0"],
    ["text not null", undefined],
    ["text", undefined],
  ])("reads the default of %s", (type, expected) => {
    expect(extraColumnDefault(type)).toBe(expected);
  });
});

describe("insertExtraColumns", () => {
  it("writes every extra column and falls back to its default", () => {
    const insert = insertExtraColumns(
      "t",
      [
        { name: "kind", ident: '"kind"', type: "text not null default 'line'" },
        { name: "note", ident: '"note"', type: "text" },
      ],
      "f",
    );

    expect(insert.columns).toBe(', "kind", "note"');
    expect(insert.values).toBe(
      `, case when f ? 'kind' then (jsonb_populate_record(null::t, jsonb_build_object('kind', f -> 'kind')))."kind" else 'line' end, case when f ? 'note' then (jsonb_populate_record(null::t, jsonb_build_object('note', f -> 'note')))."note" else better_supabase.column_default('t', 'note', (null::t)."note") end`,
    );
  });
});

describe("caller_is_principal", () => {
  it("is true only without an act chain and an OAuth client", () => {
    expect(CALLER_IS_PRINCIPAL_FUNCTION).toContain(
      "create or replace function better_supabase.caller_is_principal()",
    );
    expect(CALLER_IS_PRINCIPAL_FUNCTION).toContain("auth.jwt() -> 'act'");
    expect(CALLER_IS_PRINCIPAL_FUNCTION).toContain(
      "auth.jwt() ->> 'client_id'",
    );
  });

  it("refuses an approval from an agent or a client unless the service decides", () => {
    const guard = actorApprovalForbidden("v_service");

    expect(guard).toContain(
      `if not (v_service) and not ${CALLER_IS_PRINCIPAL}`,
    );
    expect(guard).toContain("ACTOR_APPROVAL_FORBIDDEN");
    expect(guard).toContain("42501");
  });
});
