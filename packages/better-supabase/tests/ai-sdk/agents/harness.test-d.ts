import type { HarnessAgent, HarnessAgentSession } from "@ai-sdk/harness/agent";

import { expectTypeOf, test } from "vitest";

import type {
  HarnessRouteAgent,
  HarnessRouteOptions,
  HarnessRouteSession,
} from "../../../src/ai-sdk/agents/harness.ts";

type AgentSandbox = Parameters<
  HarnessAgent["createSession"]
>[0]["sandboxSession"];

test("a HarnessAgent and its session satisfy the route's structural types", () => {
  expectTypeOf<HarnessAgentSession>().toExtend<HarnessRouteSession>();
  expectTypeOf<HarnessAgent>().toExtend<
    HarnessRouteAgent<HarnessAgentSession, AgentSandbox>
  >();
});

test("the route's sandbox returns what the agent's createSession takes", () => {
  expectTypeOf<
    HarnessRouteOptions<HarnessAgentSession, AgentSandbox>["sandbox"]
  >().returns.toEqualTypeOf<AgentSandbox | PromiseLike<AgentSandbox>>();
});
