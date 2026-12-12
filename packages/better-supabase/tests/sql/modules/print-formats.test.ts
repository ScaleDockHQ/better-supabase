import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const BASE = ["memberships", "permissions", "legal-entities", "print-formats"];

const schemaOf = (blocks: readonly string[] = BASE): string =>
  renderBlocks(blocks, {})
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

  it("records created on insert and updated on change, never saved", () => {
    const sql = schemaOf([...BASE, "outbox"]);

    const letterhead = sql.slice(
      sql.indexOf(`"upsert_letterhead"(`),
      sql.indexOf(`"upsert_print_format"(`),
    );

    const format = sql.slice(
      sql.indexOf(`"upsert_print_format"(`),
      sql.indexOf(`"list_letterheads"(`),
    );

    expect(letterhead).toContain("'letterhead.updated'");
    expect(letterhead).toContain("'letterhead.created'");
    expect(letterhead.indexOf("'letterhead.updated'")).toBeLessThan(
      letterhead.indexOf("insert into"),
    );
    expect(format).toContain("'print_format.updated'");
    expect(format).toContain("'print_format.created'");
    expect(format.indexOf("'print_format.updated'")).toBeLessThan(
      format.indexOf("insert into"),
    );
    expect(sql).not.toContain(".saved'");
  });

  it("enables row level security on every table", () => {
    const sql = schemaOf();

    expect(sql.match(/enable row level security/g)?.length).toBe(3);
  });
});
