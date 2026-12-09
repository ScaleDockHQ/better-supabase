import { describe, expect, it } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type { CatalogTable } from "../../../src/config/snapshot.ts";

import { pinnedToTenant, tenantPins } from "../../../src/cli/doctor/rls.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { withProvider } from "../../fixtures/authorization-provider.ts";

const context = (filters: Record<string, { keyArgument: number }>) =>
  ({
    config: resolveConfig(
      { auth: { authorization: withProvider({ permissionFilters: filters }) } },
      "/project",
    ),
  }) as DoctorContext;

const table = (check: string): CatalogTable =>
  // SAFETY: pinnedToTenant reads only rls and policies.
  ({
    rls: true,
    policies: [
      {
        name: "members write",
        command: "insert",
        roles: ["authenticated"],
        permissive: true,
        using: null,
        check,
      },
    ],
  }) as unknown as CatalogTable;

const pinned = (check: string, pins: ReturnType<typeof tenantPins>) =>
  pinnedToTenant(
    table(check),
    "organization_id",
    "insert",
    "authenticated",
    pins,
  );

// The forms Postgres stores: the array form 0.102 writes, and the scalar form.
const ARRAY =
  "(organization_id = ANY (ARRAY( SELECT acl.allowed_org_ids('customer.write'::text) AS allowed_org_ids)))";

const SCALAR =
  "(organization_id IN ( SELECT acl.allowed_org_ids('customer.write'::text) AS allowed_org_ids))";

describe("the provider's permission filters pin the tenant (BS213)", () => {
  const pins = tenantPins(
    context({ "acl.allowed_org_ids": { keyArgument: 0 } }),
  );

  it("reads the array form", () => {
    expect(pinned(ARRAY, pins)).toBe(true);
  });

  it("reads the scalar form", () => {
    expect(pinned(SCALAR, pins)).toBe(true);
  });

  it("takes the helper's schema from the provider, not a fixed one", () => {
    const other = tenantPins(
      context({ "authz.allowed_org_ids": { keyArgument: 0 } }),
    );

    expect(pinned(ARRAY, other)).toBe(false);
    expect(pinned(ARRAY.replace("acl.", "authz."), other)).toBe(true);
  });

  it("does not pin a filter on another column", () => {
    expect(pinned(ARRAY.replace("organization_id", "owner_id"), pins)).toBe(
      false,
    );
  });
});

describe("the provider's tenant id sets pin the tenant for BS213 only", () => {
  const config = {
    config: resolveConfig(
      {
        auth: {
          authorization: withProvider({
            tenantIdSets: {
              "acl.allowed_org_ids": { args: "text", idType: "uuid" },
            },
          }),
        },
      },
      "/project",
    ),
  } as DoctorContext;

  it("pins both policy forms for BS213", () => {
    const pins = tenantPins(config, true);

    expect(pinned(ARRAY, pins)).toBe(true);
    expect(pinned(SCALAR, pins)).toBe(true);
  });

  it("does not pin for the share checks", () => {
    const pins = tenantPins(config);

    expect(pinned(ARRAY, pins)).toBe(false);
    expect(pinned(SCALAR, pins)).toBe(false);
  });
});
