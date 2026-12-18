import type { HarnessV2 } from "@ai-sdk/harness";
import type { HarnessAgent } from "@ai-sdk/harness/agent";

import { expectTypeOf, test } from "vitest";

import type {
  HarnessRouteAgent,
  HarnessRouteSession,
} from "../../../src/ai-sdk/agents/harness.ts";
import type { SupabaseWorld } from "../../../src/workflow-sdk/world/index.ts";

type DurableAgent = HarnessAgent<HarnessV2>;

type AgentSession = Awaited<ReturnType<DurableAgent["createSession"]>>;

type AgentWorld = Extract<
  ConstructorParameters<typeof HarnessAgent<HarnessV2>>[0],
  { readonly id: string }
>["world"];

test("a durable HarnessAgent and its session satisfy the route's types", () => {
  expectTypeOf<AgentSession>().toExtend<HarnessRouteSession>();
  expectTypeOf<DurableAgent>().toExtend<HarnessRouteAgent<AgentSession>>();
});

test("the Supabase World is a durable HarnessAgent World", () => {
  expectTypeOf<SupabaseWorld>().toExtend<AgentWorld>();
});
