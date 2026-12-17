import type { ToolSet } from "ai";

import type {
  AssistantDecision,
  AssistantToolOutput,
} from "../chat/continuation.ts";

import { SPEC_PINS } from "../../core/spec-pins.ts";
import {
  clientToolsOf,
  declaredTool,
  listAt,
  objectAt,
  oneOfAt,
  ProtocolInputError,
  stringAt,
} from "./input.ts";

type Fields = Readonly<Record<string, unknown>>;

/** The parts of an AG-UI `RunAgentInput` a run needs, checked. */
export interface AgUiInput {
  readonly threadId: string;
  readonly runId: string;
  readonly parentRunId: string | undefined;
  /** The new user message; unset when the run continues an answer. */
  readonly message: { readonly id: string; readonly text: string } | undefined;
  readonly decisions: readonly AssistantDecision[];
  readonly outputs: readonly AssistantToolOutput[];
  readonly clientTools: ToolSet | undefined;
  readonly state: unknown;
  readonly context: readonly {
    readonly description: string;
    readonly value: string;
  }[];
  readonly forwardedProps: unknown;
}

const THREAD_ID =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const VERSION = /^(\d+)\.\d+/;

const MAJOR = SPEC_PINS.agUi.split(".")[0];

/** An optional field: AG-UI 1.0 leaves one out and never sends `null`. */
function optional<T>(
  fields: Fields,
  key: string,
  read: (value: unknown, param: string) => T,
): T | undefined {
  const value = fields[key];

  return value === undefined ? undefined : read(value, key);
}

function notNull(value: unknown, param: string): unknown {
  if (value === null) {
    throw new ProtocolInputError(param, `${param} must not be null.`);
  }

  return value;
}

const MEDIA = new Set(["image", "audio", "video", "document"]);

/**
 * The text of a message's content. A part kind AG-UI 1.0 doesn't name is
 * skipped, as the spec asks; a media part is refused, because dropping it would
 * change the question.
 */
function textOf(content: unknown, param: string): string {
  if (typeof content === "string") {
    return content;
  }

  return listAt(content, param)
    .flatMap((entry, index) => {
      const at = `${param}[${String(index)}]`;
      const part = objectAt(entry, at);
      const type = stringAt(part["type"], `${at}.type`);

      if (MEDIA.has(type)) {
        throw new ProtocolInputError(
          at,
          "Only text parts are supported.",
          "unsupported_content",
        );
      }

      return type === "text" ? [stringAt(part["text"], `${at}.text`)] : [];
    })
    .join("\n");
}

interface Turn {
  readonly message: AgUiInput["message"];
  readonly outputs: readonly AssistantToolOutput[];
}

/**
 * The new part of `messages`: the last user message, or the tool messages at
 * the end. The stored chat is the history, so earlier entries only have to be
 * well formed.
 */
function turnOf(messages: readonly unknown[]): Turn {
  const outputs: AssistantToolOutput[] = [];
  let message: AgUiInput["message"];

  for (const [index, entry] of messages.entries()) {
    const param = `messages[${String(index)}]`;
    const fields = objectAt(entry, param);
    const id = stringAt(fields["id"], `${param}.id`);
    const role = stringAt(fields["role"], `${param}.role`);
    const last = index === messages.length - 1;

    if (role === "tool") {
      const toolCallId = stringAt(fields["toolCallId"], `${param}.toolCallId`);
      const content = textOf(fields["content"], `${param}.content`);
      const error = fields["error"];

      outputs.push(
        error === undefined
          ? { toolCallId, output: content }
          : { toolCallId, errorText: stringAt(error, `${param}.error`) },
      );
      continue;
    }

    outputs.length = 0;

    if (role === "user" && last) {
      message = { id, text: textOf(fields["content"], `${param}.content`) };
    }
  }

  return { message, outputs };
}

function decisionOf(entry: unknown, param: string): AssistantDecision {
  const fields = objectAt(entry, param);
  const approvalId = stringAt(fields["interruptId"], `${param}.interruptId`);

  const status = oneOfAt(
    fields["status"],
    ["resolved", "cancelled"],
    `${param}.status`,
  );

  if (status === "cancelled") {
    return { approvalId, approved: false };
  }

  const payload = objectAt(fields["payload"], `${param}.payload`);
  const { approved, reason } = payload;

  if (typeof approved !== "boolean") {
    throw new ProtocolInputError(
      `${param}.payload.approved`,
      "The payload needs `approved`, true or false.",
    );
  }

  return {
    approvalId,
    approved,
    ...(reason === undefined
      ? {}
      : { reason: stringAt(reason, `${param}.payload.reason`) }),
  };
}

/**
 * Checks an AG-UI 1.0 `RunAgentInput`. Fields the spec doesn't name are
 * dropped; a known field with the wrong shape throws `ProtocolInputError`.
 */
export function parseAgUiInput(value: unknown): AgUiInput {
  const fields = objectAt(value, "input");
  const threadId = stringAt(fields["threadId"], "threadId");
  const runId = stringAt(fields["runId"], "runId");
  const version = optional(fields, "protocolVersion", stringAt);

  const major = version === undefined ? undefined : VERSION.exec(version)?.[1];

  if (major !== undefined && major !== MAJOR) {
    throw new ProtocolInputError(
      "protocolVersion",
      `This endpoint speaks AG-UI ${SPEC_PINS.agUi}.`,
      "unsupported_version",
    );
  }

  if (!THREAD_ID.test(threadId)) {
    throw new ProtocolInputError("threadId", "threadId must be a UUID.");
  }

  const { message, outputs } = turnOf(listAt(fields["messages"], "messages"));

  const decisions = (optional(fields, "resume", listAt) ?? []).map(
    (entry, index) => decisionOf(entry, `resume[${String(index)}]`),
  );

  const continues = decisions.length > 0 || outputs.length > 0;

  if (!continues && (message === undefined || message.text === "")) {
    throw new ProtocolInputError(
      "messages",
      "The last message must be the user's, with text, or a tool result.",
    );
  }

  const tools = (optional(fields, "tools", listAt) ?? []).map((tool, index) => {
    const param = `tools[${String(index)}]`;

    return declaredTool(objectAt(tool, param), param);
  });

  const context = (optional(fields, "context", listAt) ?? []).map(
    (entry, index) => {
      const param = `context[${String(index)}]`;
      const item = objectAt(entry, param);

      return {
        description: stringAt(item["description"], `${param}.description`),
        value: stringAt(item["value"], `${param}.value`),
      };
    },
  );

  return {
    threadId,
    runId,
    parentRunId: optional(fields, "parentRunId", stringAt),
    message: continues ? undefined : message,
    decisions,
    outputs,
    clientTools: clientToolsOf(tools, "tools"),
    state: optional(fields, "state", notNull),
    context,
    forwardedProps: optional(fields, "forwardedProps", notNull),
  };
}
