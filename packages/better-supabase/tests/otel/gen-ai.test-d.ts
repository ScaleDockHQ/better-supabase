import type { Telemetry } from "ai";

import { describe, expectTypeOf, it } from "vitest";

import type { Knowledge } from "../../src/blocks/knowledge/index.ts";
import type { GenAiTelemetry } from "../../src/otel/index.ts";

import { traceRetrieval } from "../../src/otel/index.ts";

describe("genAiTelemetry types", () => {
  it("is an AI SDK Telemetry integration without importing ai", () => {
    expectTypeOf<GenAiTelemetry>().toExtend<Telemetry>();
  });

  it("keeps the type of the knowledge client", () => {
    expectTypeOf(traceRetrieval<Knowledge>).returns.toEqualTypeOf<Knowledge>();
  });
});
