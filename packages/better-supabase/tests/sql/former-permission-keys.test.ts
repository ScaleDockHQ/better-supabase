import { describe, expect, it } from "vitest";

import { FormerPermissionKeyError } from "../../src/config/index.ts";
import { modulePermissionKeys } from "../../src/sql/introspect.ts";
import { renderBlocks } from "../../src/sql/render.ts";

describe("former permission keys", () => {
  it("refuses an old action key and names the new one", () => {
    expect(() =>
      renderBlocks(["audit"], {
        modules: { audit: { permissions: { view: "audit.view" } } },
      }),
    ).toThrow(/permissions\.view: renamed to "read"/su);
  });

  it("throws FormerPermissionKeyError with a code a caller can test", () => {
    const thrown = (): unknown => {
      try {
        modulePermissionKeys(
          { audit: { permissions: { view: "audit.view" } } },
          ["audit"],
        );
      } catch (error) {
        return error;
      }

      return undefined;
    };

    const error = thrown();

    expect(error).toBeInstanceOf(FormerPermissionKeyError);
    expect(error).toMatchObject({
      code: "former_permission_key",
      key: "view",
      renamed: "read",
      path: "blocks.audit.permissions.view",
    });
  });

  it("accepts the new key", () => {
    expect(() =>
      renderBlocks(["audit"], {
        modules: { audit: { permissions: { read: "audit.read" } } },
      }),
    ).not.toThrow();
  });
});

describe("the removed uniqueNumber option", () => {
  it("is refused as an unknown option", () => {
    expect(() =>
      renderBlocks(["invoices"], {
        modules: { invoices: { options: { uniqueNumber: true } } },
      }),
    ).toThrow('unknown option "uniqueNumber"');
  });
});
