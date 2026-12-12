import type { TokenUsage } from "../../core/contracts/token-usage.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { RunState } from "../../core/run-state.ts";
import type { AiChatOptions, AiToolApproval } from "./ai-chat.ts";
import type { AiRunActorKind, AiRunEvidence } from "./run-evidence.ts";

import { runStateOf } from "../../core/run-state.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  toInstant,
  oneOf,
  pageOf,
} from "../shared.ts";
import { approvalOf } from "./rows.ts";
import { actorKindOf, aiRunEvidence } from "./run-evidence.ts";

/** Where a run is: written by `runs.claim`, `release` and `stop`. */
export type AiRunState = Exclude<RunState, "waiting">;

/** One generation of a chat, as `ai_runs` stores it. */
export interface AiRun {
  readonly id: string;
  /** `undefined` once the chat was deleted: the run stays as evidence. */
  readonly chatId: string | undefined;
  /** The chat's organization, kept after the chat is deleted. */
  readonly organizationId: string | undefined;
  readonly ownerId: string;
  readonly assistantMessageId: string | undefined;
  readonly streamId: string | undefined;
  /** `ai-sdk` for a request-bound answer, `workflow` for a durable one. */
  readonly engine: string;
  /** The durable engine's own run id, such as a Workflow SDK run. */
  readonly externalRunId: string | undefined;
  /** The model the run asked for. */
  readonly model: string | undefined;
  /** The provider that served the call (`gen_ai.provider.name`). */
  readonly provider: string | undefined;
  /** The model that answered (`gen_ai.response.model`). */
  readonly responseModel: string | undefined;
  /** Why the model stopped (`gen_ai.response.finish_reasons`). */
  readonly finishReason: string | undefined;
  readonly status: AiRunState;
  /**
   * The token counts in the `gen_ai.usage.*` vocabulary; each is `undefined`
   * when the run did not report it.
   */
  readonly tokens: { readonly [K in keyof TokenUsage]: number | undefined };
  /** The usage object as released, with any extra keys. */
  readonly usage: Readonly<Record<string, unknown>>;
  readonly costMicroUsd: number | undefined;
  readonly error: string | undefined;
  readonly startedAt: Temporal.Instant;
  readonly endedAt: Temporal.Instant | undefined;
  /** The run this one was started from, such as an orchestrator's run. */
  readonly parentRunId: string | undefined;
  /** Who started the run; `undefined` when unset. */
  readonly actorKind: AiRunActorKind | undefined;
  readonly actorId: string | undefined;
  /** The agent that runs it; a handoff changes it. */
  readonly agentId: string | undefined;
  /** The agent's name in the agents block's catalog, when installed. */
  readonly agentName: string | undefined;
}

export interface AiRunQuery {
  /** One chat's runs; without it, the caller's own. */
  readonly chatId?: string;
  /** `true` keeps unfinished runs, `false` finished ones. */
  readonly active?: boolean;
  /** At most 200; defaults to 50. */
  readonly limit?: number;
}

/** What one user of an organization spent on runs in a range. */
export interface AiUserUsage {
  readonly userId: string;
  readonly runs: number;
  readonly failed: number;
  readonly inputTokens: number;
  readonly outputTokens: number;
  readonly cacheReadTokens: number;
  readonly cacheWriteTokens: number;
  readonly reasoningTokens: number;
  readonly costMicroUsd: number;
  readonly lastRunAt: Temporal.Instant | undefined;
}

export interface AiUsageByUserQuery {
  /** The organization to roll up; the caller needs `ai_chat.manage` in it. */
  readonly organizationId: string;
  /** Counts runs that started at or after this instant. */
  readonly since?: Temporal.Instant;
  /** Counts runs that started before this instant. */
  readonly until?: Temporal.Instant;
  /** At most 500; defaults to 50, most expensive first. */
  readonly limit?: number;
}

export type AiRunStepStatus = "running" | "done" | "error" | "skipped";

/** One step of a long run's progress, as `ai_run_steps` stores it. */
export interface AiRunStep {
  readonly id: string;
  readonly runId: string;
  /** `undefined` once the chat was deleted. */
  readonly chatId: string | undefined;
  /** The idempotency key: recording the same key again updates the step. */
  readonly key: string;
  readonly label: string;
  readonly status: AiRunStepStatus;
  readonly detail: Readonly<Record<string, unknown>>;
  readonly startedAt: Temporal.Instant;
  readonly endedAt: Temporal.Instant | undefined;
}

export interface AiRunStepInput {
  readonly key: string;
  /** Defaults to the key on the first record, then keeps the stored label. */
  readonly label?: string;
  /** Defaults to `running`. */
  readonly status?: AiRunStepStatus;
  /** Merged into the stored detail. */
  readonly detail?: Readonly<Record<string, unknown>>;
}

/** An undecided approval in the caller's inbox, with its chat's title. */
export interface AiPendingApproval extends AiToolApproval {
  readonly chatTitle: string;
}

/** Run lookups, steps and evidence; `AiChat.runs` has all of them. */
export interface AiRuns extends AiRunEvidence {
  get(runId: string): AsyncResult<AiRun>;
  list(query?: AiRunQuery): AsyncResult<readonly AiRun[]>;
  /**
   * Spend per user across an organization, most expensive first. `ai_runs` is
   * readable by its owner only, so this is the read that spans the
   * organization; it needs `ai_chat.manage` there.
   */
  usageByUser(query: AiUsageByUserQuery): AsyncResult<readonly AiUserUsage[]>;
  /** Records the durable engine's run id on a claimed run (service role). */
  attach(input: { runId: string; externalRunId: string }): AsyncResult<boolean>;
  readonly steps: {
    /** Records or updates one step by its key (service role). */
    record(input: {
      runId: string;
      step: AiRunStepInput;
    }): AsyncResult<AiRunStep>;
    list(
      runId: string,
      options?: { readonly limit?: number },
    ): AsyncResult<readonly AiRunStep[]>;
    /**
     * The first `limit` steps (default 50) of many runs in one read, ordered by
     * run id and then by start. Each step carries its `runId`. A run that is
     * missing or unreadable has no steps.
     */
    listFor(input: {
      readonly runIds: readonly string[];
      readonly limit?: number;
    }): AsyncResult<readonly AiRunStep[]>;
  };
  /** The caller's undecided approvals across chats, newest first. */
  pendingApprovals(size?: number): AsyncResult<readonly AiPendingApproval[]>;
}

const RUN_STATES: readonly AiRunState[] = [
  "queued",
  "running",
  "cancel_requested",
  "completed",
  "failed",
  "cancelled",
];

const STEP_STATES: readonly AiRunStepStatus[] = [
  "running",
  "done",
  "error",
  "skipped",
];

const HARNESS_STATES: readonly AiHarnessStatus[] = [
  "active",
  "idle",
  "stopped",
  "error",
];

const object = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

const optionalCount = (value: unknown): number | undefined => {
  if (value === null || value === undefined) {
    return undefined;
  }

  const parsed = Number(value);

  return Number.isFinite(parsed) ? parsed : undefined;
};

function runOf(value: unknown): AiRun {
  const row = recordOf(value, "ai_run");

  return {
    id: textOf(row["id"]),
    chatId: optionalText(row["chat_id"]),
    organizationId: optionalText(row["organization_id"]),
    ownerId: textOf(row["owner_id"]),
    assistantMessageId: optionalText(row["assistant_message_id"]),
    streamId: optionalText(row["stream_id"]),
    engine: textOf(row["engine"]),
    externalRunId: optionalText(row["external_run_id"]),
    model: optionalText(row["model"]),
    provider: optionalText(row["provider"]),
    responseModel: optionalText(row["response_model"]),
    finishReason: optionalText(row["finish_reason"]),
    status: runStateOf(row["status"], RUN_STATES, "running"),
    tokens: {
      inputTokens: optionalCount(row["input_tokens"]),
      outputTokens: optionalCount(row["output_tokens"]),
      cacheReadTokens: optionalCount(row["cache_read_tokens"]),
      cacheWriteTokens: optionalCount(row["cache_write_tokens"]),
      reasoningTokens: optionalCount(row["reasoning_tokens"]),
    },
    usage: object(row["usage"]),
    costMicroUsd:
      row["cost_micro_usd"] === null || row["cost_micro_usd"] === undefined
        ? undefined
        : Number(row["cost_micro_usd"]),
    error: optionalText(row["error"]),
    startedAt: toInstant(textOf(row["started_at"])),
    endedAt: optionalInstant(row["ended_at"]),
    parentRunId: optionalText(row["parent_run_id"]),
    actorKind: actorKindOf(row["actor_kind"]),
    actorId: optionalText(row["actor_id"]),
    agentId: optionalText(row["agent_id"]),
    agentName: optionalText(row["agent_name"]),
  };
}

const count = (value: unknown): number => {
  const parsed = Number(value ?? 0);

  return Number.isFinite(parsed) ? parsed : 0;
};

function userUsageOf(value: unknown): AiUserUsage {
  const row = recordOf(value, "ai_usage_by_user");

  return {
    userId: textOf(row["user_id"]),
    runs: count(row["runs"]),
    failed: count(row["failed"]),
    inputTokens: count(row["input_tokens"]),
    outputTokens: count(row["output_tokens"]),
    cacheReadTokens: count(row["cache_read_tokens"]),
    cacheWriteTokens: count(row["cache_write_tokens"]),
    reasoningTokens: count(row["reasoning_tokens"]),
    costMicroUsd: count(row["cost_micro_usd"]),
    lastRunAt: optionalInstant(row["last_run_at"]),
  };
}

function stepOf(value: unknown): AiRunStep {
  const row = recordOf(value, "ai_run_step");

  return {
    id: textOf(row["id"]),
    runId: textOf(row["run_id"]),
    chatId: optionalText(row["chat_id"]),
    key: textOf(row["step_key"]),
    label: textOf(row["label"]),
    status: oneOf(row["status"], STEP_STATES, "running"),
    detail: object(row["detail"]),
    startedAt: toInstant(textOf(row["started_at"])),
    endedAt: optionalInstant(row["ended_at"]),
  };
}

/**
 * Run lookups, run steps and the approval inbox: what a durable chat needs to
 * stop or resume a run, and what an activity console shows.
 */
export function aiRunLookups(
  options: Pick<AiChatOptions, "transport" | "service" | "schema" | "mappers">,
): AiRuns {
  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  return {
    ...aiRunEvidence(options),
    get: (runId) => call("get_ai_run", { run: runId }, runOf),
    list: (query = {}) =>
      call(
        "list_ai_runs",
        { chat: query.chatId, active: query.active, size: pageOf(query).limit },
        (value) => recordsOf(value, "list_ai_runs").map(runOf),
      ),
    usageByUser: ({ organizationId, since, until, limit }) =>
      call(
        "ai_usage_by_user",
        {
          tenant: organizationId,
          since: since?.toString(),
          until: until?.toString(),
          size: limit,
        },
        (value) => recordsOf(value, "ai_usage_by_user").map(userUsageOf),
      ),
    attach: ({ runId, externalRunId }) =>
      service(
        "attach_ai_run",
        { run: runId, external_run_id: externalRunId },
        (value) => value === true,
      ),
    steps: {
      record: ({ runId, step }) =>
        service(
          "record_ai_run_step",
          {
            run: runId,
            step: {
              key: step.key,
              ...(step.label === undefined ? {} : { label: step.label }),
              ...(step.status === undefined ? {} : { status: step.status }),
              ...(step.detail === undefined ? {} : { detail: step.detail }),
            },
          },
          stepOf,
        ),
      list: (runId, options) =>
        call("list_ai_run_steps", { run: runId }, (value) => {
          const rows = recordsOf(value, "list_ai_run_steps").map(stepOf);

          return options?.limit === undefined
            ? rows
            : rows.slice(0, options.limit);
        }),
      listFor: ({ runIds, limit }) =>
        call(
          "list_ai_run_steps_for",
          { runs: runIds, per_run: limit },
          (value) => recordsOf(value, "list_ai_run_steps_for").map(stepOf),
        ),
    },
    pendingApprovals: (size) =>
      call("list_pending_ai_tool_approvals", { size }, (value) =>
        recordsOf(value, "list_pending_ai_tool_approvals").map((row) => ({
          ...approvalOf(row),
          chatTitle: textOf(row["chat_title"] ?? ""),
        })),
      ),
  };
}

export type AiHarnessStatus = "active" | "idle" | "stopped" | "error";

/**
 * What a coding-agent harness keeps per chat to pick the conversation up again.
 * The states are the harness's own JSON; nothing here reads them.
 */
export interface AiHarnessSession {
  readonly chatId: string;
  readonly harnessId: string;
  readonly ownerId: string;
  readonly resumeState: unknown;
  readonly continueState: unknown;
  readonly sandboxId: string | undefined;
  readonly status: AiHarnessStatus;
  readonly lockHolder: string | undefined;
  readonly lockedUntil: Temporal.Instant | undefined;
  readonly lastActiveAt: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/** The fields to change; a field that is absent keeps its value. */
export interface AiHarnessSessionPatch {
  readonly resumeState?: unknown;
  readonly continueState?: unknown;
  /** Registers the session's sandbox in `ai_sandboxes`; `null` marks it stopped. */
  readonly sandboxId?: string | null;
  /** Who runs the sandbox, such as `vercel`. Defaults to `harness`. */
  readonly sandboxProvider?: string;
  readonly status?: AiHarnessStatus;
}

/**
 * The experimental harness session store, on the service role: `lock` keeps two
 * turns from driving one sandbox, `upsert` refuses a session another holder
 * locked (`AI_HARNESS_LOCKED`).
 */
export interface AiHarnessSessions {
  load(input: {
    chatId: string;
    harnessId: string;
  }): AsyncResult<AiHarnessSession | undefined>;
  upsert(
    input: {
      chatId: string;
      harnessId: string;
      patch: AiHarnessSessionPatch;
    } & { readonly holder?: string },
  ): AsyncResult<AiHarnessSession>;
  /** `true` when `holder` holds the lock for `ttlSeconds` (default 300). */
  lock(
    input: { chatId: string; harnessId: string; holder: string } & {
      readonly ttlSeconds?: number;
    },
  ): AsyncResult<boolean>;
  unlock(input: {
    chatId: string;
    harnessId: string;
    holder: string;
  }): AsyncResult<boolean>;
}

function harnessOf(value: unknown): AiHarnessSession {
  const row = recordOf(value, "ai_harness_session");

  return {
    chatId: textOf(row["chat_id"]),
    harnessId: textOf(row["harness_id"]),
    ownerId: textOf(row["owner_id"]),
    resumeState: row["resume_state"] ?? undefined,
    continueState: row["continue_state"] ?? undefined,
    sandboxId: optionalText(row["sandbox_id"]),
    status: oneOf(row["status"], HARNESS_STATES, "active"),
    lockHolder: optionalText(row["lock_holder"]),
    lockedUntil: optionalInstant(row["lock_expires_at"]),
    lastActiveAt: toInstant(textOf(row["last_active_at"])),
    createdAt: toInstant(textOf(row["created_at"])),
    updatedAt: toInstant(textOf(row["updated_at"])),
  };
}

function patchFields(patch: AiHarnessSessionPatch): Record<string, unknown> {
  return {
    ...("resumeState" in patch
      ? { resume_state: patch.resumeState ?? null }
      : {}),
    ...("continueState" in patch
      ? { continue_state: patch.continueState ?? null }
      : {}),
    ...("sandboxId" in patch ? { sandbox_id: patch.sandboxId ?? null } : {}),
    ...(patch.sandboxProvider === undefined
      ? {}
      : { sandbox_provider: patch.sandboxProvider }),
    ...(patch.status === undefined ? {} : { status: patch.status }),
  };
}

/**
 * The harness session store of the `ai-chat` block (experimental). It takes a
 * service transport: harness state stays on the server.
 */
export function createHarnessSessions(
  options: AiChatOptions,
): AiHarnessSessions {
  applyTemporal(options);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const isTrue = (value: unknown): boolean => value === true;

  return {
    load: ({ chatId, harnessId }) =>
      service(
        "get_ai_harness_session",
        { chat: chatId, harness: harnessId },
        (value) => (value === null ? undefined : harnessOf(value)),
      ),
    upsert: ({ chatId, harnessId, patch, ...saveOptions }) =>
      service(
        "upsert_ai_harness_session",
        {
          chat: chatId,
          harness: harnessId,
          fields: patchFields(patch),
          holder: saveOptions.holder,
        },
        harnessOf,
      ),
    lock: ({ chatId, harnessId, holder, ...lockOptions }) =>
      service(
        "lock_ai_harness_session",
        {
          chat: chatId,
          harness: harnessId,
          holder,
          ttl_seconds: lockOptions.ttlSeconds,
        },
        isTrue,
      ),
    unlock: ({ chatId, harnessId, holder }) =>
      service(
        "unlock_ai_harness_session",
        { chat: chatId, harness: harnessId, holder },
        isTrue,
      ),
  };
}
