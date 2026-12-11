import { describe, expect, it } from "vitest";

import { createApprovals } from "../../../src/blocks/approvals/index.ts";

function transport(result: unknown) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Readonly<Record<string, unknown>>) {
      calls.push([fn, { ...args }]);

      return Promise.resolve(result);
    },
  };
}

describe("approvals policyTest", () => {
  it("sends the probes and parses the findings", async () => {
    const fake = transport([
      {
        kind: "no_eligible_approver",
        probe: "huge",
        step: 1,
        slot: "approvers",
        detail: "nobody can decide this step",
      },
      {
        kind: "delegation_cycle",
        requestId: "r1",
        detail: "a delegation leads back",
      },
      {
        kind: "expired_delegation",
        requestId: "r2",
        userId: "u1",
        detail: "expired",
      },
      { kind: "something_new", detail: "ignored" },
    ]);

    const approvals = createApprovals({ transport: fake, tenant: "o" });

    const findings = await approvals
      .policyTest({
        subjectType: "invoice",
        action: "send",
        probes: [{ label: "huge", payload: { amount: 20_000 } }],
      })
      .orThrow();

    expect(fake.calls[0]).toEqual([
      "approvals_policy_test",
      {
        tenant: "o",
        subject_type: "invoice",
        action: "send",
        probes: [{ label: "huge", payload: { amount: 20_000 } }],
      },
    ]);
    expect(findings).toHaveLength(3);
    expect(findings[0]).toEqual({
      kind: "no_eligible_approver",
      probe: "huge",
      step: 1,
      slot: "approvers",
      detail: "nobody can decide this step",
    });
    expect(findings[1]).toMatchObject({ requestId: "r1" });
    expect(findings[2]).toMatchObject({ userIds: ["u1"] });
  });

  it("tries the empty payload when no probes are given", async () => {
    const fake = transport([]);

    const findings = await createApprovals({ transport: fake, tenant: "o" })
      .policyTest({ subjectType: "invoice", action: "send" })
      .orThrow();

    expect(findings).toEqual([]);
    expect(fake.calls[0]?.[1]).toMatchObject({ probes: null });
  });
});
