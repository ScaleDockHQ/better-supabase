import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AiAccessOption } from "../ai-access.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type {
  CalibrationRequirement,
  EvalCalibrations,
  EvalMonitors,
} from "./monitors.ts";
import type { PromptfooConfig } from "./promptfoo.ts";
import type {
  EvalRunConfig,
  EvalScorer,
  ScorerDescription,
} from "./scorers.ts";

import { pageRowsOf } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { pageCursorKeys } from "../../core/cursor.ts";
import { entityList, foundOrNotFound } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { accessDenied, accessOf } from "../ai-access.ts";
import { applyTemporal, blockCall, recordsOf } from "../shared.ts";
import { datasetListSurface, runListSurface } from "./lists.ts";
import { monitorClient, scopedMonitors } from "./monitors.ts";
import { toPromptfooConfig } from "./promptfoo.ts";
import {
  comparisonOf,
  datasetOf,
  datasetSummaryOf,
  itemOf,
  resultOf,
  runOf,
} from "./rows.ts";
import { described, judgeProblem } from "./scorers.ts";

export type EvalRunStatus = "running" | "completed" | "failed" | "cancelled";

/**
 * The part of a dataset an item or a run belongs to. Tune the prompt on `main`,
 * and run `holdout` once before you ship, because a score on cases the prompt
 * was tuned on says little about new ones.
 */
export type EvalSplit = "main" | "holdout";

export interface EvalDataset {
  readonly id: string;
  readonly organizationId: string | undefined;
  readonly name: string;
  readonly description: string | undefined;
  readonly createdAt: Temporal.Instant;
}

/** A dataset with how much it holds, from `datasets.list`. */
export interface EvalDatasetSummary extends EvalDataset {
  readonly itemCount: number;
  readonly runCount: number;
  /** When the latest run started; `undefined` for a dataset never run. */
  readonly lastRunAt: Temporal.Instant | undefined;
}

export interface EvalItem {
  readonly id: string;
  readonly datasetId: string;
  readonly input: unknown;
  readonly expected: unknown;
  readonly metadata: Readonly<Record<string, unknown>>;
  /** The ai-chat chat and message an item was taken from. */
  readonly sourceChatId: string | undefined;
  readonly sourceMessageId: string | undefined;
  readonly split: EvalSplit;
  readonly createdAt: Temporal.Instant;
}

/** An item to add: an input and, when known, the expected output. */
export interface EvalItemInput {
  readonly input: unknown;
  readonly expected?: unknown;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** Default `main`. */
  readonly split?: EvalSplit;
}

/** The score one scorer gave one item. */
export interface EvalScore {
  readonly score: number;
  readonly passed: boolean;
  readonly reason?: string;
}

export interface EvalSummary {
  readonly total: number;
  readonly passed: number;
  readonly failed: number;
  readonly errored: number;
  readonly passRate: number;
  readonly scorers: Readonly<
    Record<string, { readonly avg: number; readonly passRate: number }>
  >;
}

export interface EvalRun {
  readonly id: string;
  readonly datasetId: string;
  readonly organizationId: string | undefined;
  /** The `prompts` block's name and version the run used. */
  readonly promptName: string;
  readonly promptVersion: number;
  readonly model: string;
  /** The provider and sampling the run used; `{}` for a run saved without. */
  readonly config: EvalRunConfig;
  readonly scorers: readonly ScorerDescription[];
  /**
   * A hash of the scorer descriptions, so a compare can tell whether two runs
   * were graded the same way; `undefined` for a run saved before it existed.
   */
  readonly scorerHash: string | undefined;
  /** The items the run covers; `main` unless it was created with `holdout`. */
  readonly split: EvalSplit;
  readonly status: EvalRunStatus;
  readonly summary: EvalSummary | undefined;
  readonly createdAt: Temporal.Instant;
  readonly finishedAt: Temporal.Instant | undefined;
}

export interface EvalResult {
  readonly runId: string;
  readonly itemId: string;
  readonly output: string | undefined;
  readonly scores: Readonly<Record<string, EvalScore>>;
  readonly passed: boolean;
  readonly error: string | undefined;
  readonly latencyMs: number | undefined;
  readonly createdAt: Temporal.Instant;
}

export interface EvalComparisonItem {
  readonly itemId: string;
  readonly baseScore: number | undefined;
  readonly candidateScore: number | undefined;
  readonly baseOutput?: string | undefined;
  readonly candidateOutput?: string | undefined;
}

/** The difference between two runs of one dataset. */
export interface EvalComparison {
  readonly base: EvalSummary;
  readonly candidate: EvalSummary;
  /** Candidate pass rate minus base pass rate; negative is a regression. */
  readonly passRateDelta: number;
  /** Items the base run passed and the candidate did not. */
  readonly regressions: readonly EvalComparisonItem[];
  readonly improvements: readonly EvalComparisonItem[];
  readonly unchanged: number;
  /** Items only one of the runs has a result for. */
  readonly missing: number;
  /**
   * What differs between the runs besides the model and provider: any of
   * `temperature`, `topP`, `maxOutputTokens`, `seed`, `split` and `scorers`.
   * Empty when the runs compare like for like; non-empty only with
   * `allowMismatch`.
   */
  readonly mismatches: readonly string[];
}

export interface AiEvalsOptions extends BlockTemporalOptions {
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<AiEvals>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /** Calls as the service role: items and outputs can hold user content. */
  readonly transport: BlockTransport;
  /**
   * The caller these calls act for, or `"trusted"` for server code that serves
   * no user. Required: without it every method fails with `forbidden`
   * (`AI_ACCESS_REQUIRED`). With an `AiAccess`, every method fails with
   * `forbidden` unless the caller has an organization and the permission, and a
   * dataset or run of another organization (or of none) reads as `not_found`.
   */
  readonly access?: AiAccessOption;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`. Default `better_supabase`.
   */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
}

export interface EvalExportOptions {
  /** The prompt template to test; read it with the `prompts` block. */
  readonly prompt: string;
  /** The promptfoo provider id, such as `openai:gpt-4.1-mini`. */
  readonly model: string;
  /** The sampling the provider is pinned to; pass the run's `config`. */
  readonly config?: EvalRunConfig;
  readonly scorers: readonly (EvalScorer | ScorerDescription)[];
  readonly description?: string;
  /** The items to export. Default `main`, so held-out cases stay held out. */
  readonly split?: EvalSplit;
}

export interface AiEvals {
  readonly datasets: {
    /** Creates a dataset, or returns the one with that name. */
    create(
      input: { name: string } & {
        readonly organizationId?: string;
        readonly description?: string;
      },
    ): AsyncResult<EvalDataset>;
    /** The dataset, or a `not_found` error. */
    getDataset(datasetId: string): AsyncResult<EvalDataset>;
    /**
     * One keyset page of an organization's datasets (the system's without one),
     * by name, with item and run counts. `filters` takes `id` as a list; `q`
     * searches the name.
     */
    page(
      options?: PageOptions & TenantOption,
    ): AsyncResult<ListPage<EvalDatasetSummary>>;
    /** Datasets have no facet, so this reads an empty list. */
    facets(
      options?: FacetOptions & TenantOption,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many datasets match the page's filters. */
    count(options?: CountOptions & TenantOption): AsyncResult<Count>;
    /**
     * One page of an organization's datasets (the system's without one), in
     * name order, with item and run counts. `limit` defaults to 50 and is
     * capped at 200; pass `nextCursor` as `after`.
     *
     * A capped convenience; `page` pages by keyset (ADR 1077).
     */
    list(options?: {
      readonly organizationId?: string;
      readonly limit?: number;
      /** The previous page's opaque `nextCursor`. */
      readonly after?: string;
    }): AsyncResult<ListPage<EvalDatasetSummary>>;
  };
  readonly items: {
    /** Adds items and returns how many. */
    add(input: {
      datasetId: string;
      items: readonly EvalItemInput[];
    }): AsyncResult<number>;
    /**
     * Copies rated ai-chat replies into the dataset (needs the `ai-chat`
     * block): the user message is the input, and a thumbs up keeps the reply as
     * the expected output. Replies already in the dataset are skipped. Returns
     * how many were added.
     */
    addFromFeedback(
      input: { datasetId: string } & {
        /** Default `-1`: the replies users rated down. */
        readonly rating?: -1 | 1;
        readonly since?: Temporal.Instant;
        readonly limit?: number;
      },
    ): AsyncResult<number>;
    /**
     * Items in id order. `pendingRun` reads the items of that run's split that
     * it has no result for yet.
     */
    list(
      input: { datasetId: string } & {
        readonly pendingRun?: string;
        readonly after?: string;
        readonly limit?: number;
      },
    ): AsyncResult<readonly EvalItem[]>;
  };
  readonly runs: {
    /**
     * Starts a run against a prompt version and model. `config` records the
     * provider and sampling. An `llm_judge` scorer without a `judgeModel`, or
     * one that judges with `model`, is an `invalid_input` error.
     * `requireCalibration` also refuses an `llm_judge` scorer whose latest
     * calibration is below it (`AI_EVAL_JUDGE_UNCALIBRATED`).
     */
    create(
      input: { datasetId: string } & {
        readonly promptName: string;
        readonly promptVersion: number;
        readonly model: string;
        readonly config?: EvalRunConfig;
        readonly scorers?: readonly (EvalScorer | ScorerDescription)[];
        /** The items to run. Default `main`. */
        readonly split?: EvalSplit;
        readonly requireCalibration?: CalibrationRequirement;
      },
    ): AsyncResult<EvalRun>;
    /** The run, or a `not_found` error. */
    getRun(runId: string): AsyncResult<EvalRun>;
    /**
     * One keyset page of an organization's runs (the system's without one),
     * newest first. `filters` takes `datasetId`, `status`, `model` and
     * `promptName` as lists; `q` searches the prompt name and the model.
     */
    page(options?: PageOptions & TenantOption): AsyncResult<ListPage<EvalRun>>;
    /** The values of the `status`, `model` and `promptName` facets. */
    facets(
      options?: FacetOptions & TenantOption,
    ): AsyncResult<readonly FacetResult[]>;
    /** How many runs match the page's filters. */
    count(options?: CountOptions & TenantOption): AsyncResult<Count>;
    /**
     * The runs of a dataset, newest first.
     *
     * A capped convenience; `page` with `filters: { datasetId: [id] }` pages by
     * keyset (ADR 1077).
     */
    list(
      input: { datasetId: string } & { readonly limit?: number },
    ): AsyncResult<readonly EvalRun[]>;
    /**
     * Stores one item's output and scores; a repeat replaces the earlier
     * result.
     */
    record(input: {
      runId: string;
      itemId: string;
      result: {
        readonly output?: string;
        readonly scores?: Readonly<Record<string, EvalScore>>;
        readonly error?: string;
        readonly latencyMs?: number;
      };
    }): AsyncResult<EvalResult>;
    results(
      input: { runId: string } & {
        readonly onlyFailed?: boolean;
        readonly after?: string;
        readonly limit?: number;
      },
    ): AsyncResult<readonly EvalResult[]>;
    /** Closes the run and stores its summary. */
    finish(input: {
      runId: string;
      status?: Exclude<EvalRunStatus, "running"> | undefined;
    }): AsyncResult<EvalRun>;
    /**
     * Compares two runs of one dataset. `scoreDrop` also counts an item as
     * regressed when its average score fell by more than that. Runs whose
     * sampling or scorers differ are refused with the hint
     * `AI_EVAL_RUN_MISMATCH` unless `allowMismatch` is true; the result's
     * `mismatches` names the differences.
     */
    compare(
      input: { baseRunId: string; candidateRunId: string } & {
        readonly scoreDrop?: number;
        readonly allowMismatch?: boolean;
      },
    ): AsyncResult<EvalComparison>;
  };
  readonly calibrations: EvalCalibrations;
  readonly monitors: EvalMonitors;
  /**
   * A promptfoo config (JSON) with one test per item of the dataset, so the
   * same dataset runs in `promptfoo eval`.
   */
  exportPromptfoo(
    input: { datasetId: string } & EvalExportOptions,
  ): AsyncResult<PromptfooConfig>;
}

/** The page size `exportPromptfoo` reads items in; the module caps pages at 1000. */
const EXPORT_PAGE = 500;

/**
 * Evaluation datasets and runs in Postgres, read and written as the service
 * role. Scoring happens in your code (see the scorers and `createEvalJob`); the
 * database keeps the items, the results and the comparison.
 */
export function createAiEvals(options: AiEvalsOptions): AiEvals {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const datasetPages = entityList<EvalDatasetSummary>({
    entity: "eval_dataset",
    surface: datasetListSurface,
    call,
    tenant: (organizationId) => AsyncResult.ok(organizationId),
    fn: "page_eval_datasets",
    rowOf: (row) => datasetSummaryOf(row),
  });

  const runPages = entityList<EvalRun>({
    entity: "eval_run",
    surface: runListSurface,
    call,
    tenant: (organizationId) => AsyncResult.ok(organizationId),
    fn: "page_eval_runs",
    rowOf: runOf,
  });

  const client: AiEvals = {
    datasets: {
      page: datasetPages.page,
      facets: datasetPages.facets,
      count: datasetPages.count,
      getDataset: (datasetId) =>
        call("get_eval_dataset", { dataset: datasetId }, (value) =>
          value === null || value === undefined ? undefined : datasetOf(value),
        ).andThen((row) => foundOrNotFound("eval_dataset", row, datasetId)),
      create: ({ name, ...createOptions }) =>
        call(
          "create_eval_dataset",
          {
            name,
            tenant: createOptions.organizationId,
            description: createOptions.description,
          },
          datasetOf,
        ),
      list: (listOptions = {}) => {
        const after = pageCursorKeys(listOptions.after);

        return after.ok
          ? call(
              "list_eval_datasets",
              {
                tenant: listOptions.organizationId,
                after: after.data?.[0],
                max_rows: listOptions.limit,
              },
              (value) => {
                const page = pageRowsOf(value, "list_eval_datasets");

                return { ...page, items: page.items.map(datasetSummaryOf) };
              },
            )
          : AsyncResult.err(after.error);
      },
    },
    items: {
      add: ({ datasetId, items }) =>
        call(
          "create_eval_items",
          {
            dataset: datasetId,
            items: items.map((item) => ({
              input: item.input,
              expected: item.expected,
              metadata: item.metadata ?? {},
              ...(item.split === undefined ? {} : { split: item.split }),
            })),
          },
          Number,
        ),
      addFromFeedback: ({ datasetId, ...feedbackOptions }) =>
        call(
          "create_eval_items_from_feedback",
          {
            dataset: datasetId,
            rating: feedbackOptions.rating ?? -1,
            since: feedbackOptions.since?.toString(),
            max_rows: feedbackOptions.limit,
          },
          Number,
        ),
      list: ({ datasetId, ...listOptions }) =>
        call(
          "list_eval_items",
          {
            dataset: datasetId,
            pending_run: listOptions.pendingRun,
            after: listOptions.after,
            max_rows: listOptions.limit,
          },
          (value) => recordsOf(value, "list_eval_items").map(itemOf),
        ),
    },
    runs: {
      create: ({ datasetId, ...runOptions }) => {
        const scorers = (runOptions.scorers ?? []).map(described);
        const problem = judgeProblem(runOptions.model, scorers);

        if (problem !== undefined) {
          return AsyncResult.err(
            dbError("invalid_input", problem, {
              hint: "AI_EVAL_JUDGE_INVALID",
            }),
          );
        }

        return call(
          "create_eval_run",
          {
            dataset: datasetId,
            prompt_name: runOptions.promptName,
            prompt_version: runOptions.promptVersion,
            model: runOptions.model,
            scorers,
            config: runOptions.config ?? {},
            split: runOptions.split,
            calibration: runOptions.requireCalibration,
          },
          runOf,
        );
      },
      page: runPages.page,
      facets: runPages.facets,
      count: runPages.count,
      getRun: (runId) =>
        call("get_eval_run", { run: runId }, (value) =>
          value === null || value === undefined ? undefined : runOf(value),
        ).andThen((row) => foundOrNotFound("eval_run", row, runId)),
      list: ({ datasetId, ...listOptions }) =>
        call(
          "list_eval_runs",
          { dataset: datasetId, max_rows: listOptions.limit },
          (value) => recordsOf(value, "list_eval_runs").map(runOf),
        ),
      record: ({ runId, itemId, result }) =>
        call(
          "record_eval_result",
          {
            run: runId,
            item: itemId,
            output: result.output,
            scores: result.scores ?? {},
            error: result.error,
            latency_ms: result.latencyMs,
          },
          resultOf,
        ),
      results: ({ runId, ...resultOptions }) =>
        call(
          "list_eval_results",
          {
            run: runId,
            only_failed: resultOptions.onlyFailed ?? false,
            after: resultOptions.after,
            max_rows: resultOptions.limit,
          },
          (value) => recordsOf(value, "list_eval_results").map(resultOf),
        ),
      finish: ({ runId, status = "completed" }) =>
        call("finish_eval_run", { run: runId, status }, runOf),
      compare: ({ baseRunId, candidateRunId, ...compareOptions }) =>
        call(
          "compare_eval_runs",
          {
            base: baseRunId,
            candidate: candidateRunId,
            score_drop: compareOptions.scoreDrop,
            allow_mismatch: compareOptions.allowMismatch ?? false,
          },
          comparisonOf,
        ),
    },
    ...monitorClient(call),
    exportPromptfoo: ({ datasetId, ...exportOptions }) =>
      AsyncResult.from(async () => {
        const scorers = exportOptions.scorers.map(described);
        const problem = judgeProblem(exportOptions.model, scorers);

        if (problem !== undefined) {
          return err(
            dbError("invalid_input", problem, {
              hint: "AI_EVAL_JUDGE_INVALID",
            }),
          );
        }

        const all: EvalItem[] = [];
        let after: string | undefined;

        for (;;) {
          const page = await client.items.list({
            datasetId,
            limit: EXPORT_PAGE,
            ...(after ? { after } : {}),
          });

          if (!page.ok) {
            return page;
          }

          all.push(
            ...page.data.filter(
              (item) => item.split === (exportOptions.split ?? "main"),
            ),
          );
          const last = page.data.at(-1);

          if (page.data.length < EXPORT_PAGE || last === undefined) {
            break;
          }

          after = last.id;
        }

        return ok(
          toPromptfooConfig(all, {
            description: exportOptions.description ?? `Dataset ${datasetId}`,
            prompt: exportOptions.prompt,
            model: exportOptions.model,
            ...(exportOptions.config === undefined
              ? {}
              : { config: exportOptions.config }),
            scorers,
          }),
        );
      }),
  };

  const access = accessOf(options.access);

  /** Runs `run` when the caller may use every dataset and run named. */
  const within = <T>(
    named: {
      readonly datasets?: readonly string[];
      readonly runs?: readonly string[];
    },
    run: () => AsyncResult<T>,
  ): AsyncResult<T> => {
    const denied = accessDenied(access);

    if (denied) {
      return AsyncResult.err(denied);
    }

    return AsyncResult.from(async () => {
      const tenants: (string | undefined)[] = [];

      for (const runId of named.runs ?? []) {
        const found = await client.runs.getRun(runId);

        if (!found.ok) {
          return found;
        }

        tenants.push(found.data.organizationId);
      }

      for (const datasetId of named.datasets ?? []) {
        const found = await client.datasets.getDataset(datasetId);

        if (!found.ok) {
          return found;
        }

        tenants.push(found.data.organizationId);
      }

      return accessDenied(access, tenants) === undefined
        ? run()
        : err(dbError("not_found", "No such eval dataset or run"));
    });
  };

  const scoped: AiEvals = {
    datasets: {
      create: (input) => {
        const denied = accessDenied(access, [input.organizationId]);

        return denied ? AsyncResult.err(denied) : client.datasets.create(input);
      },
      page: (options) => {
        const denied = accessDenied(access, [options?.organizationId]);

        return denied ? AsyncResult.err(denied) : client.datasets.page(options);
      },
      facets: (options) => {
        const denied = accessDenied(access, [options?.organizationId]);

        return denied
          ? AsyncResult.err(denied)
          : client.datasets.facets(options);
      },
      count: (options) => {
        const denied = accessDenied(access, [options?.organizationId]);

        return denied
          ? AsyncResult.err(denied)
          : client.datasets.count(options);
      },
      getDataset: (datasetId) =>
        within({ datasets: [datasetId] }, () =>
          client.datasets.getDataset(datasetId),
        ),
      list: (listOptions) => {
        const denied = accessDenied(access, [listOptions?.organizationId]);

        return denied
          ? AsyncResult.err(denied)
          : client.datasets.list(listOptions);
      },
    },
    items: {
      add: (input) =>
        within({ datasets: [input.datasetId] }, () => client.items.add(input)),
      addFromFeedback: (input) =>
        within({ datasets: [input.datasetId] }, () =>
          client.items.addFromFeedback(input),
        ),
      list: (input) =>
        within(
          {
            datasets: [input.datasetId],
            ...(input.pendingRun === undefined
              ? {}
              : { runs: [input.pendingRun] }),
          },
          () => client.items.list(input),
        ),
    },
    runs: {
      create: (input) =>
        within({ datasets: [input.datasetId] }, () =>
          client.runs.create(input),
        ),
      page: (options) => {
        const denied = accessDenied(access, [options?.organizationId]);

        return denied ? AsyncResult.err(denied) : client.runs.page(options);
      },
      facets: (options) => {
        const denied = accessDenied(access, [options?.organizationId]);

        return denied ? AsyncResult.err(denied) : client.runs.facets(options);
      },
      count: (options) => {
        const denied = accessDenied(access, [options?.organizationId]);

        return denied ? AsyncResult.err(denied) : client.runs.count(options);
      },
      getRun: (runId) =>
        within({ runs: [runId] }, () => client.runs.getRun(runId)),
      list: (input) =>
        within({ datasets: [input.datasetId] }, () => client.runs.list(input)),
      record: (input) =>
        within({ runs: [input.runId] }, () => client.runs.record(input)),
      results: (input) =>
        within({ runs: [input.runId] }, () => client.runs.results(input)),
      finish: (input) =>
        within({ runs: [input.runId] }, () => client.runs.finish(input)),
      compare: (input) =>
        within({ runs: [input.baseRunId, input.candidateRunId] }, () =>
          client.runs.compare(input),
        ),
    },
    ...scopedMonitors(client, access),
    exportPromptfoo: (input) =>
      within({ datasets: [input.datasetId] }, () =>
        client.exportPromptfoo(input),
      ),
  };

  return withBlockHooks(
    options.access === "trusted" ? client : scoped,
    options.hooks,
    {
      block: "ai-evals",
      ...(options.logger ? { logger: options.logger } : {}),
    },
  );
}
