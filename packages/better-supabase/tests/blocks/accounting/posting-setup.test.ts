import { describe, expect, it } from "vitest";

import { createAccounting } from "../../../src/blocks/accounting/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const ROW = {
  organizationId: "org-1",
  customerGroup: null,
  productGroup: "consulting",
  salesAccountId: "a1",
  salesDiscountAccountId: null,
  cogsAccountId: null,
  purchaseAccountId: null,
  createdAt: AT,
  updatedAt: AT,
};

describe("accounting posting setup", () => {
  it("saves a row and decodes it", async () => {
    const transport = fieldsTransport({
      upsert_accounting_posting_setup: () => ROW,
    });

    const result = await createAccounting({ transport }).savePostingSetup({
      organizationId: "org-1",
      input: { productGroup: "consulting", salesAccountId: "a1" },
    });

    expect(result.ok && result.data.productGroup).toBe("consulting");
    expect(result.ok && result.data.customerGroup).toBeUndefined();
    expect(transport.calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      customer_group: null,
      product_group: "consulting",
      sales_account_id: "a1",
    });
  });

  it("lists rows and gaps and resolves an account", async () => {
    const transport = fieldsTransport({
      list_accounting_posting_setup: () => [ROW],
      list_accounting_posting_gaps: () => [
        {
          productGroup: "travel",
          kind: "sales",
          uses: "3",
          firstSeenAt: AT,
          lastSeenAt: AT,
        },
      ],
      accounting_posting_account: () => null,
    });

    const accounting = createAccounting({ transport });
    const rows = await accounting.postingSetup("org-1");
    const gaps = await accounting.postingGaps("org-1");

    const account = await accounting.resolvePostingAccount({
      organizationId: "org-1",
      kind: "sales",
    });

    expect(rows.ok && rows.data).toHaveLength(1);
    expect(gaps.ok && gaps.data[0]?.uses).toBe(3n);
    expect(account.ok && account.data).toBeUndefined();
  });

  it("deletes a row by its groups", async () => {
    const transport = fieldsTransport({
      delete_accounting_posting_setup: () => ROW,
    });

    await createAccounting({ transport }).deletePostingSetup({
      organizationId: "org-1",
      productGroup: "consulting",
    });

    expect(transport.calls[0]?.[0]).toBe("delete_accounting_posting_setup");
  });
});
