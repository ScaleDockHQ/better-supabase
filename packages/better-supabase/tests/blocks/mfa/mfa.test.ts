import { describe, expect, it } from "vitest";

import type { BlockTransport } from "../../../src/core/block-transport.ts";

import { createMfa } from "../../../src/blocks/mfa/index.ts";

const row = (extra: object = {}): Record<string, unknown> => ({
  tenant_id: "org-1",
  required_aal: "aal2",
  phishing_resistant: true,
  require_sso: true,
  satisfied: true,
  updated_at: "2026-12-15T09:00:00.123456Z",
  ...extra,
});

function answering(value: unknown): {
  transport: BlockTransport;
  calls: [string, Record<string, unknown>][];
} {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call: (_schema, fn, args) => {
        calls.push([fn, { ...args }]);

        return Promise.resolve(value);
      },
    },
  };
}

describe("the mfa client", () => {
  it("reads the sign-in policy of an organization", async () => {
    const { transport, calls } = answering(row());

    const policy = await createMfa({ transport })
      .signInPolicy("org-1")
      .orThrow();

    expect(policy).toMatchObject({
      organizationId: "org-1",
      requiredAal: "aal2",
      phishingResistant: true,
      requireSso: true,
      satisfied: true,
    });
    expect(policy?.updatedAt?.toString()).toBe("2026-12-15T09:00:00.123456Z");
    expect(calls).toEqual([["sign_in_policy", { tenant: "org-1" }]]);
  });

  it("reads the defaults of an organization without a policy", async () => {
    const { transport } = answering({
      tenant_id: "org-1",
      required_aal: "aal1",
    });

    expect(
      await createMfa({ transport }).signInPolicy("org-1").orThrow(),
    ).toEqual({
      organizationId: "org-1",
      requiredAal: "aal1",
      phishingResistant: false,
      requireSso: false,
      satisfied: false,
      updatedAt: undefined,
    });
  });

  it("answers undefined to a caller outside the organization", async () => {
    const { transport } = answering(null);

    expect(
      await createMfa({ transport }).signInPolicy("org-1").orThrow(),
    ).toBeUndefined();
  });

  it("sends null for an option the caller leaves out", async () => {
    const { transport, calls } = answering(row());

    await createMfa({ transport })
      .updateSignInPolicy({ organizationId: "org-1" })
      .orThrow();

    expect(calls).toEqual([
      [
        "update_sign_in_policy",
        {
          tenant: "org-1",
          required_aal: null,
          phishing_resistant: null,
          require_sso: null,
          expected_version: null,
        },
      ],
    ]);
  });

  it("sends the updatedAt it read back at full precision", async () => {
    const { transport, calls } = answering(row());

    const mfa = createMfa({
      transport,
      logger: {
        debug: () => undefined,
        info: () => undefined,
        warn: () => undefined,
        error: () => undefined,
      },
    });

    const read = await mfa.signInPolicy("org-1").orThrow();

    await mfa
      .updateSignInPolicy({
        organizationId: "org-1",
        requiredAal: "aal1",
        phishingResistant: false,
        requireSso: false,
        expectedVersion: read?.updatedAt,
      })
      .orThrow();

    expect(calls[1]?.[1]).toEqual({
      tenant: "org-1",
      required_aal: "aal1",
      phishing_resistant: false,
      require_sso: false,
      expected_version: "2026-12-15T09:00:00.123456Z",
    });
  });
});
