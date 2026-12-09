import { describe, expect, it } from "vitest";

import { createApprovals } from "../../../src/blocks/approvals/index.ts";

type Handler = (args: Record<string, unknown>) => unknown;

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Readonly<Record<string, unknown>>) {
      calls.push([fn, { ...args }]);
      const result = results[fn];

      if (result === undefined) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(
        typeof result === "function"
          ? (result as Handler)({ ...args })
          : result,
      );
    },
  };
}

const REQUEST = {
  id: "r1",
  organizationId: "o",
  subjectType: "invoice",
  subjectId: "i1",
  action: "pay",
  status: "pending",
  step: 0,
  steps: [],
  createdAt: "2026-10-01T00:00:00Z",
};

describe("approval links", () => {
  it("issues a link for an approver", async () => {
    const fake = transport({
      issue_approval_link: {
        id: "l1",
        token: "abc",
        requestId: "r1",
        decision: "rejected",
        expiresAt: "2026-10-04T00:00:00Z",
      },
    });

    const result = await createApprovals({
      transport: fake,
      tenant: "o",
    }).issueLink({
      id: "r1",
      approverId: "u2",
      decision: "rejected",
      expiresIn: "1 day",
    });

    expect(fake.calls[0]).toEqual([
      "issue_approval_link",
      {
        request_id: "r1",
        approver: "u2",
        decision: "rejected",
        expires_in: "1 day",
      },
    ]);
    expect(result.ok && result.data.token).toBe("abc");
    expect(result.ok && result.data.decision).toBe("rejected");
    expect(result.ok && result.data.expiresAt.toString()).toBe(
      "2026-10-04T00:00:00Z",
    );
  });

  it("proposes an approval and no expiry unless asked", async () => {
    const fake = transport({
      issue_approval_link: {
        id: "l1",
        token: "abc",
        requestId: "r1",
        decision: "approved",
        expiresAt: "2026-10-04T00:00:00Z",
      },
    });

    const result = await createApprovals({
      transport: fake,
      tenant: "o",
    }).issueLink({ id: "r1", approverId: "u2" });

    expect(fake.calls[0]?.[1]).toMatchObject({
      decision: "approved",
      expires_in: null,
    });
    expect(result.ok && result.data.decision).toBe("approved");
  });

  it("opens a link into the request, the decision and the step-up", async () => {
    const fake = transport({
      open_approval_link: {
        request: REQUEST,
        decision: "approved",
        expiresAt: "2026-10-04T00:00:00Z",
        stepUp: { required: true, mfa: true, within: "10 minutes" },
      },
    });

    const result = await createApprovals({
      transport: fake,
      tenant: "o",
    }).openLink("abc");

    expect(fake.calls[0]).toEqual(["open_approval_link", { token: "abc" }]);
    expect(result.ok && result.data.request.id).toBe("r1");
    expect(result.ok && result.data.link).toMatchObject({
      decision: "approved",
      stepUp: { required: true, mfa: true, within: "10 minutes" },
    });
  });

  it("reads a link without a step-up as not required", async () => {
    const fake = transport({
      open_approval_link: {
        request: REQUEST,
        decision: "rejected",
        expiresAt: "2026-10-04T00:00:00Z",
        stepUp: { required: false, mfa: false, within: "10 minutes" },
      },
    });

    const result = await createApprovals({
      transport: fake,
      tenant: "o",
    }).openLink("abc");

    expect(result.ok && result.data.link.stepUp.required).toBe(false);
    expect(result.ok && result.data.link.decision).toBe("rejected");
  });

  it("confirms a link with a comment", async () => {
    const fake = transport({
      confirm_approval_link: { ...REQUEST, status: "approved" },
    });

    const approvals = createApprovals({ transport: fake, tenant: "o" });
    const result = await approvals.confirmLink({ token: "abc", comment: "ok" });

    await approvals.confirmLink({ token: "abc" });

    expect(fake.calls[0]).toEqual([
      "confirm_approval_link",
      { token: "abc", comment: "ok" },
    ]);
    expect(fake.calls[1]?.[1]).toEqual({ token: "abc", comment: null });
    expect(result.ok && result.data.status).toBe("approved");
  });
});
