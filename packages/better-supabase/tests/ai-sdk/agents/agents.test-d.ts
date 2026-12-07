import { describe, expectTypeOf, it } from "vitest";

import type {
  AgentPermittedToolsOptions,
  AgentRuntimeOptions,
  AgentUntrustedCheck,
} from "../../../src/ai-sdk/agents/index.ts";
import type { ConnectToolsOptions } from "../../../src/ai-sdk/mcp/index.ts";

import {
  agentPermittedTools,
  authorizedToolOutcome,
} from "../../../src/ai-sdk/agents/index.ts";

describe("agent runtime options", () => {
  it("takes the AI SDK 7 settings", () => {
    expectTypeOf<AgentRuntimeOptions["toolApprovalSecret"]>().toEqualTypeOf<
      string | Uint8Array | undefined
    >();
    expectTypeOf<AgentRuntimeOptions>().toHaveProperty("prepareCall");
    expectTypeOf<AgentRuntimeOptions>().toHaveProperty("prepareStep");
    expectTypeOf<AgentRuntimeOptions>().toHaveProperty("compact");
    expectTypeOf<AgentRuntimeOptions>().toHaveProperty("authorizer");
    expectTypeOf<AgentRuntimeOptions>().toHaveProperty("context");
    expectTypeOf<AgentRuntimeOptions["untrusted"]>().toEqualTypeOf<
      AgentUntrustedCheck | undefined
    >();
    expectTypeOf(agentPermittedTools)
      .parameter(2)
      .toEqualTypeOf<AgentPermittedToolsOptions>();
    expectTypeOf(authorizedToolOutcome).returns.toEqualTypeOf<
      Promise<"granted" | "denied" | "approval-required">
    >();
    expectTypeOf<
      NonNullable<AgentRuntimeOptions["settings"]>["toolCallConcurrency"]
    >().toEqualTypeOf<number | undefined>();
  });

  it("takes MCP retries and the approval switch", () => {
    expectTypeOf<ConnectToolsOptions["maxRetries"]>().toEqualTypeOf<
      number | undefined
    >();
    expectTypeOf<ConnectToolsOptions["askUnlessReadOnly"]>().toEqualTypeOf<
      boolean | undefined
    >();
  });
});
