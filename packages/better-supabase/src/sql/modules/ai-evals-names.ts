import type { BlockSqlNames } from "../context.ts";

import { CALIBRATIONS, MONITOR_SCORES, MONITORS } from "./ai-evals-monitors.ts";

export const DATASETS = {
  id: "id",
  tenant: "tenant_id",
  name: "name",
  description: "description",
  createdAt: "created_at",
} as const;

export const ITEMS = {
  id: "id",
  dataset: "dataset_id",
  input: "input",
  expected: "expected",
  metadata: "metadata",
  sourceChat: "source_chat_id",
  sourceMessage: "source_message_id",
  split: "split",
  createdAt: "created_at",
} as const;

export const RUNS = {
  id: "id",
  dataset: "dataset_id",
  tenant: "tenant_id",
  promptName: "prompt_name",
  promptVersion: "prompt_version",
  model: "model",
  config: "config",
  scorers: "scorers",
  scorerHash: "scorer_hash",
  split: "split",
  status: "status",
  summary: "summary",
  createdAt: "created_at",
  finishedAt: "finished_at",
} as const;

export const RESULTS = {
  run: "run_id",
  item: "item_id",
  output: "output",
  scores: "scores",
  passed: "passed",
  error: "error",
  latencyMs: "latency_ms",
  createdAt: "created_at",
} as const;

export const AI_EVALS_NAMES: BlockSqlNames = {
  options: ["maxItems"],
  tables: {
    datasets: {
      name: "eval_datasets",
      columns: DATASETS,
      lifecycle: { tenant: "tenant" },
      app: {},
    },
    items: { name: "eval_items", columns: ITEMS, app: {} },
    runs: {
      name: "eval_runs",
      columns: RUNS,
      lifecycle: { tenant: "tenant" },
      app: {},
    },
    results: { name: "eval_results", columns: RESULTS, app: {} },
    calibrations: {
      name: "eval_calibrations",
      columns: CALIBRATIONS,
      lifecycle: { tenant: "tenant" },
      app: {},
    },
    monitors: {
      name: "eval_monitors",
      columns: MONITORS,
      lifecycle: { tenant: "tenant" },
      app: {},
    },
    monitorScores: {
      name: "eval_monitor_scores",
      columns: MONITOR_SCORES,
      app: {},
    },
  },
};
