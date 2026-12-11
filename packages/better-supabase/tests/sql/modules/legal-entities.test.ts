import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const BASE = ["memberships", "permissions", "settings", "legal-entities"];

const withOn = (on: readonly string[]): Layout => ({
  modules: { "legal-entities": { options: { on } } },
});

const sqlOf = (
  layout: Layout = {},
  modules: readonly string[] = BASE,
): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === "legal-entities")
    .map((file) => file.contents)
    .join("\n");

describe("legal-entities module", () => {
  it("keeps one default legal entity per organization", () => {
    const sql = sqlOf();

    expect(sql).toMatch(/unique index[^;]*"is_default"/is);
    expect(sql).toContain('"better_supabase"."legal_entity_of"(');
    expect(sql).toContain('"better_supabase"."resolve_setting"(');
  });

  it("adds no legal_entity_id column without options.on", () => {
    expect(sqlOf()).not.toContain("add column if not exists");
  });

  it("adds a nullable legal_entity_id to the tables options.on names", () => {
    const sql = sqlOf(withOn(["numbering"]), [
      ...BASE.slice(0, -1),
      "numbering",
      "legal-entities",
    ]);

    expect(sql).toMatch(
      /alter table "better_supabase"\."number_sequences" add column legal_entity_id uuid;/,
    );
  });

  it("refuses an unknown key and a module that isn't installed", () => {
    expect(() => sqlOf(withOn(["nothing"]))).toThrow(/not one of/);
    expect(() => sqlOf(withOn(["invoices"]))).toThrow(/needs the invoices/);
  });

  it("renders nothing in custom mode", () => {
    expect(sqlOf({ modules: { "legal-entities": { mode: "custom" } } })).toBe(
      "",
    );
  });

  it("refuses custom-mode settings or a custom-mode target table", () => {
    expect(() => sqlOf({ modules: { settings: { mode: "custom" } } })).toThrow(
      /settings can't be in custom mode/,
    );
    expect(() =>
      sqlOf(
        {
          modules: {
            "legal-entities": { options: { on: ["numbering"] } },
            numbering: { mode: "custom" },
          },
        },
        [...BASE.slice(0, -1), "numbering", "legal-entities"],
      ),
    ).toThrow(/numbering can't be in custom mode/);
  });

  it("checks the IBAN, BIC, VAT prefix, address country and registration scheme", () => {
    const sql = sqlOf();

    expect(sql).toContain(
      `check ("registration_scheme" is null or "registration_scheme" ~ '^[0-9]{4}$')`,
    );
    expect(sql).toContain("not better_supabase.validate_iban(iban)");
    expect(sql).toContain(
      "bic !~ '^[A-Z]{4}[A-Z]{2}[A-Z0-9]{2}([A-Z0-9]{3})?$'",
    );
    expect(sql).toContain("vat_number !~ '^[A-Z]{2}[0-9A-Z+*]{2,14}$'");
    expect(sql).toContain(
      "address.country is an ISO 3166-1 alpha-2 code, such as NL",
    );
    expect(sql).toContain(
      `perform "better_supabase"."legal_entity_identifiers"(v_row."vat_number", v_row."iban", v_row."bic", v_row."coc_number", v_row."registration_scheme");`,
    );
    expect(sql).toContain(
      "case when update_legal_entity.patch ? 'iban' then v_row.\"iban\" end",
    );
    expect(sql).toContain(
      "jsonb, boolean, text) to authenticated, service_role;",
    );
  });
});
