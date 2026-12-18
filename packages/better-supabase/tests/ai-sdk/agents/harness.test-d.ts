import type { HarnessAgent } from "@ai-sdk/harness/agent";

import { expectTypeOf, test } from "vitest";

import type {
  HarnessRouteAgent,
  HarnessRouteSession,
} from "../../../src/ai-sdk/agents/harness.ts";
import type { SupabaseWorld } from "../../../src/workflow-sdk/world/index.ts";

// The root `@ai-sdk/harness` entry is a restricted import, so the V2 adapter
// type comes from the agent's own `harness` setting.
type HarnessV2 = Extract<
  ConstructorParameters<typeof HarnessAgent>[0]["harness"],
  { readonly specificationVersion: "harness-v2" }
>;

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
