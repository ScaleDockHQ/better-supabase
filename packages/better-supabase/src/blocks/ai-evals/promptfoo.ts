import type { EvalRunConfig, ScorerDescription } from "./scorers.ts";

import { judgeProblem } from "./scorers.ts";

/**
 * A promptfoo provider with its sampling pinned, so a rerun or a second
 * provider samples the same way.
 */
export interface PromptfooProvider {
  /** The promptfoo provider id, such as `openai:gpt-4.1-mini`. */
  readonly id: string;
  readonly label?: string;
  readonly config: {
    readonly temperature?: number;
    readonly top_p?: number;
    readonly max_tokens?: number;
    readonly seed?: number;
  };
}

/** One promptfoo assertion. */
export interface PromptfooAssertion {
  readonly type: string;
  readonly value?: unknown;
  readonly threshold?: number;
  readonly metric?: string;
  /** The grader of a model-graded assertion, when it differs from the default. */
  readonly provider?: PromptfooProvider;
}

export interface PromptfooTest {
  readonly description?: string;
  readonly vars: Readonly<Record<string, string>>;
  readonly assert: readonly PromptfooAssertion[];
}

/** A promptfoo config as a plain object; write it with `JSON.stringify`. */
export interface PromptfooConfig {
  readonly description: string;
  readonly prompts: readonly string[];
  readonly providers: readonly PromptfooProvider[];
  /** The grader for model-graded assertions, at temperature 0. */
  readonly defaultTest?: {
    readonly options: { readonly provider: PromptfooProvider };
  };
  readonly tests: readonly PromptfooTest[];
}

export interface PromptfooItem {
  readonly id: string;
  readonly input: unknown;
  readonly expected?: unknown;
}

export interface PromptfooOptions {
  readonly description: string;
  /**
   * The prompt template, with `{{name}}` placeholders (the `prompts` block's
   * format).
   */
  readonly prompt: string;
  /** The promptfoo provider id, such as `openai:gpt-4.1-mini`. */
  readonly model: string;
  /** The sampling every provider is pinned to; pass the run's `config`. */
  readonly config?: EvalRunConfig;
  readonly scorers: readonly ScorerDescription[];
}

function providerOf(id: string, config: EvalRunConfig): PromptfooProvider {
  return {
    id,
    config: {
      ...(config.temperature === undefined
        ? {}
        : { temperature: config.temperature }),
      ...(config.topP === undefined ? {} : { top_p: config.topP }),
      ...(config.maxOutputTokens === undefined
        ? {}
        : { max_tokens: config.maxOutputTokens }),
      ...(config.seed === undefined ? {} : { seed: config.seed }),
    },
  };
}

/** A judge grades at temperature 0, so its verdict is repeatable. */
const graderOf = (model: string): PromptfooProvider =>
  providerOf(model, { temperature: 0 });

function varsOf(input: unknown): Record<string, string> {
  if (input !== null && typeof input === "object" && !Array.isArray(input)) {
    return Object.fromEntries(
      Object.entries(input).map(([key, value]) => [
        key,
        typeof value === "string" ? value : JSON.stringify(value),
      ]),
    );
  }

  return { input: typeof input === "string" ? input : JSON.stringify(input) };
}

function expectedOf(expected: unknown): unknown {
  return expected !== null &&
    typeof expected === "object" &&
    "output" in expected &&
    typeof expected.output === "string"
    ? expected.output
    : expected;
}

function assertionsOf(
  scorer: ScorerDescription,
  expected: unknown,
  grader: string | undefined,
): PromptfooAssertion[] {
  switch (scorer.kind) {
    case "exact_match": {
      const value = expectedOf(expected);

      if (value === undefined || value === null) {
        return [];
      }

      return typeof value === "string"
        ? [{ type: "equals", value, metric: scorer.name }]
        : [
            {
              type: "equals",
              value: JSON.stringify(value),
              metric: scorer.name,
            },
          ];
    }

    case "json_schema": {
      return [
        {
          type: "is-json",
          ...(scorer.jsonSchema ? { value: scorer.jsonSchema } : {}),
          metric: scorer.name,
        },
      ];
    }

    case "llm_judge": {
      return [
        {
          type: "llm-rubric",
          value: scorer.criteria ?? "",
          ...(scorer.threshold === undefined
            ? {}
            : { threshold: scorer.threshold }),
          metric: scorer.name,
          ...(scorer.judgeModel === undefined || scorer.judgeModel === grader
            ? {}
            : { provider: graderOf(scorer.judgeModel) }),
        },
      ];
    }

    default: {
      const unreachable: never = scorer.kind;

      return unreachable;
    }
  }
}

/**
 * A promptfoo config for a dataset: one test per item, the item's input as
 * variables and one assertion per scorer. Exact match needs an expected value
 * on the item and is left out of an item without one. The provider carries the
 * sampling in `config`, and the first `llm_judge` scorer's `judgeModel` grades
 * at temperature 0 as `defaultTest.options.provider`; another judge model goes
 * on its own assertion. It throws a `TypeError` for an `llm_judge` scorer
 * without a `judgeModel` or one that judges with the model under test.
 */
export function toPromptfooConfig(
  items: readonly PromptfooItem[],
  options: PromptfooOptions,
): PromptfooConfig {
  const problem = judgeProblem(options.model, options.scorers);

  if (problem !== undefined) {
    throw new TypeError(problem);
  }

  const grader = options.scorers.find(
    (scorer) => scorer.kind === "llm_judge",
  )?.judgeModel;

  return {
    description: options.description,
    prompts: [options.prompt],
    providers: [providerOf(options.model, options.config ?? {})],
    ...(grader === undefined
      ? {}
      : { defaultTest: { options: { provider: graderOf(grader) } } }),
    tests: items.map((item) => ({
      description: item.id,
      vars: varsOf(item.input),
      assert: options.scorers.flatMap((scorer) =>
        assertionsOf(scorer, item.expected, grader),
      ),
    })),
  };
}
