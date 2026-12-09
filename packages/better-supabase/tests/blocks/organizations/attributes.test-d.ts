import * as v from "valibot";
import { describe, expectTypeOf, it } from "vitest";

import type { OrganizationAttributesOf } from "../../../src/blocks/organizations/organizations.ts";
import type { BlockTransport } from "../../../src/core/block-transport.ts";

import { createOrganizations } from "../../../src/blocks/organizations/organizations.ts";

declare const transport: BlockTransport;

describe("organization attributes", () => {
  it("takes only name, slug and the fields schema's keys when fields is set", () => {
    const organizations = createOrganizations({
      transport,
      fields: v.object({ plan: v.string() }),
    });

    void organizations.update({
      organizationId: "o",
      attributes: { name: "Acme", plan: "pro" },
    });
    void organizations.update({
      organizationId: "o",
      // @ts-expect-error -- checkout_auto_print is not a configured attribute
      attributes: { checkout_auto_print: true },
    });

    expectTypeOf<OrganizationAttributesOf<{ plan: string }>>().toEqualTypeOf<
      { readonly name?: string; readonly slug?: string } & Partial<{
        plan: string;
      }>
    >();
  });

  it("takes any key without a fields schema", () => {
    const organizations = createOrganizations({ transport });

    void organizations.update({
      organizationId: "o",
      attributes: { checkout_auto_print: true },
    });
  });
});
