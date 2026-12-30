import type {
  WorkflowBuiltinNodeKind,
  WorkflowGraph,
  WorkflowGraphEdge,
  WorkflowGraphNode,
  WorkflowNodeKindInfo,
} from "./graph.ts";

import { branchesOn, validateGraph, waitsOn } from "./graph-validate.ts";
import {
  approved,
  conditionOf,
  durationMs,
  evaluateCondition,
  isBuiltinNodeKind,
  isGraphRecord,
  topologicalOrder,
} from "./graph.ts";

/** The record a run belongs to. */
export interface GraphSubject {
  readonly type: string;
  readonly id: string;
}

/** What a step node passes to the engine's step: plain data, so it serializes. */
export interface GraphStepCall {
  /** The node id, which `workflow_node_runs` keys on. */
  readonly node: string;
  /** The library step's name. */
  readonly step: string;
  readonly config: Readonly<Record<string, unknown>>;
  /** The trigger's input. */
  readonly input: unknown;
  /** The outputs of the nodes that ran before it, by node id. */
  readonly results: Readonly<Record<string, unknown>>;
  /** The run's key: the idempotency key it started with. */
  readonly runKey: string;
  /** The published version's id; pass it to `builder.versions.runAs`. */
  readonly version?: string;
  /** The tenant the run belongs to; pass it to `builder.versions.runAs` too. */
  readonly tenant?: string;
  readonly subject?: GraphSubject;
}

/**
 * What a node of an app's own kind (`defineNodeKind`) passes to the engine's
 * step: plain data, so it serializes.
 */
export interface GraphNodeCall extends Omit<GraphStepCall, "step"> {
  readonly kind: string;
  /**
   * Set on the second call of a waiting node (its kind sets `waits`): the first
   * call started the work and returned `output`, the run then paused until the
   * app resumed it with `payload`, and this call returns the node's final
   * output.
   */
  readonly resumed?: { readonly payload: unknown; readonly output: unknown };
}

/**
 * What an approval node passes to `GraphRuntime.requestApproval`: plain data,
 * so it serializes.
 */
export interface GraphApprovalCall {
  readonly node: string;
  /** The node's config, e.g. the approvals `action` to file the request under. */
  readonly config: Readonly<Record<string, unknown>>;
  readonly input: unknown;
  readonly results: Readonly<Record<string, unknown>>;
  readonly runKey: string;
  readonly version?: string;
  readonly tenant?: string;
  readonly subject?: GraphSubject;
}

/**
 * What a waiting node passes to `GraphRuntime.waitFor`: plain data, so it
 * serializes.
 */
export interface GraphWaitCall {
  readonly node: string;
  readonly kind: string;
  /** The hook token `nodeWaitToken` derives; the resume path wakes it. */
  readonly token: string;
  readonly runKey: string;
}

/** The prefix `nodeWaitToken` puts before the run key and node id. */
export const NODE_WAIT_PREFIX = "node-wait:";

/**
 * The hook token a waiting node (`waits: true` on its kind) pauses on: the
 * run's key and the node's id, so the code that completes the work (a task's
 * completion, a child run's end) can wake the run without storing the hook.
 */
export function nodeWaitToken(runKey: string, node: string): string {
  return `${NODE_WAIT_PREFIX}${runKey}:${node}`;
}

/** What the engine does for each kind of node. */
export interface GraphRuntime {
  readonly runKey: string;
  /** The published version's id (`GraphRunMeta.versionId`), passed to each step. */
  readonly version?: string;
  /** The run's tenant, passed to each step. */
  readonly tenant?: string;
  /**
   * The record the run belongs to: passed to each step, and conditions read it
   * as `subject`.
   */
  readonly subject?: GraphSubject;
  /** The trigger node the run starts at; required when the graph has several. */
  readonly triggerNode?: string;
  /**
   * Set for a test run: each step node returns its stub (by node id, else `{
   * stubbed: true }`) instead of calling `step`, sleeps are skipped, and an
   * approval node takes its stub as the decision (else approved).
   */
  readonly stubs?: Readonly<Record<string, unknown>>;
  /** The app's own node kinds (`defineNodeKind`) the graph may use. */
  readonly nodes?: readonly WorkflowNodeKindInfo[];
  step(call: GraphStepCall): PromiseLike<unknown>;
  /**
   * Runs a node of an app's own kind, as a step. A branching kind takes the
   * `true` branch when the output is truthy. Required when the graph has one.
   */
  node?(call: GraphNodeCall): PromiseLike<unknown>;
  sleep(ms: number): PromiseLike<unknown>;
  /**
   * Registers the hook of a waiting node and returns what resolves with the
   * resume payload (`createHook({ token })`). The executor calls it before the
   * node's step and awaits it after, so a resume that arrives while the step
   * runs is not missed. Required when the graph has a node whose kind `waits`;
   * a test run never calls it.
   */
  waitFor?(call: GraphWaitCall): PromiseLike<unknown>;
  /**
   * Files the approval request for an approval node and returns its id, which
   * becomes the hook token. Run it as a step that calls the approvals block's
   * `request`; `wakeOnApproval` resumes the run once an eligible approver
   * decides. A test run never calls it.
   */
  requestApproval(call: GraphApprovalCall): PromiseLike<string>;
  /** Waits for the approval hook with `token` and returns its payload. */
  approval(token: string, node: string): PromiseLike<unknown>;
}

const active = (
  edge: WorkflowGraphEdge,
  ran: ReadonlyMap<string, boolean>,
): boolean => {
  const outcome = ran.get(edge.source);

  if (outcome === undefined) {
    return false;
  }

  return edge.branch === undefined || String(outcome) === edge.branch;
};

/**
 * The run fields a graph run's meta carries (`GraphRunMeta` in
 * `workflow-sdk/builder`).
 */
export type GraphRunFields = Pick<
  GraphRuntime,
  "runKey" | "version" | "tenant" | "subject" | "triggerNode" | "stubs"
>;

/**
 * The runtime fields of a static executor's `meta`: spread them into the
 * runtime passed to `executeGraph`, so a run starts at its trigger node,
 * conditions read its subject, and a test run returns its stubs instead of
 * running steps.
 */
export function graphRunFields(meta: unknown): GraphRunFields {
  const record = isGraphRecord(meta) ? meta : {};

  const text = (key: string): string | undefined =>
    typeof record[key] === "string" ? record[key] : undefined;

  const subject = record["subject"];
  const stubs = record["stubs"];
  const version = text("versionId");
  const tenant = text("tenant");
  const triggerNode = text("triggerNode");

  return {
    runKey: text("runKey") ?? "",
    ...(version === undefined ? {} : { version }),
    ...(tenant === undefined ? {} : { tenant }),
    ...(isGraphRecord(subject)
      ? {
          subject: { type: String(subject["type"]), id: String(subject["id"]) },
        }
      : {}),
    ...(triggerNode === undefined ? {} : { triggerNode }),
    ...(record["mode"] === "test"
      ? { stubs: isGraphRecord(stubs) ? stubs : {} }
      : {}),
  };
}

/** A test run's stub for `node`, or `fallback` when it has none. */
function stubOf(
  stubs: Readonly<Record<string, unknown>>,
  node: string,
  fallback: unknown,
): unknown {
  return Object.hasOwn(stubs, node) ? stubs[node] : fallback;
}

/**
 * The trigger node a run starts at: `requested` when the graph has it, else the
 * graph's only trigger. Throws when neither picks one.
 */
export function startNodeOf(
  graph: WorkflowGraph,
  requested: string | undefined,
): string {
  const triggers = graph.nodes.filter((node) => node.kind === "trigger");

  const start =
    requested === undefined
      ? triggers.length === 1
        ? triggers[0]?.id
        : undefined
      : triggers.find((node) => node.id === requested)?.id;

  if (start === undefined) {
    throw new TypeError(
      "workflow-editor: pass the trigger node the run starts at, the id of one of the graph's trigger nodes",
    );
  }

  return start;
}

/**
 * Runs `graph` in dependency order from its start trigger
 * (`runtime.triggerNode`): a node runs when the trigger reaches it through
 * edges whose sources ran (and, from a condition or an approval, took the
 * edge's branch). Returns each node's output by id. It only calls `runtime`, so
 * it is deterministic and runs inside a `"use workflow"` function as the static
 * executor.
 */
export async function executeGraph(
  graph: WorkflowGraph,
  input: unknown,
  runtime: GraphRuntime,
): Promise<Record<string, unknown>> {
  const errors = validateGraph(graph, { nodes: runtime.nodes ?? [] });

  if (errors.length > 0) {
    throw new TypeError(`workflow-editor: ${errors.join("; ")}`);
  }

  const start = startNodeOf(graph, runtime.triggerNode);
  const order = topologicalOrder(graph) ?? [];
  const incoming = new Map<string, WorkflowGraphEdge[]>();

  for (const edge of graph.edges) {
    incoming.set(edge.target, [...(incoming.get(edge.target) ?? []), edge]);
  }

  const results: Record<string, unknown> = {};
  const ran = new Map<string, boolean>();

  for (const node of order) {
    if (node.kind === "trigger") {
      if (node.id !== start) {
        continue;
      }
    } else {
      const edges = incoming.get(node.id) ?? [];

      if (!edges.some((edge) => active(edge, ran))) {
        continue;
      }
    }

    const { output, outcome } = await runNode(node, input, results, runtime);
    results[node.id] = output;
    ran.set(node.id, outcome);
  }

  return results;
}

const extrasOf = (
  runtime: GraphRuntime,
): Pick<GraphStepCall, "version" | "tenant" | "subject"> => ({
  ...(runtime.version === undefined ? {} : { version: runtime.version }),
  ...(runtime.tenant === undefined ? {} : { tenant: runtime.tenant }),
  ...(runtime.subject === undefined ? {} : { subject: runtime.subject }),
});

interface NodeOutcome {
  readonly output: unknown;
  readonly outcome: boolean;
}

async function runCustomNode(
  node: WorkflowGraphNode,
  input: unknown,
  results: Readonly<Record<string, unknown>>,
  runtime: GraphRuntime,
): Promise<NodeOutcome> {
  let output: unknown;
  const kinds = new Map((runtime.nodes ?? []).map((info) => [info.kind, info]));

  if (runtime.stubs !== undefined) {
    output = stubOf(runtime.stubs, node.id, { stubbed: true });
  } else if (runtime.node === undefined) {
    throw new TypeError(
      `workflow-editor: pass node to the runtime to run node ${node.id} of kind ${node.kind}`,
    );
  } else if (waitsOn(node.kind, kinds)) {
    if (runtime.waitFor === undefined) {
      throw new TypeError(
        `workflow-editor: pass waitFor to the runtime to run node ${node.id} of kind ${node.kind}, which waits`,
      );
    }

    const waiting = runtime.waitFor({
      node: node.id,
      kind: node.kind,
      token: nodeWaitToken(runtime.runKey, node.id),
      runKey: runtime.runKey,
    });

    const started: unknown = await runtime.node({
      node: node.id,
      kind: node.kind,
      config: node.config ?? {},
      input,
      results: { ...results },
      runKey: runtime.runKey,
      ...extrasOf(runtime),
    });

    const payload = await waiting;

    output = await runtime.node({
      node: node.id,
      kind: node.kind,
      config: node.config ?? {},
      input,
      results: { ...results },
      runKey: runtime.runKey,
      ...extrasOf(runtime),
      resumed: { payload: payload ?? null, output: started ?? null },
    });
  } else {
    output = await runtime.node({
      node: node.id,
      kind: node.kind,
      config: node.config ?? {},
      input,
      results: { ...results },
      runKey: runtime.runKey,
      ...extrasOf(runtime),
    });
  }

  return {
    output: output ?? null,
    outcome: branchesOn(node.kind, kinds) ? Boolean(output) : true,
  };
}

async function runNode(
  node: WorkflowGraphNode,
  input: unknown,
  results: Readonly<Record<string, unknown>>,
  runtime: GraphRuntime,
): Promise<NodeOutcome> {
  return isBuiltinNodeKind(node.kind)
    ? runBuiltinNode(node, node.kind, input, results, runtime)
    : runCustomNode(node, input, results, runtime);
}

async function runBuiltinNode(
  node: WorkflowGraphNode,
  kind: WorkflowBuiltinNodeKind,
  input: unknown,
  results: Readonly<Record<string, unknown>>,
  runtime: GraphRuntime,
): Promise<NodeOutcome> {
  switch (kind) {
    case "trigger": {
      return { output: input, outcome: true };
    }

    case "step": {
      const output =
        runtime.stubs === undefined
          ? await runtime.step({
              node: node.id,
              step: node.step ?? "",
              config: node.config ?? {},
              input,
              results: { ...results },
              runKey: runtime.runKey,
              ...extrasOf(runtime),
            })
          : stubOf(runtime.stubs, node.id, { stubbed: true });

      return { output: output ?? null, outcome: true };
    }

    case "sleep": {
      if (runtime.stubs === undefined) {
        await runtime.sleep(durationMs(node.config?.["duration"]) ?? 0);
      }

      return { output: null, outcome: true };
    }

    case "approval": {
      if (runtime.stubs !== undefined) {
        const payload = stubOf(runtime.stubs, node.id, { approved: true });

        return { output: payload ?? null, outcome: approved(payload) };
      }

      const token = await runtime.requestApproval({
        node: node.id,
        config: node.config ?? {},
        input,
        results: { ...results },
        runKey: runtime.runKey,
        ...extrasOf(runtime),
      });

      const payload = await runtime.approval(token, node.id);

      return { output: payload ?? null, outcome: approved(payload) };
    }

    case "condition": {
      const condition = conditionOf(node);

      const outcome =
        condition !== undefined &&
        evaluateCondition(condition, {
          input,
          results,
          subject: runtime.subject,
        });

      return { output: outcome, outcome };
    }

    default: {
      const unknown: never = kind;
      throw new TypeError(
        `workflow-editor: unknown node kind ${String(unknown)}`,
      );
    }
  }
}
