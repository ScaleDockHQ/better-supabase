import type { ToolSet } from "ai";

import { jsonSchema, tool } from "ai";
import { describe, expect, it } from "vitest";

import type { DecisionEvent } from "../../../src/core/decision.ts";

import {
  agentToolApproval,
  composedApproval,
} from "../../../src/ai-sdk/agents/approval.ts";
import { agentRunContext } from "../../../src/ai-sdk/agents/authorization.ts";

const tools: ToolSet = {
  read: tool({
    description: "Reads a record.",
    inputSchema: jsonSchema({ type: "object" }),
  }),
  write: tool({
    description: "Writes a record.",
    inputSchema: jsonSchema({ type: "object" }),
  }),
};

const run = agentRunContext(
  { id: "a1", organizationId: "o1" },
  { userId: "u1", organizationId: "o1" },
  ["read", "write"],
);

type ApprovalCall = Parameters<ReturnType<typeof composedApproval>>[0];

// SAFETY: the composed check reads the tool call only.
const call = (toolName: string): ApprovalCall =>
  ({ toolCall: { toolCallId: "t1", toolName, input: {} } }) as ApprovalCall;

function checks(
  over: Partial<Parameters<typeof composedApproval>[0]> = {},
): Parameters<typeof composedApproval>[0] & { events: DecisionEvent[] } {
  const events: DecisionEvent[] = [];

  return {
    actor: undefined,
    approve: undefined,
    ask: {},
    authorizeTool: () => true,
    authorizer: undefined,
    context: undefined,
    untrusted: undefined,
    operation: (name) => ({ operation: name, permission: false }),
    run,
    onDecision: (event) => {
      events.push(event);
    },
    events,
    ...over,
  };
}

describe("agentToolApproval", () => {
  it("asks for the tenant's ask tools only", () => {
    expect(agentToolApproval(tools, { write: "ask", gone: "ask" })).toEqual({
      write: "user-approval",
    });
    expect(agentToolApproval(tools)).toEqual({});
  });
});

describe("composedApproval", () => {
  it("lets the stricter answer of the app and the ask tools win", async () => {
    const asked = checks({
      ask: { write: "user-approval" },
      approve: async () => "approved" as const,
    });

    const approve = composedApproval(asked);

    expect(await approve(call("write"))).toBe("user-approval");
    expect(await approve(call("read"))).toBe("approved");
    expect(asked.events.map((event) => event.outcome)).toEqual([
      "approval-required",
      "granted",
    ]);

    const denied = checks({
      ask: { write: "user-approval" },
      approve: async () => ({ type: "denied", reason: "No." }),
    });

    expect(await composedApproval(denied)(call("write"))).toEqual({
      type: "denied",
      reason: "No.",
    });
    expect(denied.events).toEqual([
      expect.objectContaining({ outcome: "denied", reason: "No." }),
    ]);
  });

  it("denies a call whose approval check throws or whose permission is refused", async () => {
    const thrown = checks({
      approve: async () => {
        throw new Error("down");
      },
    });

    expect(await composedApproval(thrown)(call("read"))).toEqual({
      type: "denied",
      reason: "The tool approval check failed",
    });

    const refused = checks({
      authorizeTool: () => false,
      operation: (name) => ({ operation: name, permission: "records.read" }),
    });

    expect(await composedApproval(refused)(call("read"))).toEqual({
      type: "denied",
      reason: "The caller may not use this tool",
    });
  });

  it("denies a permissioned tool when nothing checks permissions", async () => {
    const unchecked = checks({
      authorizeTool: undefined,
      operation: (name) => ({ operation: name, permission: "records.write" }),
    });

    expect(await composedApproval(unchecked)(call("write"))).toEqual({
      type: "denied",
      reason:
        "Tool execution requires an authorizer, authorizeTool, or an explicit public permission",
    });
    expect(unchecked.events).toEqual([
      expect.objectContaining({
        outcome: "denied",
        permission: "records.write",
        tool: "write",
      }),
    ]);
  });
});
