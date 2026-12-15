import { describe, expect, it, vi } from "vitest";

import type { DecisionEvent } from "../../../src/core/decision.ts";

import {
  auditDecisionOf,
  decisionAuditSink,
} from "../../../src/blocks/audit/index.ts";
import { AsyncResult, ok } from "../../../src/core/result.ts";

const denied: DecisionEvent = {
  principal: "user-1",
  actor: { kind: "agent", id: "agent-7", clientId: "cli" },
  permission: "invoices.send",
  outcome: "denied",
  reason: "missing-permission",
  tool: "send_invoice",
  requestId: "req-1",
};

describe("auditDecisionOf", () => {
  it("records who called which tool, for whom and how it ended", () => {
    expect(
      auditDecisionOf(denied, { source: "cli", organizationId: () => "org-1" }),
    ).toStrictEqual({
      eventType: "tool.denied",
      category: "ai",
      outcome: "denied",
      source: "cli",
      targetType: "tool",
      record: "send_invoice",
      actorId: "user-1",
      actorKind: "agent",
      actorLabel: "agent-7",
      requestId: "req-1",
      organizationId: "org-1",
      metadata: {
        tool: "send_invoice",
        permission: "invoices.send",
        reason: "missing-permission",
        clientId: "cli",
      },
    });
  });

  it("leaves out what an anonymous or public call lacks", () => {
    expect(
      auditDecisionOf({
        principal: undefined,
        actor: undefined,
        permission: undefined,
        outcome: "approval-required",
        tool: "search",
      }),
    ).toStrictEqual({
      eventType: "tool.approval_required",
      category: "ai",
      outcome: "pending",
      source: "mcp",
      targetType: "tool",
      record: "search",
      metadata: { tool: "search" },
    });
    expect(
      auditDecisionOf({
        ...denied,
        actor: { kind: "oauth-client", id: "app" },
        outcome: "granted",
      }),
    ).toMatchObject({ outcome: "success", metadata: { tool: "send_invoice" } });
  });
});

describe("decisionAuditSink", () => {
  it("writes each decision through record", async () => {
    const record = vi.fn(() => AsyncResult.from(async () => ok("entry-1")));

    await decisionAuditSink(record)(denied);

    expect(record).toHaveBeenCalledWith(
      expect.objectContaining({ eventType: "tool.denied", source: "mcp" }),
    );
  });
});
