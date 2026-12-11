import { describe, expect, it } from "vitest";

import { MATCH_KINDS } from "../../../src/sql/modules/duplicates-rules.ts";
import { customContracts, renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (layout: Layout = {}): string =>
  renderBlocks(
    ["memberships", "permissions", "reactions", "duplicates"],
    layout,
  )
    .filter((file) => file.module === "duplicates")
    .map((file) => file.contents)
    .join("\n");

const customers = {
  table: "public.customers",
  match: { email: "email", phone: "phone", name: "name" },
};

const layoutOf = (on: Record<string, Record<string, unknown>>): Layout => ({
  modules: { duplicates: { on } },
});

describe("duplicates module", () => {
  it("keeps candidates and merges behind row security and revoked reads", () => {
    const sql = sqlOf(layoutOf({ customer: customers }));

    expect(sql).toContain(
      'create table "better_supabase"."duplicate_candidates"',
    );
    expect(sql).toContain('create table "better_supabase"."duplicate_merges"');
    expect(sql).toContain(
      "check (\"status\" in ('open', 'rejected', 'merged', 'stale'))",
    );
    expect(sql).toContain('check ("record_a" < "record_b")');
    expect(sql).toContain(
      'alter table "better_supabase"."duplicate_merges" enable row level security',
    );
    // The merge rows hold whole records, so only the functions read them.
    expect(sql).not.toMatch(
      /grant select on "better_supabase"\."duplicate_merges" to authenticated/u,
    );
    expect(sql).toMatch(
      /grant select on "better_supabase"\."duplicate_candidates" to authenticated/u,
    );
  });

  it("scans each match key with its own normalization", () => {
    const sql = sqlOf(layoutOf({ customer: customers }));

    expect(sql).toContain(`if v_type = 'customer' then`);
    expect(sql).toContain(MATCH_KINDS.email.expr('s."email"'));
    expect(sql).toContain(MATCH_KINDS.phone.expr('s."phone"'));
    expect(sql).toContain(MATCH_KINDS.name.expr('s."name"'));
    expect(sql).toContain("length(a.v) >= 6");
  });

  it("merges through the subject dispatcher, the declared references and fill columns", () => {
    const sql = sqlOf(
      layoutOf({
        customer: {
          ...customers,
          references: ["public.invoices.customer_id", "tasks.client_id"],
          fill: ["phone"],
        },
      }),
    );

    expect(sql).toContain(`update "public"."invoices" r set "customer_id" =`);
    expect(sql).toContain(`update "public"."tasks" r set "client_id" =`);
    expect(sql).toContain(
      `set "phone" = coalesce(s."phone", (select s."phone" from "public"."customers" s`,
    );
    expect(sql).toContain(
      `perform better_supabase.merge_subject_refs('public.customers', merge_duplicates.keep, merge_duplicates.drop);`,
    );
    expect(sql).toContain(`delete from "public"."customers" s where`);
    expect(sql).toContain("subject-merge");
  });

  it("keeps the dropped record when the type says drop is keep", () => {
    const sql = sqlOf(layoutOf({ customer: { ...customers, drop: "keep" } }));

    expect(sql).not.toContain(`delete from "public"."customers" s where`);
  });

  it("scans nothing for a type without match keys but still merges it", () => {
    const sql = sqlOf(layoutOf({ note: { table: "public.notes" } }));

    expect(sql).not.toContain("if v_type = 'note' then");
    expect(sql).toContain("if merge_duplicates.subject_type = 'note' then");
  });

  it("refuses unsupported types in every function that takes one", () => {
    const sql = sqlOf(layoutOf({ customer: customers }));

    expect(sql.match(/DUPLICATE_SUBJECT_UNSUPPORTED/gu)?.length).toBe(2);
    expect(sql).toContain("DUPLICATE_ALREADY_MERGED");
    expect(sql).toContain("before_duplicate_merge_create");
  });

  it.each([
    [{ match: ["email"] }, /match must map a column/u],
    [{ match: { email: "soundex" } }, /match\.email must be one of/u],
    [{ match: { "Bad Column": "email" } }, /must be a column name/u],
    [{ references: "public.invoices.customer_id" }, /references must list/u],
    [{ references: ["invoices"] }, /references entries must look like/u],
    [{ references: [3] }, /references entries must look like/u],
    [{ fill: "phone" }, /fill must list column names/u],
    [{ fill: ["Bad"] }, /fill entry must be a column name/u],
    [{ drop: "archive" }, /drop must be "delete" or "keep"/u],
  ])("rejects the rule %j", (rule, message) => {
    expect(() =>
      sqlOf(layoutOf({ customer: { table: "public.customers", ...rule } })),
    ).toThrow(message);
  });

  it("renders nothing in custom mode and lists the functions to implement", () => {
    const custom: Layout = { modules: { duplicates: { mode: "custom" } } };

    expect(sqlOf(custom).trim()).toBe("");

    const [contract] = customContracts(["duplicates"], custom);

    expect(contract?.functions.map((fn) => fn.name)).toEqual([
      "scan_duplicates",
      "list_duplicate_candidates",
      "dismiss_duplicate",
      "merge_duplicates",
      "merge_duplicate_candidate",
      "resolve_merged_record",
      "list_duplicate_merges",
    ]);
  });
});
