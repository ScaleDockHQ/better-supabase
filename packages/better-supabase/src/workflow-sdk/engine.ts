import type { WorkflowPrincipalKind } from "../blocks/workflows/workflows.ts";

/** The engine name the Supabase World's trigger records runs under. */
export const WORKFLOW_SDK_ENGINE = "workflow-sdk";

/**
 * The principal kinds a run may name in `bsb.principal_kind`. The World's
 * trigger, the mirror and `runAs` all check against this one list.
 */
export const WORKFLOW_PRINCIPAL_KINDS: readonly WorkflowPrincipalKind[] = [
  "user",
  "service_principal",
  "system",
  "external",
];

export function isWorkflowPrincipalKind(
  value: unknown,
): value is WorkflowPrincipalKind {
  return WORKFLOW_PRINCIPAL_KINDS.some((kind) => kind === value);
}
