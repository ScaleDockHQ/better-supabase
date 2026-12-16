import type { ToolSet } from "ai";

import { jsonSchema } from "ai";

import { isList, isRecord } from "../../core/guards.ts";
import { asClientTools } from "../chat/continuation.ts";

/** A request body that breaks the protocol's schema, with the field at fault. */
export class ProtocolInputError extends Error {
  override readonly name = "ProtocolInputError";
  /** The field as the caller wrote it, such as `messages[2].content`. */
  readonly param: string;
  readonly code: string;

  constructor(param: string, message: string, code = "invalid_value") {
    super(message);
    this.param = param;
    this.code = code;
  }
}

type Fields = Readonly<Record<string, unknown>>;

export function objectAt(value: unknown, param: string): Fields {
  if (!isRecord(value)) {
    throw new ProtocolInputError(param, `${param} must be an object.`);
  }

  return value;
}

export function stringAt(value: unknown, param: string): string {
  if (typeof value !== "string") {
    throw new ProtocolInputError(param, `${param} must be a string.`);
  }

  return value;
}

export function listAt(value: unknown, param: string): readonly unknown[] {
  if (!isList(value)) {
    throw new ProtocolInputError(param, `${param} must be an array.`);
  }

  return value;
}

export function oneOfAt<const T extends string>(
  value: unknown,
  values: readonly T[],
  param: string,
): T {
  const found = values.find((candidate) => candidate === value);

  if (found === undefined) {
    throw new ProtocolInputError(
      param,
      `${param} must be one of ${values.join(", ")}.`,
    );
  }

  return found;
}

/** The tool names every provider takes. */
const TOOL_NAME = /^[A-Za-z0-9_-]{1,64}$/;

const MAX_TOOLS = 128;

/** A tool the caller declares and runs itself. */
export interface DeclaredTool {
  readonly name: string;
  readonly description: string | undefined;
  readonly parameters: Fields | undefined;
}

/** Checks one declared tool; `param` is where it sits in the body. */
export function declaredTool(tool: Fields, param: string): DeclaredTool {
  const name = stringAt(tool["name"], `${param}.name`);

  if (!TOOL_NAME.test(name)) {
    throw new ProtocolInputError(
      `${param}.name`,
      `${param}.name must be 1 to 64 letters, digits, underscores or hyphens.`,
    );
  }

  const { description, parameters } = tool;

  return {
    name,
    description:
      description === undefined || description === null
        ? undefined
        : stringAt(description, `${param}.description`),
    parameters:
      parameters === undefined || parameters === null
        ? undefined
        : objectAt(parameters, `${param}.parameters`),
  };
}

/** The declared tools as AI SDK tools the caller runs, or none. */
export function clientToolsOf(
  tools: readonly DeclaredTool[],
  param: string,
): ToolSet | undefined {
  if (tools.length === 0) {
    return undefined;
  }

  if (tools.length > MAX_TOOLS) {
    throw new ProtocolInputError(
      param,
      `${param} takes at most ${String(MAX_TOOLS)} tools.`,
    );
  }

  const entries = tools.map(
    ({ name, description, parameters }) =>
      [
        name,
        {
          ...(description === undefined ? {} : { description }),
          inputSchema: jsonSchema({
            type: "object",
            properties: {},
            ...parameters,
          }),
        },
      ] as const,
  );

  const set = asClientTools(Object.fromEntries(entries));

  if (Object.keys(set).length < tools.length) {
    throw new ProtocolInputError(param, `${param} repeats a tool name.`);
  }

  return set;
}
