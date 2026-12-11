import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const BASE = ["memberships", "permissions", "legal-entities", "print-formats"];

const schemaOf = (): string =>
  renderBlocks(BASE, {})
    .filter((file) => file.kind === "schema" && file.module === "print-formats")
    .map((file) => file.contents)
    .join("\n");

describe("print-formats module", () => {
  it("renders the tables, the functions and the append-only guard", () => {
    const sql = schemaOf();

    for (const name of [
      '"letterheads"',
      '"print_formats"',
      '"printed_documents"',
      "upsert_letterhead",
      "upsert_print_format",
      "resolve_print_format",
      "record_printed_document",
      "list_printed_documents",
      "bsb_printed_documents_guard",
    ]) {
      expect(sql).toContain(name);
    }
  });

  it("enables row level security on every table", () => {
    const sql = schemaOf();

    expect(sql.match(/enable row level security/g)?.length).toBe(3);
  });
});
