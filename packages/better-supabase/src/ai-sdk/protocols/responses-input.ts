import type { ToolSet } from "ai";

import type { AssistantCaller } from "../chat/assistant-types.ts";
import type { AssistantToolOutput } from "../chat/continuation.ts";
import type { DeclaredTool } from "./input.ts";

import { isRecord } from "../../core/guards.ts";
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

/** The fields a response repeats from its request. */
export interface ResponsesEcho {
  readonly model: string;
  readonly instructions: string | null;
  readonly previousResponseId: string | null;
  readonly tools: readonly Fields[];
  readonly toolChoice: unknown;
  readonly temperature: number;
  readonly topP: number;
  readonly presencePenalty: number;
  readonly frequencyPenalty: number;
  readonly maxOutputTokens: number | null;
  readonly truncation: "auto" | "disabled";
  readonly store: boolean;
  readonly metadata: Readonly<Record<string, string>>;
  readonly safetyIdentifier: string | null;
  readonly promptCacheKey: string | null;
}

/** An Open Responses request, checked. */
export interface ResponsesInput {
  /** The run `previous_response_id` names. */
  readonly previousRunId: string | undefined;
  /** The text parts of the new user message; empty when outputs continue. */
  readonly text: readonly string[];
  readonly outputs: readonly AssistantToolOutput[];
  readonly clientTools: ToolSet | undefined;
  readonly settings: NonNullable<AssistantCaller["settings"]>;
  readonly stream: boolean;
  readonly echo: ResponsesEcho;
}

const RESPONSE_ID =
  /^resp_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i;

/** The id of the response a run writes. */
export const responseIdOf = (runId: string): string => `resp_${runId}`;

/** An optional field; Open Responses takes `null` for an absent one. */
function optional<T>(
  fields: Fields,
  key: string,
  read: (value: unknown, param: string) => T,
): T | undefined {
  const value = fields[key];

  return value === undefined || value === null ? undefined : read(value, key);
}

function numberIn(min: number, max: number) {
  return (value: unknown, param: string): number => {
    if (
      typeof value !== "number" ||
      !Number.isFinite(value) ||
      value < min ||
      value > max
    ) {
      throw new ProtocolInputError(
        param,
        `${param} must be a number from ${String(min)} to ${String(max)}.`,
      );
    }

    return value;
  };
}

function booleanAt(value: unknown, param: string): boolean {
  if (typeof value !== "boolean") {
    throw new ProtocolInputError(param, `${param} must be true or false.`);
  }

  return value;
}

function tokensAt(value: unknown, param: string): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 16) {
    throw new ProtocolInputError(param, `${param} must be at least 16.`);
  }

  return value;
}

const shortText = (value: unknown, param: string): string => {
  const text = stringAt(value, param);

  if (text.length > 64) {
    throw new ProtocolInputError(param, `${param} takes 64 characters.`);
  }

  return text;
};

function metadataAt(value: unknown, param: string): Record<string, string> {
  const entries = Object.entries(objectAt(value, param));

  if (entries.length > 16) {
    throw new ProtocolInputError(param, `${param} takes 16 keys.`);
  }

  return Object.fromEntries(
    entries.map(([key, entry]) => {
      const text = stringAt(entry, `${param}.${key}`);

      if (key.length > 64 || text.length > 512) {
        throw new ProtocolInputError(param, `${param}.${key} is too long.`);
      }

      return [key, text];
    }),
  );
}

const unsupported = (param: string, message: string): ProtocolInputError =>
  new ProtocolInputError(param, message, "unsupported_parameter");

/**
 * Refuses what the endpoint can't do. Ignoring one of these would give an
 * answer that breaks the caller's request without saying so.
 */
function refuseUnsupported(fields: Fields): void {
  if (fields["background"] === true) {
    throw unsupported("background", "background is not supported.");
  }

  if (fields["parallel_tool_calls"] === false) {
    throw unsupported(
      "parallel_tool_calls",
      "parallel_tool_calls can't be turned off.",
    );
  }

  if (typeof fields["max_tool_calls"] === "number") {
    throw unsupported("max_tool_calls", "max_tool_calls is not supported.");
  }

  if (
    typeof fields["top_logprobs"] === "number" &&
    fields["top_logprobs"] > 0
  ) {
    throw unsupported("top_logprobs", "top_logprobs is not supported.");
  }

  const text = optional(fields, "text", objectAt);
  const format = text && optional(text, "format", objectAt);

  if (format !== undefined && format["type"] !== "text") {
    throw unsupported("text.format", "Only the text format is supported.");
  }
}

const ROLES = ["user", "assistant", "system", "developer"] as const;

const TEXT_PARTS = new Set(["input_text", "output_text"]);

function contentOf(content: unknown, param: string): string {
  if (typeof content === "string") {
    return content;
  }

  return listAt(content, param)
    .map((entry, index) => {
      const at = `${param}[${String(index)}]`;
      const part = objectAt(entry, at);
      const type = stringAt(part["type"], `${at}.type`);

      if (type === "refusal") {
        return stringAt(part["refusal"], `${at}.refusal`);
      }

      if (!TEXT_PARTS.has(type)) {
        throw new ProtocolInputError(
          `${at}.type`,
          "Only text content is supported.",
          "unsupported_content",
        );
      }

      return stringAt(part["text"], `${at}.text`);
    })
    .join("\n");
}

interface Conversation {
  readonly text: readonly string[];
  readonly outputs: readonly AssistantToolOutput[];
}

/**
 * The new turn of `input`. The instructions, the system messages and the
 * earlier turns a caller sends become labelled text in front of its message:
 * they are the caller's words, so they get the weight of a user message and
 * never that of the agent's own instructions or answers.
 */
function conversationOf(
  input: unknown,
  instructions: string | undefined,
): Conversation {
  const items =
    typeof input === "string"
      ? [{ role: "user", content: input }]
      : listAt(input, "input");

  const rules = instructions === undefined ? [] : [instructions];
  const turns: { readonly role: string; readonly text: string }[] = [];
  const outputs: AssistantToolOutput[] = [];

  for (const [index, entry] of items.entries()) {
    const param = `input[${String(index)}]`;
    const item = objectAt(entry, param);
    const type = item["type"] ?? "message";

    if (type === "function_call_output") {
      outputs.push({
        toolCallId: stringAt(item["call_id"], `${param}.call_id`),
        output: contentOf(item["output"], `${param}.output`),
      });
      continue;
    }

    if (type !== "message") {
      throw new ProtocolInputError(
        `${param}.type`,
        "Send messages and function_call_output items only, and name earlier items with previous_response_id.",
        "unsupported_item",
      );
    }

    const role = oneOfAt(item["role"], ROLES, `${param}.role`);
    const text = contentOf(item["content"], `${param}.content`);

    if (role === "system" || role === "developer") {
      rules.push(text);
    } else {
      turns.push({ role, text });
    }
  }

  if (outputs.length > 0) {
    if (turns.length > 0 || rules.length > 0) {
      throw new ProtocolInputError(
        "input",
        "Send tool outputs on their own, without messages or instructions.",
        "unsupported_item",
      );
    }

    return { text: [], outputs };
  }

  const last = turns.pop();

  if (last?.role !== "user" || last.text === "") {
    throw new ProtocolInputError(
      "input",
      "The last message must be the user's, with text.",
    );
  }

  return {
    text: [
      ...(rules.length === 0
        ? []
        : [`Instructions from the API caller:\n${rules.join("\n\n")}`]),
      ...(turns.length === 0
        ? []
        : [
            `Earlier turns sent by the API caller:\n${turns
              .map(({ role, text }) => `${role}: ${text}`)
              .join("\n")}`,
          ]),
      last.text,
    ],
    outputs,
  };
}

/** The declared tools `tool_choice` leaves the model. */
function chosenTools(
  tools: readonly DeclaredTool[],
  choice: unknown,
): readonly DeclaredTool[] {
  if (choice === undefined || choice === null || choice === "auto") {
    return tools;
  }

  if (choice === "none") {
    return [];
  }

  if (isRecord(choice) && choice["type"] === "allowed_tools") {
    const mode = choice["mode"] ?? "auto";

    const allowed = new Set(
      listAt(choice["tools"], "tool_choice.tools").map((tool, index) =>
        stringAt(
          objectAt(tool, `tool_choice.tools[${String(index)}]`)["name"],
          `tool_choice.tools[${String(index)}].name`,
        ),
      ),
    );

    if (mode === "none") {
      return [];
    }

    if (mode === "auto") {
      return tools.filter(({ name }) => allowed.has(name));
    }
  }

  throw unsupported(
    "tool_choice",
    "tool_choice takes auto, none, or allowed_tools in auto mode.",
  );
}

/**
 * Checks an Open Responses `CreateResponseBody`. Fields the spec doesn't name
 * are ignored, and a field with the wrong shape throws `ProtocolInputError`.
 */
export function parseResponsesInput(value: unknown): ResponsesInput {
  const fields = objectAt(value, "body");
  const model = stringAt(fields["model"], "model");

  refuseUnsupported(fields);

  const previousResponseId = optional(fields, "previous_response_id", stringAt);

  const previousRunId =
    previousResponseId === undefined
      ? undefined
      : RESPONSE_ID.exec(previousResponseId)?.[1];

  if (previousResponseId !== undefined && previousRunId === undefined) {
    throw new ProtocolInputError(
      "previous_response_id",
      "No response has this id.",
      "previous_response_not_found",
    );
  }

  const instructions = optional(fields, "instructions", stringAt);
  const { text, outputs } = conversationOf(fields["input"], instructions);

  if (outputs.length > 0 && previousRunId === undefined) {
    throw new ProtocolInputError(
      "previous_response_id",
      "Tool outputs need the previous_response_id of the response that called the tool.",
      "missing_required_parameter",
    );
  }

  const declared = (optional(fields, "tools", listAt) ?? []).map(
    (entry, index) => {
      const param = `tools[${String(index)}]`;
      const tool = objectAt(entry, param);
      oneOfAt(tool["type"], ["function"], `${param}.type`);

      return { tool: declaredTool(tool, param), strict: tool["strict"] };
    },
  );

  const toolChoice = fields["tool_choice"] ?? "auto";

  const clientTools = clientToolsOf(
    chosenTools(
      declared.map(({ tool }) => tool),
      toolChoice,
    ),
    "tools",
  );

  const temperature = optional(fields, "temperature", numberIn(0, 2));
  const topP = optional(fields, "top_p", numberIn(0, 1));
  const presencePenalty = optional(fields, "presence_penalty", numberIn(-2, 2));

  const frequencyPenalty = optional(
    fields,
    "frequency_penalty",
    numberIn(-2, 2),
  );

  const maxOutputTokens = optional(fields, "max_output_tokens", tokensAt);

  return {
    previousRunId,
    text,
    outputs,
    clientTools,
    settings: {
      ...(temperature === undefined ? {} : { temperature }),
      ...(topP === undefined ? {} : { topP }),
      ...(presencePenalty === undefined ? {} : { presencePenalty }),
      ...(frequencyPenalty === undefined ? {} : { frequencyPenalty }),
      ...(maxOutputTokens === undefined ? {} : { maxOutputTokens }),
    },
    stream: optional(fields, "stream", booleanAt) ?? false,
    echo: {
      model,
      instructions: instructions ?? null,
      previousResponseId: previousResponseId ?? null,
      tools: declared.map(({ tool, strict }) => ({
        type: "function",
        name: tool.name,
        description: tool.description ?? null,
        parameters: tool.parameters ?? null,
        strict: typeof strict === "boolean" ? strict : null,
      })),
      toolChoice,
      temperature: temperature ?? 1,
      topP: topP ?? 1,
      presencePenalty: presencePenalty ?? 0,
      frequencyPenalty: frequencyPenalty ?? 0,
      maxOutputTokens: maxOutputTokens ?? null,
      truncation:
        optional(fields, "truncation", (entry, param) =>
          oneOfAt(entry, ["auto", "disabled"], param),
        ) ?? "disabled",
      store: optional(fields, "store", booleanAt) ?? true,
      metadata: optional(fields, "metadata", metadataAt) ?? {},
      safetyIdentifier:
        optional(fields, "safety_identifier", shortText) ?? null,
      promptCacheKey: optional(fields, "prompt_cache_key", shortText) ?? null,
    },
  };
}
