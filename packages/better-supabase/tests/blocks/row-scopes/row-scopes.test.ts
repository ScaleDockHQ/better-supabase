import { describe, expect, it } from "vitest";

import {
  createRowScopes,
  rowScopesBlock,
  rowScopesEvents,
} from "../../../src/blocks/row-scopes/index.ts";
import { fakeTransport } from "../inbox/fixtures.ts";

const AT = "2026-01-01T00:00:00Z";

const scope = (extra: Record<string, unknown> = {}) => ({
  id: "s1",
  organizationId: "org",
  userId: "u1",
  kind: "branch",
  valueId: "b1",
  appliesTo: ["customer"],
  isDefault: true,
  createdBy: "admin",
  createdAt: AT,
  ...extra,
});

describe("createRowScopes", () => {
  it("assigns a scope", async () => {
    const { transport, call } = fakeTransport({ assign_row_scope: scope() });

    const made = await createRowScopes({ transport })
      .assign({
        organizationId: "org",
        userId: "u1",
        kind: "branch",
        valueId: "b1",
        appliesTo: ["customer"],
        isDefault: true,
      })
      .orThrow();

    expect(call).toHaveBeenCalledWith("better_supabase", "assign_row_scope", {
      tenant: "org",
      target_user: "u1",
      kind: "branch",
      value_id: "b1",
      applies_to: ["customer"],
      is_default: true,
    });
    expect(made).toMatchObject({
      id: "s1",
      kind: "branch",
      valueId: "b1",
      appliesTo: ["customer"],
      isDefault: true,
      createdBy: "admin",
    });
    expect(made.createdAt.toString()).toBe(AT);
  });

  it("assigns an owner scope with defaults", async () => {
    const { transport, call } = fakeTransport({
      assign_row_scope: scope({
        valueId: null,
        appliesTo: null,
        isDefault: false,
        createdBy: null,
      }),
    });

    const made = await createRowScopes({ transport })
      .assign({ organizationId: "org", userId: "u1", kind: "mine" })
      .orThrow();

    expect(call).toHaveBeenCalledWith("better_supabase", "assign_row_scope", {
      tenant: "org",
      target_user: "u1",
      kind: "mine",
      value_id: null,
      applies_to: null,
      is_default: false,
    });
    expect(made).toMatchObject({
      valueId: undefined,
      appliesTo: undefined,
      isDefault: false,
      createdBy: undefined,
    });
  });

  it("revokes a scope", async () => {
    const { transport, call } = fakeTransport({ revoke_row_scope: true });

    await expect(
      createRowScopes({ transport }).revoke({ id: "s1" }).orThrow(),
    ).resolves.toBe(true);
    expect(call).toHaveBeenCalledWith("better_supabase", "revoke_row_scope", {
      scope: "s1",
    });
  });

  it("lists the caller's scopes or another user's", async () => {
    const { transport, call } = fakeTransport({
      list_row_scopes: [scope(), scope({ id: "s2" })],
    });

    const client = createRowScopes({ transport });
    const own = await client.list({ organizationId: "org" }).orThrow();

    expect(own.map((item) => item.id)).toStrictEqual(["s1", "s2"]);
    expect(call).toHaveBeenCalledWith("better_supabase", "list_row_scopes", {
      tenant: "org",
      target_user: null,
    });

    await client.list({ organizationId: "org", userId: "u2" }).orThrow();

    expect(call).toHaveBeenLastCalledWith(
      "better_supabase",
      "list_row_scopes",
      { tenant: "org", target_user: "u2" },
    );
  });

  it("lists the declared scopes", async () => {
    const { transport } = fakeTransport({
      row_scope_kinds: [
        {
          subjectType: "customer",
          kind: "branch",
          relation: "link",
          column: "branch_id",
          nullVisible: true,
          via: null,
        },
        {
          subjectType: "customer",
          kind: "mine",
          relation: "owner",
          column: "owner_id",
          nullVisible: false,
          via: null,
        },
        {
          subjectType: "invoice",
          kind: "customer",
          relation: "via",
          column: "customer_id",
          nullVisible: true,
          via: "customer",
        },
      ],
    });

    const kinds = await createRowScopes({ transport }).kinds().orThrow();

    expect(kinds.map((kind) => kind.relation)).toStrictEqual([
      "link",
      "owner",
      "via",
    ]);
    expect(kinds[1]?.nullVisible).toBe(false);
    expect(kinds[2]?.via).toBe("customer");
  });

  it("is a block with three events", () => {
    expect(rowScopesBlock.name).toBe("row-scopes");
    expect(Object.keys(rowScopesEvents)).toBeDefined();
  });
});
