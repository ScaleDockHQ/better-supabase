import { describe, expect, it } from "vitest";

import { createPartners } from "../../../src/blocks/partners/index.ts";

function recording() {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];

  return {
    calls,
    transport: {
      call(_schema: string, fn: string, args: Record<string, unknown>) {
        calls.push({ fn, args });

        return Promise.resolve(null);
      },
    },
  };
}

describe("partners block client", () => {
  it("maps each method to its database function and returns void", async () => {
    const { calls, transport } = recording();
    const partners = createPartners({ transport });

    await partners.assign({ tenant: "t", partner: "p" }).orThrow();
    await partners.detach("t").orThrow();
    await partners.disable("p").orThrow();
    await partners.disableMember({ partner: "p", user: "u" }).orThrow();

    expect(calls).toEqual([
      { fn: "assign_tenant_partner", args: { tenant: "t", partner: "p" } },
      { fn: "detach_tenant_partner", args: { tenant: "t" } },
      { fn: "disable_partner", args: { partner: "p" } },
      { fn: "disable_partner_member", args: { partner: "p", subject: "u" } },
    ]);
  });

  it("returns the database error as a result instead of throwing", async () => {
    const partners = createPartners({
      transport: { call: () => Promise.reject(new Error("denied")) },
    });

    const result = await partners.disable("p");

    expect(result.ok).toBe(false);
  });
});
