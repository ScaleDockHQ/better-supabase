import type { OperationTable } from "../../core/operations.ts";

import {
  OPERATION_PREFIXES,
  operationPermission,
} from "../../core/operations.ts";

/**
 * The steps the provider's `workflow.node.<step>` operations name, with their
 * permission.
 */
export function nodeOperationsOf(
  operations: OperationTable | undefined,
): Readonly<Record<string, string>> {
  const steps: Record<string, string> = {};

  for (const name of Object.keys(operations ?? {})) {
    if (!name.startsWith(OPERATION_PREFIXES.workflowNode)) {
      continue;
    }

    const permission = operationPermission(operations, name);
    const step = name.slice(OPERATION_PREFIXES.workflowNode.length);

    if (permission !== undefined && step !== "") {
      steps[step] = permission;
    }
  }

  return steps;
}

/**
 * The permission of each operation the provider names outside the tool and node
 * prefixes.
 */
export function operationKeysOf(
  operations: OperationTable | undefined,
): Readonly<Record<string, string>> {
  const prefixes = Object.values(OPERATION_PREFIXES);
  const keys: Record<string, string> = {};

  for (const name of Object.keys(operations ?? {})) {
    if (prefixes.some((prefix) => name.startsWith(prefix))) {
      continue;
    }

    const permission = operationPermission(operations, name);

    if (permission !== undefined) {
      keys[name] = permission;
    }
  }

  return keys;
}
