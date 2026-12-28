import type { AsyncResult } from "../../core/result.ts";
import type {
  WorkflowGraph,
  WorkflowGraphNode,
  WorkflowNodeKindInfo,
} from "./graph.ts";
import type {
  WorkflowDefinition,
  WorkflowEditor,
  WorkflowTrigger,
  WorkflowTriggerKind,
  WorkflowVersion,
} from "./types.ts";

import { dbError } from "../../core/errors.ts";
import { AsyncResult as Async, ok } from "../../core/result.ts";
import { validateGraph } from "./graph-validate.ts";

/** The group a starter shows under in a gallery. */
export type StarterWorkflowCategory =
  | "sales"
  | "billing"
  | "customers"
  | (string & Record<never, never>);

/**
 * A value a member picks when creating a workflow from a starter. `{{key}}` in
 * a node's `config` or `label` is replaced with it: a string that is only the
 * placeholder takes the value as is, a longer one gets it as text.
 */
export interface StarterWorkflowParameter {
  readonly key: string;
  readonly title: string;
  readonly description?: string;
  readonly type: "integer" | "text";
  readonly default: number | string;
  /** The smallest integer it takes. */
  readonly min?: number;
  /** The largest integer it takes. */
  readonly max?: number;
}

/** A trigger the created definition gets, disabled until you enable it. */
export interface StarterWorkflowTrigger {
  readonly kind: WorkflowTriggerKind;
  readonly config?: Readonly<Record<string, unknown>>;
}

/**
 * A ready-made workflow a member starts from: a graph with placeholders, the
 * triggers that start it and the record types it runs on.
 */
export interface StarterWorkflow {
  /**
   * Lowercase letters, digits and dashes; the created definition's default
   * slug.
   */
  readonly key: string;
  readonly title: string;
  readonly description: string;
  readonly category: StarterWorkflowCategory;
  readonly graph: WorkflowGraph;
  readonly triggers?: readonly StarterWorkflowTrigger[];
  readonly subjectTypes?: readonly string[];
  readonly parameters?: readonly StarterWorkflowParameter[];
}

export interface StarterCreateInput {
  /** The starter's `key`. */
  readonly starter: string;
  readonly tenant?: string;
  /**
   * Default: the starter's `key`. Creating the same slug again updates its
   * draft.
   */
  readonly slug?: string;
  /** Default: the starter's `title`. */
  readonly name?: string;
  /** Default: the starter's `description`. */
  readonly description?: string;
  /** Values for the starter's `parameters`; the others take their defaults. */
  readonly params?: Readonly<Record<string, number | string>>;
  /**
   * The app's step for each placeholder step the graph names, such as `{
   * "email.send": "mail.sendTemplate" }`. Steps left out keep their name.
   */
  readonly steps?: Readonly<Record<string, string>>;
}

export interface StarterCreated<F extends object = Record<never, never>> {
  readonly definition: WorkflowDefinition<F>;
  /** The open draft; publish it with `versions.publish`. */
  readonly version: WorkflowVersion;
  /** The definition's triggers from the starter, created disabled. */
  readonly triggers: readonly WorkflowTrigger[];
}

export interface WorkflowStarters<F extends object = Record<never, never>> {
  /** The starters, defaults first; `category` keeps one group. */
  list(input?: {
    readonly category?: StarterWorkflowCategory;
  }): AsyncResult<readonly StarterWorkflow[]>;
  /**
   * Creates (or updates) a definition from a starter: its draft graph with the
   * parameters filled in and the placeholder steps mapped, and its triggers,
   * disabled. The caller needs `workflow_editor.write`; nothing runs until the
   * draft is published and a trigger enabled.
   */
  create(input: StarterCreateInput): AsyncResult<StarterCreated<F>>;
}

const edge = (source: string, target: string, branch?: "true" | "false") => ({
  id: `${source}-${target}`,
  source,
  target,
  ...(branch === undefined ? {} : { branch }),
});

const days = (fallback: number): StarterWorkflowParameter => ({
  key: "days",
  title: "Days to wait",
  type: "integer",
  default: fallback,
  min: 1,
  max: 90,
});

const statusCheck: WorkflowGraphNode = {
  id: "check",
  kind: "step",
  label: "Read the record's status",
  step: "record.status",
};

/**
 * The starters every workflow editor offers unless `defaultStarters` is
 * `false`. Their step nodes name placeholder steps (`email.send`,
 * `notification.send`, `record.status`) that `starters.create` maps to the
 * app's own through `steps`.
 */
export const DEFAULT_STARTER_WORKFLOWS: readonly StarterWorkflow[] = [
  {
    key: "quote-follow-up",
    title: "Follow up on a sent quote",
    description:
      "Waits a few days after a quote is sent and emails the customer when it is still open.",
    category: "sales",
    subjectTypes: ["quote"],
    triggers: [{ kind: "event", config: { event: "quote.sent" } }],
    parameters: [days(3)],
    graph: {
      nodes: [
        { id: "start", kind: "trigger", label: "Quote sent" },
        { id: "wait", kind: "sleep", config: { duration: "{{days}}d" } },
        statusCheck,
        {
          id: "open",
          kind: "condition",
          label: "Still open",
          config: { path: "results.check.status", op: "equals", value: "sent" },
        },
        {
          id: "remind",
          kind: "step",
          label: "Email the customer",
          step: "email.send",
          config: { template: "quote-follow-up" },
        },
      ],
      edges: [
        edge("start", "wait"),
        edge("wait", "check"),
        edge("check", "open"),
        edge("open", "remind", "true"),
      ],
    },
  },
  {
    key: "unpaid-invoice-reminder",
    title: "Remind about an unpaid invoice",
    description:
      "Waits a set number of days after an invoice is issued and sends a reminder unless it is paid.",
    category: "billing",
    subjectTypes: ["invoice"],
    triggers: [{ kind: "event", config: { event: "invoice.issued" } }],
    parameters: [days(14)],
    graph: {
      nodes: [
        { id: "start", kind: "trigger", label: "Invoice issued" },
        { id: "wait", kind: "sleep", config: { duration: "{{days}}d" } },
        statusCheck,
        {
          id: "unpaid",
          kind: "condition",
          label: "Not paid yet",
          config: {
            path: "results.check.status",
            op: "notEquals",
            value: "paid",
          },
        },
        {
          id: "remind",
          kind: "step",
          label: "Email a reminder",
          step: "email.send",
          config: { template: "invoice-reminder" },
        },
      ],
      edges: [
        edge("start", "wait"),
        edge("wait", "check"),
        edge("check", "unpaid"),
        edge("unpaid", "remind", "true"),
      ],
    },
  },
  {
    key: "welcome-customer",
    title: "Welcome a new customer",
    description: "Emails a welcome message when a person is added.",
    category: "customers",
    subjectTypes: ["person"],
    triggers: [{ kind: "event", config: { event: "person.created" } }],
    graph: {
      nodes: [
        { id: "start", kind: "trigger", label: "Person added" },
        {
          id: "welcome",
          kind: "step",
          label: "Email a welcome",
          step: "email.send",
          config: { template: "welcome" },
        },
      ],
      edges: [edge("start", "welcome")],
    },
  },
  {
    key: "new-lead-owner",
    title: "Tell the owner about a new lead",
    description: "Notifies the deal's owner as soon as a new deal is created.",
    category: "sales",
    subjectTypes: ["deal"],
    triggers: [{ kind: "event", config: { event: "deal.created" } }],
    graph: {
      nodes: [
        { id: "start", kind: "trigger", label: "Deal created" },
        {
          id: "notify",
          kind: "step",
          label: "Notify the owner",
          step: "notification.send",
          config: { to: "owner", title: "New lead" },
        },
      ],
      edges: [edge("start", "notify")],
    },
  },
];

const PLACEHOLDER = /\{\{\s*([a-z][a-zA-Z0-9_]*)\s*\}\}/g;
const ONLY_PLACEHOLDER = /^\{\{\s*([a-z][a-zA-Z0-9_]*)\s*\}\}$/;
const STARTER_KEY = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

/**
 * The starters an editor offers: the defaults (unless `defaults` is `false`),
 * then the app's, where an app starter replaces a default with its key.
 */
export function starterList(
  starters: readonly StarterWorkflow[] = [],
  defaults = true,
): readonly StarterWorkflow[] {
  for (const starter of starters) {
    if (!STARTER_KEY.test(starter.key)) {
      throw new TypeError(
        `Starter workflow key "${starter.key}" must be lowercase letters, digits and dashes`,
      );
    }
  }

  const own = new Map(starters.map((starter) => [starter.key, starter]));
  const base = defaults ? DEFAULT_STARTER_WORKFLOWS : [];

  return [
    ...base.map((starter) => own.get(starter.key) ?? starter),
    ...starters.filter((starter) => !base.some((d) => d.key === starter.key)),
  ];
}

/** The parameter values, or the first problem with them. */
function paramsOf(
  starter: StarterWorkflow,
  given: Readonly<Record<string, number | string>>,
): Map<string, number | string> | string {
  const values = new Map<string, number | string>();
  const known = new Set((starter.parameters ?? []).map((p) => p.key));
  const unknown = Object.keys(given).find((key) => !known.has(key));

  if (unknown !== undefined) {
    return `Starter ${starter.key} has no parameter ${unknown}`;
  }

  for (const parameter of starter.parameters ?? []) {
    const value = given[parameter.key] ?? parameter.default;

    if (parameter.type === "text") {
      values.set(parameter.key, String(value));
      continue;
    }

    const number = typeof value === "number" ? value : Number(value);

    if (
      !Number.isInteger(number) ||
      number < (parameter.min ?? Number.MIN_SAFE_INTEGER) ||
      number > (parameter.max ?? Number.MAX_SAFE_INTEGER)
    ) {
      return `${parameter.title} must be a whole number from ${parameter.min ?? "any"} to ${parameter.max ?? "any"}`;
    }

    values.set(parameter.key, number);
  }

  return values;
}

function filled(value: unknown, params: Map<string, number | string>): unknown {
  if (typeof value === "string") {
    const only = ONLY_PLACEHOLDER.exec(value);

    if (only !== null && params.has(only[1] ?? "")) {
      return params.get(only[1] ?? "");
    }

    return value.replaceAll(PLACEHOLDER, (match, key: string) =>
      params.has(key) ? String(params.get(key)) : match,
    );
  }

  if (Array.isArray(value)) {
    return value.map((item) => filled(item, params));
  }

  if (typeof value === "object" && value !== null) {
    return Object.fromEntries(
      Object.entries(value).map(([key, item]) => [key, filled(item, params)]),
    );
  }

  return value;
}

/**
 * The starter's graph with `params` filled in and its placeholder steps renamed
 * through `steps`.
 */
export function starterGraph(
  starter: StarterWorkflow,
  params: Map<string, number | string>,
  steps: Readonly<Record<string, string>> = {},
): WorkflowGraph {
  return {
    nodes: starter.graph.nodes.map((node) => {
      const step =
        node.step === undefined ? undefined : (steps[node.step] ?? node.step);

      const label =
        node.label === undefined ? undefined : filled(node.label, params);

      return {
        ...node,
        ...(step === undefined ? {} : { step }),
        ...(typeof label === "string" ? { label } : {}),
        ...(node.config === undefined
          ? {}
          : {
              // SAFETY: filling placeholders keeps an object an object.
              config: filled(node.config, params) as Readonly<
                Record<string, unknown>
              >,
            }),
      };
    }),
    edges: starter.graph.edges,
  };
}

const sameTrigger = (
  existing: WorkflowTrigger,
  wanted: StarterWorkflowTrigger,
): boolean =>
  existing.kind === wanted.kind &&
  JSON.stringify(existing.config) === JSON.stringify(wanted.config ?? {});

/**
 * The `starters` group of a workflow editor. `editor` returns the finished
 * editor, so `definitions`, `versions` and `triggers` hooks run for what
 * `create` writes.
 */
export function workflowStarters<F extends object>(
  editor: () => Pick<
    WorkflowEditor<F>,
    "definitions" | "versions" | "triggers"
  >,
  options: {
    readonly starters?: readonly StarterWorkflow[];
    readonly defaultStarters?: boolean;
    readonly nodes?: readonly WorkflowNodeKindInfo[];
  },
): WorkflowStarters<F> {
  const all = starterList(options.starters, options.defaultStarters ?? true);

  return {
    list: (input = {}) =>
      Async.ok(
        input.category === undefined
          ? all
          : all.filter((starter) => starter.category === input.category),
      ),
    create: (input) => {
      const starter = all.find((known) => known.key === input.starter);

      if (starter === undefined) {
        return Async.err(
          dbError("not_found", `No starter workflow named ${input.starter}`),
        );
      }

      const params = paramsOf(starter, input.params ?? {});

      if (typeof params === "string") {
        return Async.err(dbError("invalid_input", params));
      }

      const graph = starterGraph(starter, params, input.steps);
      const problems = validateGraph(graph, { nodes: options.nodes ?? [] });

      if (problems.length > 0) {
        return Async.err(
          dbError("invalid_input", problems.join("; "), {
            hint: "WORKFLOW_STARTER_INVALID",
          }),
        );
      }

      const api = editor();

      return api.definitions
        .upsert({
          ...(input.tenant === undefined ? {} : { tenant: input.tenant }),
          slug: input.slug ?? starter.key,
          name: input.name ?? starter.title,
          description: input.description ?? starter.description,
          ...(starter.subjectTypes === undefined
            ? {}
            : { subjectTypes: starter.subjectTypes }),
        })
        .andThen((definition) =>
          api.versions
            .upsert({ definition: definition.id, graph })
            .andThen((version) =>
              api.triggers.list(definition.id).andThen(async (existing) => {
                const triggers: WorkflowTrigger[] = [];

                for (const wanted of starter.triggers ?? []) {
                  const found = existing.find((row) =>
                    sameTrigger(row, wanted),
                  );

                  if (found !== undefined) {
                    triggers.push(found);
                    continue;
                  }

                  const created = await api.triggers.upsert({
                    definition: definition.id,
                    kind: wanted.kind,
                    config: wanted.config ?? {},
                    enabled: false,
                  });

                  if (!created.ok) {
                    return created;
                  }

                  triggers.push(created.data);
                }

                return ok({ definition, version, triggers });
              }),
            ),
        );
    },
  };
}
