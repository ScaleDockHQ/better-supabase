import type { PiiKind } from "../blocks/ai-guardrails/heuristics.ts";

import { scanPii } from "../blocks/ai-guardrails/heuristics.ts";
import { isRecord } from "../core/block-helpers.ts";

/**
 * What the GenAI spans keep of prompts, answers, tool calls and queries. `off`
 * keeps nothing, `redacted` replaces the personal data the ai-guardrails
 * scanner finds in texts, numbers and keys, and `full` keeps the text as it is.
 * File bytes are never kept.
 */
export type ContentCapture = "off" | "redacted" | "full";

/** The properties that hold the bytes of a media part, in the AI SDK and MCP. */
const BYTES = new Set(["data", "base64", "uint8Array", "bytes", "blob"]);

const DATA_URL = /^data:[^,]{0,200},/iu;

/**
 * `value` with every text, number and key through `map`. File bytes are left
 * out: those of a part with a media type, typed arrays and data URLs.
 */
function mapContent(value: unknown, map: (text: string) => string): unknown {
  if (typeof value === "string") {
    return DATA_URL.test(value) ? "[file]" : map(value);
  }

  if (typeof value === "number") {
    // A card or citizen number can be a number in the arguments of a tool.
    const written = String(value);
    const mapped = map(written);

    return mapped === written ? value : mapped;
  }

  if (ArrayBuffer.isView(value) || value instanceof ArrayBuffer) {
    return "[file]";
  }

  if (Array.isArray(value)) {
    return value.map((entry) => mapContent(entry, map));
  }

  if (isRecord(value)) {
    const media =
      typeof value["mediaType"] === "string" ||
      typeof value["mimeType"] === "string";

    return Object.fromEntries(
      Object.entries(value)
        .filter(([key]) => !(media && BYTES.has(key)))
        .map(([key, entry]) => [map(key), mapContent(entry, map)]),
    );
  }

  return value;
}

/** The writer for a capture setting, or `undefined` when nothing is kept. */
export function contentWriter(
  capture: ContentCapture,
  kinds?: readonly PiiKind[],
): ((value: unknown) => unknown) | undefined {
  switch (capture) {
    case "off": {
      return undefined;
    }

    case "redacted": {
      return (value) =>
        mapContent(value, (text) => scanPii(text, kinds).redacted);
    }

    case "full": {
      return (value) => mapContent(value, (text) => text);
    }

    default: {
      const unknown: never = capture;

      throw new TypeError(`Unknown captureContent: ${String(unknown)}`);
    }
  }
}

/** A part in the message schemas of the GenAI conventions. */
type ContentPart = Readonly<Record<string, unknown>> & {
  readonly type: string;
};

const text = (value: unknown): string =>
  typeof value === "string" ? value : "";

const idOf = (value: unknown): string | null =>
  typeof value === "string" ? value : null;

/**
 * One AI SDK message part in the shape of the conventions. File bytes and
 * provider metadata are never kept, only the media type.
 */
function contentPart(
  part: unknown,
  clean: (value: unknown) => unknown,
): ContentPart {
  if (!isRecord(part)) {
    return { type: "unknown" };
  }

  switch (part["type"]) {
    case "text":
    case "reasoning": {
      return { type: part["type"], content: text(clean(part["text"])) };
    }

    case "tool-call": {
      return {
        type: "tool_call",
        id: idOf(part["toolCallId"]),
        name: text(part["toolName"]),
        arguments: clean(part["input"]),
      };
    }

    case "tool-result":
    case "tool-error": {
      return {
        type: "tool_call_response",
        id: idOf(part["toolCallId"]),
        response: clean(part["output"] ?? part["error"] ?? null),
      };
    }

    default: {
      const file = isRecord(part["file"]) ? part["file"] : part;

      const mediaType = file["mediaType"];

      return typeof mediaType === "string"
        ? { type: text(part["type"]), mime_type: mediaType }
        : { type: text(part["type"]) || "unknown" };
    }
  }
}

/** The parts of a message's `content`, a string or an array of parts. */
function contentParts(
  content: unknown,
  clean: (value: unknown) => unknown,
): ContentPart[] {
  if (typeof content === "string") {
    return [{ type: "text", content: text(clean(content)) }];
  }

  return Array.isArray(content)
    ? content.map((part) => contentPart(part, clean))
    : [];
}

/** The value of `gen_ai.input.messages`. */
export function inputMessages(
  messages: unknown,
  clean: (value: unknown) => unknown,
): string {
  return JSON.stringify(
    (Array.isArray(messages) ? messages : []).flatMap((message) =>
      isRecord(message)
        ? [
            {
              role: text(message["role"]),
              parts: contentParts(message["content"], clean),
            },
          ]
        : [],
    ),
  );
}

/** The value of `gen_ai.output.messages`: the one answer of a model call. */
export function outputMessages(
  content: unknown,
  finishReason: string,
  clean: (value: unknown) => unknown,
): string {
  return JSON.stringify([
    {
      role: "assistant",
      parts: contentParts(content, clean),
      finish_reason: finishReason,
    },
  ]);
}

/** The value of `gen_ai.system_instructions`. */
export function systemInstructions(
  instructions: unknown,
  clean: (value: unknown) => unknown,
): string {
  const list = Array.isArray(instructions) ? instructions : [instructions];

  return JSON.stringify(
    list.flatMap((entry) =>
      contentParts(isRecord(entry) ? entry["content"] : entry, clean),
    ),
  );
}

/** The value of an attribute that holds any JSON, such as tool arguments. */
export function jsonContent(
  value: unknown,
  clean: (value: unknown) => unknown,
): string {
  return JSON.stringify(clean(value ?? null));
}

/** Part types that hold only text. */
const TEXT_PARTS = new Set<unknown>([
  "text",
  "reasoning",
  "tool-call",
  "source",
]);

/** Tool outputs that hold only text. */
const TEXT_OUTPUTS = new Set<unknown>([
  "text",
  "json",
  "error-text",
  "error-json",
  "execution-denied",
]);

const isTextPart = (part: unknown): boolean => {
  if (!isRecord(part)) {
    return false;
  }

  const output = part["output"];

  return (
    TEXT_PARTS.has(part["type"]) ||
    (part["type"] === "tool-result" &&
      isRecord(output) &&
      TEXT_OUTPUTS.has(output["type"]))
  );
};

/**
 * `gen_ai.token.modality` for the tokens of these parts: `text` when every part
 * is text, and `unknown` otherwise, because the SDK reports one count for all
 * modalities.
 */
export function modalityOf(contents: readonly unknown[]): "text" | "unknown" {
  return contents.every(
    (content) =>
      typeof content === "string" ||
      (Array.isArray(content) && content.every(isTextPart)),
  )
    ? "text"
    : "unknown";
}
