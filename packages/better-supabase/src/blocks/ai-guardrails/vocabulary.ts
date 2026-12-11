/**
 * The points a check runs at: the user's message (`input`), the model's answer
 * (`output`), the arguments the model sends a tool (`tool_input`), what a tool
 * returns (`tool_output`) and retrieved context (`retrieval`). Injection
 * heuristics run on the stages that carry untrusted text into the context:
 * `input`, `tool_output` and `retrieval`.
 */
export const GUARDRAIL_STAGES = [
  "input",
  "output",
  "tool_input",
  "tool_output",
  "retrieval",
] as const;

export type GuardrailStage = (typeof GUARDRAIL_STAGES)[number];

/**
 * The outcome of a check, from least to most restrictive: `allow` (nothing
 * found), `flag` (reasons found and logged, the text passes), `redact` (the
 * text passes rewritten) and `block`.
 */
export const GUARDRAIL_OUTCOMES = ["allow", "flag", "redact", "block"] as const;

export type GuardrailDecision = (typeof GUARDRAIL_OUTCOMES)[number];

/** The stages whose text the injection heuristics read. */
export const INJECTION_STAGES: ReadonlySet<GuardrailStage> = new Set([
  "input",
  "tool_output",
  "retrieval",
]);

export const isGuardrailStage = (value: unknown): value is GuardrailStage =>
  GUARDRAIL_STAGES.some((stage) => stage === value);

export const isGuardrailDecision = (
  value: unknown,
): value is GuardrailDecision =>
  GUARDRAIL_OUTCOMES.some((outcome) => outcome === value);
