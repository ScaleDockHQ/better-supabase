import type { AsyncResult } from "../../core/result.ts";
import type { AiChatOptions } from "./ai-chat.ts";

import {
  blockCall,
  isRecord,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  toInstant,
} from "../shared.ts";

/** Who started a run, as `ai_runs.actor_kind` stores it. */
export type AiRunActorKind =
  | "user"
  | "agent"
  | "service"
  | "workflow"
  | "schedule";

const ACTOR_KINDS: readonly AiRunActorKind[] = [
  "user",
  "agent",
  "service",
  "workflow",
  "schedule",
];

/** The kind of a run, or `undefined` when unset or unknown. */
export function actorKindOf(value: unknown): AiRunActorKind | undefined {
  return ACTOR_KINDS.find((kind) => kind === value);
}

/**
 * The fields `runs.update` sets. A field that is absent keeps its value; `null`
 * clears it.
 */
export interface AiRunLinksPatch {
  /** The run this one was started from, such as an orchestrator's run. */
  readonly parentRunId?: string | null;
  readonly actorKind?: AiRunActorKind | null;
  /** The user, agent, workflow or schedule id that started the run. */
  readonly actorId?: string | null;
  /** The agent that runs it, such as an id in the agents block's catalog. */
  readonly agentId?: string | null;
}

/** A run's links after `runs.update`. */
export interface AiRunLinks {
  readonly runId: string;
  readonly parentRunId: string | undefined;
  readonly actorKind: AiRunActorKind | undefined;
  readonly actorId: string | undefined;
  readonly agentId: string | undefined;
}

/** One thing a run did, as `ai_run_events` stores it, in sequence order. */
export interface AiRunEvent {
  readonly id: string;
  readonly runId: string;
  /** `undefined` once the chat was deleted: the events stay as evidence. */
  readonly chatId: string | undefined;
  /** 1 for the run's first event, then one more for each event. */
  readonly seq: number;
  /** Such as `tool_call`, `tool_result`, `error`, `status` or `handoff`. */
  readonly kind: string;
  readonly key: string | undefined;
  readonly agentId: string | undefined;
  readonly tool: string | undefined;
  readonly toolCallId: string | undefined;
  readonly payload: Readonly<Record<string, unknown>>;
  readonly createdAt: Temporal.Instant;
}

export interface AiRunEventInput {
  /** Lowercase letters, digits, `_`, `.` and `-`, starting with a letter. */
  readonly kind: string;
  /** Makes the record idempotent: a retry returns the stored event. */
  readonly key?: string;
  readonly agentId?: string;
  readonly tool?: string;
  readonly toolCallId?: string;
  readonly payload?: Readonly<Record<string, unknown>>;
}

/** An agent handing a run to another agent, as `ai_run_handoffs` stores it. */
export interface AiRunHandoff {
  readonly id: string;
  readonly runId: string;
  readonly fromAgentId: string | undefined;
  readonly toAgentId: string;
  readonly reason: string | undefined;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly createdAt: Temporal.Instant;
}

export interface AiRunHandoffInput {
  readonly toAgentId: string;
  /** Defaults to the run's agent. */
  readonly fromAgentId?: string;
  readonly reason?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

/** A run's links, events and handoffs; `AiChat.runs` has all of them. */
export interface AiRunEvidence {
  /** Sets the run's parent run, actor and agent (service role). */
  update(input: {
    runId: string;
    patch: AiRunLinksPatch;
  }): AsyncResult<AiRunLinks>;
  readonly events: {
    /** Appends one event with the run's next sequence (service role). */
    record(input: {
      runId: string;
      event: AiRunEventInput;
    }): AsyncResult<AiRunEvent>;
    /** The run's events after `after` (a sequence), at most `limit` (200). */
    list(input: {
      readonly runId: string;
      readonly after?: number;
      readonly limit?: number;
    }): AsyncResult<readonly AiRunEvent[]>;
  };
  readonly handoffs: {
    /**
     * Records a handoff, makes the target the run's agent and appends a
     * `handoff` event (service role).
     */
    record(input: {
      runId: string;
      handoff: AiRunHandoffInput;
    }): AsyncResult<AiRunHandoff>;
    list(input: {
      readonly runId: string;
    }): AsyncResult<readonly AiRunHandoff[]>;
  };
}

const object = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

function eventOf(value: unknown): AiRunEvent {
  const row = recordOf(value, "ai_run_event");

  return {
    id: textOf(row["id"]),
    runId: textOf(row["run_id"]),
    chatId: optionalText(row["chat_id"]),
    seq: Number(row["seq"]),
    kind: textOf(row["kind"]),
    key: optionalText(row["event_key"]),
    agentId: optionalText(row["agent_id"]),
    tool: optionalText(row["tool"]),
    toolCallId: optionalText(row["tool_call_id"]),
    payload: object(row["payload"]),
    createdAt: toInstant(textOf(row["created_at"])),
  };
}

function handoffOf(value: unknown): AiRunHandoff {
  const row = recordOf(value, "ai_run_handoff");

  return {
    id: textOf(row["id"]),
    runId: textOf(row["run_id"]),
    fromAgentId: optionalText(row["from_agent_id"]),
    toAgentId: textOf(row["to_agent_id"]),
    reason: optionalText(row["reason"]),
    metadata: object(row["metadata"]),
    createdAt: toInstant(textOf(row["created_at"])),
  };
}

function linksOf(value: unknown): AiRunLinks {
  const row = recordOf(value, "ai_run");

  return {
    runId: textOf(row["id"]),
    parentRunId: optionalText(row["parent_run_id"]),
    actorKind: actorKindOf(row["actor_kind"]),
    actorId: optionalText(row["actor_id"]),
    agentId: optionalText(row["agent_id"]),
  };
}

function patchFields(patch: AiRunLinksPatch): Record<string, unknown> {
  return {
    ...("parentRunId" in patch
      ? { parent_run_id: patch.parentRunId ?? null }
      : {}),
    ...("actorKind" in patch ? { actor_kind: patch.actorKind ?? null } : {}),
    ...("actorId" in patch ? { actor_id: patch.actorId ?? null } : {}),
    ...("agentId" in patch ? { agent_id: patch.agentId ?? null } : {}),
  };
}

/** A run's evidence: its links, ordered events and handoffs. */
export function aiRunEvidence(
  options: Pick<AiChatOptions, "transport" | "service" | "schema" | "mappers">,
): AiRunEvidence {
  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  return {
    update: ({ runId, patch }) =>
      service(
        "update_ai_run",
        { run: runId, fields: patchFields(patch) },
        linksOf,
      ),
    events: {
      record: ({ runId, event }) =>
        service(
          "record_ai_run_event",
          {
            run: runId,
            event: {
              kind: event.kind,
              ...(event.key === undefined ? {} : { key: event.key }),
              ...(event.agentId === undefined
                ? {}
                : { agent_id: event.agentId }),
              ...(event.tool === undefined ? {} : { tool: event.tool }),
              ...(event.toolCallId === undefined
                ? {}
                : { tool_call_id: event.toolCallId }),
              ...(event.payload === undefined
                ? {}
                : { payload: event.payload }),
            },
          },
          eventOf,
        ),
      list: ({ runId, after, limit }) =>
        call(
          "list_ai_run_events",
          { run: runId, after, size: limit },
          (value) => recordsOf(value, "list_ai_run_events").map(eventOf),
        ),
    },
    handoffs: {
      record: ({ runId, handoff }) =>
        service(
          "record_ai_run_handoff",
          {
            run: runId,
            handoff: {
              to_agent_id: handoff.toAgentId,
              ...(handoff.fromAgentId === undefined
                ? {}
                : { from_agent_id: handoff.fromAgentId }),
              ...(handoff.reason === undefined
                ? {}
                : { reason: handoff.reason }),
              ...(handoff.metadata === undefined
                ? {}
                : { metadata: handoff.metadata }),
            },
          },
          handoffOf,
        ),
      list: ({ runId }) =>
        call("list_ai_run_handoffs", { run: runId }, (value) =>
          recordsOf(value, "list_ai_run_handoffs").map(handoffOf),
        ),
    },
  };
}
