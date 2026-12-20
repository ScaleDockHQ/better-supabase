import { describe, expect, it } from "vitest";

import { claimPaths } from "../../src/config/index.ts";
import { DEFAULT_CLAIMS, claimAt, claimsOf } from "../../src/core/claims.ts";

describe("claimsOf", () => {
  it("returns the defaults without configured claims", () => {
    expect(claimsOf(undefined)).toBe(DEFAULT_CLAIMS);
    expect(claimsOf({})).toBe(DEFAULT_CLAIMS);
  });

  it("merges the configured names once per schema", () => {
    const meta = { claims: { tenant: "org_id" } };
    const claims = claimsOf(meta);

    expect(claims).toEqual({ ...DEFAULT_CLAIMS, tenant: "org_id" });
    expect(claimsOf(meta)).toBe(claims);
  });
});

describe("claimPaths", () => {
  it("resolves every claim an adapter reads, with defaults", () => {
    expect(claimPaths()).toEqual({
      tenant: ["tenant_id", "app_metadata.tenant_id"],
      features: "features",
      memberships: "memberships",
      scope: "tenant",
      permissions: "permissions",
      permissionsTruncated: "permissions_truncated",
    });
    expect(claimPaths({ tenant: "org_id", memberships: "orgs" })).toMatchObject(
      { tenant: ["org_id", "app_metadata.org_id"], memberships: "orgs" },
    );
    expect(claimPaths({ permissions: "perms" })).toMatchObject({
      permissions: "perms",
      permissionsTruncated: "perms_truncated",
    });
  });
});

describe("claimAt", () => {
  it("reads dotted paths beyond the segment cache", () => {
    const claims = { a: { b: "x" } };

    for (let index = 0; index < 300; index += 1) {
      expect(claimAt(claims, `missing${String(index)}.b`)).toBeUndefined();
    }

    expect(claimAt(claims, "a.b")).toBe("x");
    expect(claimAt(claims, "a.b")).toBe("x");
  });
});
