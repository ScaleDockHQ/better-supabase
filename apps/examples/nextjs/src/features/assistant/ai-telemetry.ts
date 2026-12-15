import type { Usage } from "better-supabase/blocks/usage";

import "server-only";
import { registerTelemetry } from "ai";
import { meterTelemetry } from "better-supabase/ai-sdk";
import { generatedOptions } from "better-supabase/blocks";
import { rpcTransport } from "better-supabase/blocks/organizations";
import { createUsage } from "better-supabase/blocks/usage";
import { genAiTelemetry } from "better-supabase/otel";

import { blockConfig } from "@/lib/supabase/blocks.config";
import { bsbShell as bsb } from "@/lib/supabase/server-shell";

let registered = false;

/** The usage block as the service role, for the AI meters and the budget. */
export const aiUsage = (): Usage =>
  createUsage({
    ...generatedOptions(blockConfig.usage),
    transport: rpcTransport(bsb.admin().$client, {
      schema: blockConfig.usage.api,
    }),
  });

/**
 * Meters every model call's tokens on the tenant's usage meters
 * (`ai.input_tokens`, `ai.output_tokens`) and its cost on `ai.cost`, keyed by
 * the `org:` gateway tag the assistant sets, and traces it with the GenAI
 * conventions. Prompts and answers stay out of the spans. Without an
 * OpenTelemetry SDK nothing is recorded. Runs once per process, from
 * `instrumentation.ts`.
 */
export function registerAiTelemetry(): void {
  if (registered) {
    return;
  }

  registered = true;
  registerTelemetry(
    meterTelemetry({
      usage: aiUsage(),
      onError: (error) => {
        console.error(`AI usage was not recorded: ${error.message}`);
      },
    }),
    genAiTelemetry(),
  );
}
