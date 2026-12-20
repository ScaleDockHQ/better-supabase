import { describe, expect, it } from "vitest";

import type { BlockSqlContext } from "../../../src/sql/context.ts";

import { FUNDING } from "../../../src/sql/modules/funding.ts";
import { customContracts } from "../../../src/sql/render.ts";
import { renderBlocks } from "../app-columns.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const BASE = ["memberships", "permissions", "subjects", "contacts", "funding"];

const ALL = [
  "memberships",
  "permissions",
  "subjects",
  "contacts",
  "outbox",
  "notifications",
  "audit",
  "funding",
];

const TIME = [...BASE, "time-entries"];

const sqlOf = (
  modules: readonly string[] = BASE,
  layout: Layout = {},
): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "funding")
    .map((file) => file.contents)
    .join("\n");

describe("funding module", () => {
  it("indexes every foreign key and keeps a source registered once", () => {
    const sql = sqlOf();

    expect(sql).toContain('"funding_awards_product_idx"');
    expect(sql).toContain('"funding_deliveries_award_idx"');
    expect(sql).toContain('"funding_deliveries_claim_line_idx"');
    expect(sql).toContain('"funding_claim_lines_claim_idx"');
    expect(sql).toContain('"funding_claim_lines_award_idx"');
    expect(sql).toContain('"funding_claim_lines_product_idx"');
    expect(sql).toMatch(
      /"funding_deliveries_source_idx" on [^(]+\("tenant_id", "source_type", "source_id"\) where "source_id" is not null/,
    );
  });

  it("reads awards and deliveries only for records the member may read", () => {
    const sql = sqlOf();

    expect(sql).toContain('"better_supabase"."can_subject"(');
    expect(sql).toContain("funding.read");
  });

  it("takes funders from contacts with the funder role", () => {
    const sql = sqlOf();

    expect(sql).toContain("'funder' = any (x.\"roles\")");
    expect(sql).toContain("FUNDING_FUNDER_INVALID");
  });

  it("emits an exceeded award and notifies the managers only with notifications", () => {
    expect(sqlOf()).toContain("funding_award.exceeded");
    expect(sqlOf(ALL)).toContain("'funding-exceeded:'");
    expect(sqlOf()).not.toContain("'funding-exceeded:'");
  });

  it("checks the claim format against options.formats", () => {
    const sql = sqlOf(BASE, {
      modules: { funding: { options: { formats: ["iwlz-aw319", "x837p"] } } },
    });

    expect(sql).toContain("v_format not in ('iwlz-aw319', 'x837p')");
    expect(sqlOf()).not.toContain("v_format not in");
    expect(() =>
      sqlOf(BASE, {
        modules: { funding: { options: { formats: ["Not A Key"] } } },
      }),
    ).toThrow('"Not A Key" is not a format key');
  });

  it("registers time entries only with time-entries", () => {
    expect(sqlOf()).not.toContain("register_funding_deliveries_from_time");

    const sql = sqlOf(TIME);

    expect(sql).toContain("register_funding_deliveries_from_time");
    expect(sql).toContain("'no_award'");
    expect(sql).toContain("'several_awards'");
  });

  it("matches a time entry to a product by the timeCategory column", () => {
    const layout: Layout = {
      modules: {
        "time-entries": { options: { extraColumns: { category: "text" } } },
        funding: { options: { timeCategory: "category" } },
      },
    };

    expect(sqlOf(TIME, layout)).toContain('x."category"::text');
    expect(() =>
      sqlOf(TIME, {
        modules: { funding: { options: { timeCategory: "zzz" } } },
      }),
    ).toThrow('"zzz" is not a column your schema files add');
    expect(() =>
      sqlOf(BASE, {
        modules: { funding: { options: { timeCategory: "category" } } },
      }),
    ).toThrow("needs the time-entries block");
  });

  it("reads the time-entries zone and the user's time zone", () => {
    const sql = renderBlocks(TIME, {
      modules: {
        "time-entries": {
          tables: {
            entries: "public.time_entries",
            timesheets: "public.timesheets",
          },
          columns: { timesheets: { approval: null } },
          values: {
            timesheets: { status: { open: "draft", rejected: "returned" } },
          },
          options: {
            approvals: false,
            timeZone: "Europe/Amsterdam",
            userTimeZone: { column: "public.profiles.timezone" },
          },
        },
      },
      ownTables: {
        "public.time_entries": "app.sql",
        "public.timesheets": "app.sql",
      },
    })
      .filter((file) => file.module === "funding")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("'Europe/Amsterdam'");
    expect(sql).toMatch(/time_week"\([^()]+, [^()]+\)/);
    expect(sqlOf(TIME)).toContain("'UTC'");
  });

  it("runs over app tables without the optional columns", () => {
    const sql = sqlOf([...BASE, "invoices"], {
      modules: {
        contacts: {
          columns: { companies: { roles: null }, people: { roles: null } },
        },
        funding: {
          tables: {
            products: "public.care_products",
            awards: "public.care_awards",
            deliveries: "public.care_deliveries",
            claims: "public.care_claims",
          },
          columns: {
            products: { createdAt: null, updatedAt: null },
            awards: { createdBy: null, createdAt: null, updatedAt: null },
            deliveries: { note: null, createdAt: null },
            claims: {
              invoice: null,
              createdBy: null,
              createdAt: null,
              updatedAt: null,
            },
          },
        },
      },
      ownTables: {
        "public.care_products": "app.sql",
        "public.care_awards": "app.sql",
        "public.care_deliveries": "app.sql",
        "public.care_claims": "app.sql",
      },
    });

    expect(sql).toContain("create policy bsb_care_awards_read");
    expect(sql).toContain('"bsb_care_products_tenant_id_key"');
    expect(sql).not.toContain('"created_by"');
    expect(sql).not.toContain('"updated_at" = now()');
    expect(sql).not.toContain("'funder' = any");
  });

  it("numbers claims from a format column and needs a non-empty timeCategory", () => {
    const sql = sqlOf([...BASE, "numbering"], {
      modules: {
        numbering: {
          options: {
            entities: {
              funding_claim: {
                format: "FC-{seq}",
                formatFrom: { column: "public.organizations.claim_format" },
                period: "none",
              },
            },
          },
        },
      },
    });

    expect(sql).toContain('number_format"(');
    expect(sqlOf([...BASE, "numbering"])).toContain('max(x."number"::bigint)');
    expect(() =>
      sqlOf(TIME, { modules: { funding: { options: { timeCategory: "" } } } }),
    ).toThrow("timeCategory takes an extra column");
  });

  it("invoices accepted claims only with invoices", () => {
    expect(sqlOf()).not.toContain("invoice_funding_claim");

    const sql = sqlOf([...BASE, "invoices"]);

    expect(sql).toContain("invoice_funding_claim");
    expect(sql).toContain("FUNDING_CLAIM_STATUS_INVALID");
  });

  it("numbers claims through numbering when it has a funding_claim format", () => {
    const layout: Layout = {
      modules: {
        numbering: {
          options: {
            entities: { funding_claim: { format: "FC-{seq}", period: "none" } },
          },
        },
      },
    };

    expect(sqlOf([...BASE, "numbering"], layout)).toContain(
      "'funding_claim', now()",
    );
    expect(sqlOf()).toContain('max(x."number"::bigint)');
  });

  it("adds extra columns to awards and writes them from attrs.fields", () => {
    const sql = sqlOf(BASE, {
      modules: {
        funding: { options: { extraColumns: { indication: "text" } } },
      },
    });

    expect(sql).toContain(
      `alter table "better_supabase"."funding_awards" add column "indication" text;`,
    );
    expect(sql).toContain("'fields', jsonb_build_object('indication'");
    expect(sqlOf()).not.toContain("'fields'");
  });

  it("renders nothing in custom mode and lists the functions to implement", () => {
    const custom: Layout = { modules: { funding: { mode: "custom" } } };

    expect(sqlOf(BASE, custom).trim()).toBe("");

    // SAFETY: custom mode returns before reading anything else on the context.
    const context = { mode: "custom" } as unknown as BlockSqlContext;

    expect(FUNDING.build(context, {})).toBe("");

    const [contract] = customContracts(["funding"], custom);

    expect(contract?.functions.map((fn) => fn.name)).toEqual(
      expect.arrayContaining([
        "upsert_funding_award",
        "register_funding_delivery",
        "build_funding_claim",
        "record_funding_claim_response",
      ]),
    );
  });

  it("files a claim's approval and refuses to send it unapproved, only with approvals installed", () => {
    expect(sqlOf()).not.toContain("request_funding_claim_approval");
    expect(sqlOf()).not.toContain("FUNDING_CLAIM_APPROVAL_REQUIRED");

    const gated = sqlOf([...BASE, "approvals"]);

    expect(gated).toContain("request_funding_claim_approval");
    expect(gated).toContain("approval_effective_policy");
    expect(gated).toContain("FUNDING_CLAIM_APPROVAL_REQUIRED");
    expect(gated).toMatch(/v_approval is distinct from 'approved'/);
  });

  it("posts accepted claim lines to the ledger per award, only with ledger installed", () => {
    expect(sqlOf()).not.toContain("funding.claim_accepted");

    const posted = sqlOf([...BASE, "ledger"]);

    expect(posted).toContain("funding.claim_accepted");
    expect(posted).toContain("'funding:award:'");
    expect(posted).toContain("funding_claim:' || v_claim");
  });
});
