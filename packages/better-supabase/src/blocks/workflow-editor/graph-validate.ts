import type {
  WorkflowBuiltinNodeKind,
  WorkflowGraphEdge,
  WorkflowGraphNode,
  WorkflowNodeKindInfo,
} from "./graph.ts";

import {
  conditionOf,
  durationMs,
  isBuiltinNodeKind,
  isGraphRecord,
  nodeOf,
  topologicalOrder,
} from "./graph.ts";

/**
 * Node ids reach generated source and SQL; `validate_workflow_graph` uses the
 * same pattern.
 */
const NODE_ID = /^[A-Za-z0-9_-]{1,100}$/;

const BRANCHING: ReadonlySet<string> = new Set(["condition", "approval"]);

export interface ValidateGraphOptions {
  /**
   * The step library's names: every step node must use one (`publish` checks it
   * again in SQL).
   */
  readonly steps?: Iterable<string>;
  /**
   * The app's own node kinds (`defineNodeKind`); a node of a kind that is
   * neither built in nor here is an error.
   */
  readonly nodes?: Iterable<WorkflowNodeKindInfo>;
}

/** Whether a node of `kind` waits, given the app's own kinds. */
export function waitsOn(
  kind: string,
  nodes: ReadonlyMap<string, WorkflowNodeKindInfo>,
): boolean {
  return nodes.get(kind)?.waits === true;
}

/** Whether a node of `kind` branches, given the app's own kinds. */
export function branchesOn(
  kind: string,
  nodes: ReadonlyMap<string, WorkflowNodeKindInfo>,
): boolean {
  return BRANCHING.has(kind) || nodes.get(kind)?.branches === true;
}

function builtinErrors(
  node: WorkflowGraphNode,
  kind: WorkflowBuiltinNodeKind,
  library: ReadonlySet<string> | undefined,
): readonly string[] {
  const { id } = node;

  switch (kind) {
    case "trigger":
    case "approval": {
      return [];
    }

    case "step": {
      if (typeof node.step !== "string" || node.step.length === 0) {
        return [`Node ${id} names no step`];
      }

      return library !== undefined && !library.has(node.step)
        ? [
            `Node ${id} uses step ${node.step}, which is not in the step library`,
          ]
        : [];
    }

    case "sleep": {
      return durationMs(node.config?.["duration"]) === undefined
        ? [`Node ${id} has no valid duration`]
        : [];
    }

    case "condition": {
      return conditionOf(node) === undefined
        ? [`Node ${id} has no valid condition`]
        : [];
    }

    default: {
      const unknown: never = kind;

      return [`Node ${id} has an unknown kind ${String(unknown)}`];
    }
  }
}

/**
 * Problems that keep `graph` from running, as messages; empty when it can.
 * `options.steps` checks step nodes against the library and `options.nodes`
 * lists the app's own node kinds.
 */
export function validateGraph(
  graph: unknown,
  options: ValidateGraphOptions = {},
): readonly string[] {
  if (
    !isGraphRecord(graph) ||
    !Array.isArray(graph["nodes"]) ||
    !Array.isArray(graph["edges"])
  ) {
    return ["A graph has a nodes array and an edges array"];
  }

  const errors: string[] = [];

  const library =
    options.steps === undefined ? undefined : new Set(options.steps);

  const kinds = new Map(
    [...(options.nodes ?? [])].map((info) => [info.kind, info]),
  );

  const nodes = new Map<string, WorkflowGraphNode>();
  let triggers = 0;

  for (const value of graph["nodes"]) {
    const id: unknown = isGraphRecord(value) ? value["id"] : undefined;

    if (!isGraphRecord(value) || typeof id !== "string" || !NODE_ID.test(id)) {
      errors.push(
        "Every node has an id of 1 to 100 letters, digits, underscores or hyphens",
      );
      continue;
    }

    if (nodes.has(id)) {
      errors.push(`Node ${id} appears twice`);
    }

    const node = nodeOf(value);

    if (node === undefined) {
      errors.push(`Node ${id} has an unknown kind`);
      continue;
    }

    nodes.set(id, node);

    if (isBuiltinNodeKind(node.kind)) {
      triggers += node.kind === "trigger" ? 1 : 0;
      errors.push(...builtinErrors(node, node.kind, library));
      continue;
    }

    const custom = kinds.get(node.kind);

    if (custom === undefined) {
      errors.push(`Node ${id} has an unknown kind`);
    } else {
      errors.push(...(custom.validate?.(node) ?? []));
    }
  }

  if (triggers === 0) {
    errors.push("A graph has at least one trigger node");
  }

  const edgeIds = new Set<string>();
  const edges: WorkflowGraphEdge[] = [];

  for (const value of graph["edges"]) {
    const id =
      isGraphRecord(value) && typeof value["id"] === "string"
        ? value["id"]
        : "?";

    if (
      !isGraphRecord(value) ||
      typeof value["source"] !== "string" ||
      typeof value["target"] !== "string" ||
      !nodes.has(value["source"]) ||
      !nodes.has(value["target"])
    ) {
      errors.push(`Edge ${id} joins a node that does not exist`);
      continue;
    }

    if (edgeIds.has(id)) {
      errors.push(`Edge ${id} appears twice`);
    }

    edgeIds.add(id);
    const source = nodes.get(value["source"]);
    const target = nodes.get(value["target"]);
    const branch = value["branch"];

    if (branch !== undefined) {
      if (branch !== "true" && branch !== "false") {
        errors.push(`Edge ${id} has a branch other than "true" or "false"`);
      } else if (source !== undefined && !branchesOn(source.kind, kinds)) {
        errors.push(`Edge ${id} branches from a ${source.kind} node`);
      }
    }

    if (target?.kind === "trigger") {
      errors.push(`Edge ${id} leads into the trigger node`);
    }

    edges.push({ id, source: value["source"], target: value["target"] });
  }

  if (
    errors.length === 0 &&
    topologicalOrder({ nodes: [...nodes.values()], edges }) === undefined
  ) {
    errors.push("The graph has a cycle");
  }

  return errors;
}
