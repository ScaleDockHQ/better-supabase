import type {
  EvalComparison,
  EvalComparisonItem,
  EvalDataset,
  EvalDatasetSummary,
  EvalItem,
  EvalResult,
  EvalRun,
  EvalScore,
  EvalSplit,
  EvalSummary,
} from "./ai-evals.ts";
import type { EvalRunConfig, ScorerDescription } from "./scorers.ts";

import {
  instantOf,
  isRecord,
  nullableInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

export function datasetOf(value: unknown): EvalDataset {
  const row = recordOf(value, "eval_datasets");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    name: textOf(row["name"]),
    description: optionalText(row["description"]),
    createdAt: instantOf(row["created_at"]),
  };
}

export function datasetSummaryOf(value: unknown): EvalDatasetSummary {
  const row = recordOf(value, "list_eval_datasets");

  return {
    ...datasetOf(value),
    itemCount: Number(row["item_count"]),
    runCount: Number(row["run_count"]),
    lastRunAt: nullableInstant(row["last_run_at"]) ?? undefined,
  };
}

const splitOf = (value: unknown): EvalSplit =>
  value === "holdout" ? "holdout" : "main";

export function itemOf(value: unknown): EvalItem {
  const row = recordOf(value, "eval_items");
  const metadata = row["metadata"];

  return {
    id: textOf(row["id"]),
    datasetId: textOf(row["dataset_id"]),
    input: row["input"],
    expected: row["expected"] ?? undefined,
    metadata: isRecord(metadata) ? metadata : {},
    sourceChatId: optionalText(row["source_chat_id"]),
    sourceMessageId: optionalText(row["source_message_id"]),
    split: splitOf(row["split"]),
    createdAt: instantOf(row["created_at"]),
  };
}

function summaryOf(value: unknown): EvalSummary | undefined {
  if (!isRecord(value)) {
    return;
  }

  const scorers = isRecord(value["scorers"]) ? value["scorers"] : {};

  return {
    total: Number(value["total"] ?? 0),
    passed: Number(value["passed"] ?? 0),
    failed: Number(value["failed"] ?? 0),
    errored: Number(value["errored"] ?? 0),
    passRate: Number(value["passRate"] ?? 0),
    scorers: Object.fromEntries(
      Object.entries(scorers).flatMap(([name, entry]) =>
        isRecord(entry)
          ? [
              [
                name,
                {
                  avg: Number(entry["avg"] ?? 0),
                  passRate: Number(entry["passRate"] ?? 0),
                },
              ],
            ]
          : [],
      ),
    ),
  };
}

const EMPTY_SUMMARY: EvalSummary = {
  total: 0,
  passed: 0,
  failed: 0,
  errored: 0,
  passRate: 0,
  scorers: {},
};

export function describedOf(value: unknown): ScorerDescription[] {
  return Array.isArray(value)
    ? value.flatMap((entry): ScorerDescription[] => {
        if (!isRecord(entry)) {
          return [];
        }

        const kind = entry["kind"];

        if (
          kind !== "exact_match" &&
          kind !== "json_schema" &&
          kind !== "llm_judge"
        ) {
          return [];
        }

        const schema = entry["jsonSchema"];

        return [
          {
            name: textOf(entry["name"]),
            kind,
            ...(typeof entry["criteria"] === "string"
              ? { criteria: entry["criteria"] }
              : {}),
            ...(typeof entry["threshold"] === "number"
              ? { threshold: entry["threshold"] }
              : {}),
            ...(typeof entry["judgeModel"] === "string"
              ? { judgeModel: entry["judgeModel"] }
              : {}),
            ...(isRecord(schema) ? { jsonSchema: schema } : {}),
          },
        ];
      })
    : [];
}

function runConfigOf(value: unknown): EvalRunConfig {
  if (!isRecord(value)) {
    return {};
  }

  const number = (key: string): number | undefined => {
    const entry = value[key];

    return typeof entry === "number" ? entry : undefined;
  };

  const provider = value["provider"];
  const temperature = number("temperature");
  const topP = number("topP");
  const maxOutputTokens = number("maxOutputTokens");
  const seed = number("seed");

  return {
    ...(typeof provider === "string" ? { provider } : {}),
    ...(temperature === undefined ? {} : { temperature }),
    ...(topP === undefined ? {} : { topP }),
    ...(maxOutputTokens === undefined ? {} : { maxOutputTokens }),
    ...(seed === undefined ? {} : { seed }),
  };
}

export function runOf(value: unknown): EvalRun {
  const row = recordOf(value, "eval_runs");
  const status = row["status"];

  return {
    id: textOf(row["id"]),
    datasetId: textOf(row["dataset_id"]),
    organizationId: optionalText(row["tenant_id"]),
    promptName: textOf(row["prompt_name"]),
    promptVersion: Number(row["prompt_version"]),
    model: textOf(row["model"]),
    config: runConfigOf(row["config"]),
    scorers: describedOf(row["scorers"]),
    scorerHash: optionalText(row["scorer_hash"]),
    split: splitOf(row["split"]),
    status:
      status === "completed" || status === "failed" || status === "cancelled"
        ? status
        : "running",
    summary: summaryOf(row["summary"]),
    createdAt: instantOf(row["created_at"]),
    finishedAt: nullableInstant(row["finished_at"]) ?? undefined,
  };
}

export function scoresOf(value: unknown): Record<string, EvalScore> {
  if (!isRecord(value)) {
    return {};
  }

  return Object.fromEntries(
    Object.entries(value).flatMap(([name, entry]) =>
      isRecord(entry)
        ? [
            [
              name,
              {
                score: Number(entry["score"] ?? 0),
                passed: entry["passed"] === true,
                ...(typeof entry["reason"] === "string"
                  ? { reason: entry["reason"] }
                  : {}),
              },
            ],
          ]
        : [],
    ),
  );
}

export function resultOf(value: unknown): EvalResult {
  const row = recordOf(value, "eval_results");

  return {
    runId: textOf(row["run_id"]),
    itemId: textOf(row["item_id"]),
    output: optionalText(row["output"]),
    scores: scoresOf(row["scores"]),
    passed: row["passed"] === true,
    error: optionalText(row["error"]),
    latencyMs:
      typeof row["latency_ms"] === "number" ? row["latency_ms"] : undefined,
    createdAt: instantOf(row["created_at"]),
  };
}

function comparisonItemsOf(value: unknown, fn: string): EvalComparisonItem[] {
  return recordsOf(value, fn).map((row) => ({
    itemId: textOf(row["item_id"]),
    baseScore:
      row["base_score"] === null || row["base_score"] === undefined
        ? undefined
        : Number(row["base_score"]),
    candidateScore:
      row["candidate_score"] === null || row["candidate_score"] === undefined
        ? undefined
        : Number(row["candidate_score"]),
    ...(typeof row["base_output"] === "string"
      ? { baseOutput: row["base_output"] }
      : {}),
    ...(typeof row["candidate_output"] === "string"
      ? { candidateOutput: row["candidate_output"] }
      : {}),
  }));
}

export function comparisonOf(value: unknown): EvalComparison {
  const row = recordOf(value, "compare_eval_runs");

  return {
    base: summaryOf(row["base"]) ?? EMPTY_SUMMARY,
    candidate: summaryOf(row["candidate"]) ?? EMPTY_SUMMARY,
    passRateDelta: Number(row["pass_rate_delta"] ?? 0),
    regressions: comparisonItemsOf(row["regressions"], "compare_eval_runs"),
    improvements: comparisonItemsOf(row["improvements"], "compare_eval_runs"),
    unchanged: Number(row["unchanged"] ?? 0),
    missing: Number(row["missing"] ?? 0),
    mismatches: Array.isArray(row["mismatches"])
      ? row["mismatches"].filter(
          (entry): entry is string => typeof entry === "string",
        )
      : [],
  };
}
