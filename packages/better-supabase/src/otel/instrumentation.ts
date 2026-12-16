import { SPEC_PINS } from "../core/spec-pins.ts";

/** The instrumentation scope of every better-supabase span and metric. */
export const INSTRUMENTATION_NAME = "better-supabase";

/** The schema URL of the GenAI conventions the `gen_ai.*` signals follow. */
export const GEN_AI_SCHEMA_URL: string = `https://opentelemetry.io/schemas/semconv-genai-dev/${SPEC_PINS.otelGenAi}-dev`;
