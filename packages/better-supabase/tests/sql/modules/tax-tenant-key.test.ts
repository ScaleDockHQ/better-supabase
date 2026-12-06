import { describe, expect, it } from "vitest";

import { moduleBody } from "../../../src/sql/index.ts";

describe("tax rates and codes", () => {
  const sql = moduleBody("tax")!;

  it("makes a code unique by id and tenant", () => {
    expect(sql).toContain('create unique index "tax_codes_id_tenant_key"');
    expect(sql).toContain('("id", "tenant_id");');
  });

  it("references the code together with the tenant", () => {
    expect(sql).toMatch(
      /constraint "tax_rates_tenant_code_fkey" foreign key \("tax_code_id", "tenant_id"\) references \S+ \("id", "tenant_id"\) on delete cascade/,
    );
  });
});
