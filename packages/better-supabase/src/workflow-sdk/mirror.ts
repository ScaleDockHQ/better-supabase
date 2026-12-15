import type {
  WorkflowPrincipalKind,
  WorkflowRunRecord,
  Workflows,
} from "../blocks/workflows/workflows.ts";
import type { Logger } from "../core/logger.ts";

import { consoleLogger } from "../core/logger.ts";
import { WORKFLOW_ATTRIBUTES } from "./attributes.ts";

/**
 * Where `startFor`'s `mirror` and `registerWorkflowLifecycle`'s `runs` copy
 * runs: the `workflows` module's runs from a service-role `createWorkflows`.
 * Apps on the Supabase World don't need it; its trigger copies every run.
 */
export type WorkflowRunMirror = Pick<Workflows["runs"], "record">;

/** The engine name the Supabase World's trigger records runs under. */
export const WORKFLOW_SDK_ENGINE = "workflow-sdk";

const PRINCIPAL_KINDS: ReadonlySet<string> = new Set<WorkflowPrincipalKind>([
  "user",
  "service_principal",
  "system",
  "external",
]);

/** The `bsb.*` attributes the record keeps in columns, not in `attributes`. */
const COLUMN_ATTRIBUTES: ReadonlySet<string> = new Set([
  WORKFLOW_ATTRIBUTES.tenant,
  WORKFLOW_ATTRIBUTES.actor,
  WORKFLOW_ATTRIBUTES.subject,
  WORKFLOW_ATTRIBUTES.principalKind,
  WORKFLOW_ATTRIBUTES.principal,
  WORKFLOW_ATTRIBUTES.mode,
  WORKFLOW_ATTRIBUTES.triggerNode,
]);

/**
 * The record of a run that just started, read from the attributes `startFor`
 * set, the way the Supabase World's trigger reads them.
 */
export function startedRunRecord(input: {
  readonly runId: string;
  readonly definition: string;
  readonly attributes: Readonly<Record<string, string>>;
}): WorkflowRunRecord {
  const { attributes } = input;

  const read = (name: string): string | undefined => {
    const value = attributes[name];

    return value === undefined || value === "" ? undefined : value;
  };

  const rest: Record<string, string> = {};

  for (const [name, value] of Object.entries(attributes)) {
    if (!COLUMN_ATTRIBUTES.has(name)) {
      rest[name] = value;
    }
  }

  const tenant = read(WORKFLOW_ATTRIBUTES.tenant);
  const actor = read(WORKFLOW_ATTRIBUTES.actor);
  const subject = read(WORKFLOW_ATTRIBUTES.subject);
  const slash = subject === undefined ? -1 : subject.indexOf("/");
  const kind = read(WORKFLOW_ATTRIBUTES.principalKind);
  const principal = read(WORKFLOW_ATTRIBUTES.principal);
  const triggerNode = read(WORKFLOW_ATTRIBUTES.triggerNode);

  return {
    engine: WORKFLOW_SDK_ENGINE,
    externalId: input.runId,
    definition: input.definition,
    status: "queued",
    attributes: rest,
    mode: attributes[WORKFLOW_ATTRIBUTES.mode] === "test" ? "test" : "live",
    ...(tenant === undefined ? {} : { tenant }),
    ...(actor === undefined ? {} : { actor }),
    ...(subject !== undefined && slash > 0 && slash < subject.length - 1
      ? {
          subject: {
            type: subject.slice(0, slash),
            id: subject.slice(slash + 1),
          },
        }
      : {}),
    ...(kind !== undefined && PRINCIPAL_KINDS.has(kind)
      ? {
          principal: {
            // SAFETY: checked against PRINCIPAL_KINDS above.
            kind: kind as WorkflowPrincipalKind,
            id: principal?.slice(0, 200),
          },
        }
      : {}),
    ...(triggerNode === undefined
      ? {}
      : { triggerNode: triggerNode.slice(0, 100) }),
  };
}

/**
 * Writes `record` through `mirror`, best effort: a failed write is logged and
 * dropped, so the mirror never changes a start or a run (invariant 5).
 */
export async function mirrorRun(
  mirror: WorkflowRunMirror,
  record: WorkflowRunRecord,
  logger: Logger = consoleLogger,
): Promise<void> {
  try {
    const result = await mirror.record(record);

    if (!result.ok) {
      logger.error("workflow run mirror write failed", { cause: result.error });
    }
  } catch (cause) {
    logger.error("workflow run mirror write threw", { cause });
  }
}
