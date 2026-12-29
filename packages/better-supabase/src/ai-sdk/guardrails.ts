import type { LanguageModelMiddleware, ToolSet } from "ai";

import type {
  AiGuardrails,
  GuardrailStage,
  GuardrailVerdict,
  GuardTextOptions,
} from "../blocks/ai-guardrails/ai-guardrails.ts";

import { unavailableVerdict } from "../blocks/ai-guardrails/unavailable.ts";

type WrapGenerate = NonNullable<LanguageModelMiddleware["wrapGenerate"]>;

type WrapStream = NonNullable<LanguageModelMiddleware["wrapStream"]>;

type Call = Parameters<WrapGenerate>[0];

type Params = Call["params"];

type Prompt = Params["prompt"];

type GenerateResult = Awaited<ReturnType<WrapGenerate>>;

type StreamResult = Awaited<ReturnType<WrapStream>>;

type StreamPart =
  StreamResult["stream"] extends ReadableStream<infer P> ? P : never;

/** What `guardrailsMiddleware` takes: the options of `guardText`. */
export type GuardrailsMiddlewareOptions = GuardTextOptions;

const DEFAULT_REFUSAL = "This request can't be processed.";

const ZERO_USAGE: GenerateResult["usage"] = {
  inputTokens: { total: 0, noCache: 0, cacheRead: 0, cacheWrite: 0 },
  outputTokens: { total: 0, text: 0, reasoning: 0 },
};

const STOP = { unified: "stop", raw: undefined } as const;

/** What the model gets in place of an earlier user message that is blocked. */
const WITHHELD = "[withheld]";

/** How many verdicts on earlier user messages one middleware remembers. */
const REMEMBERED = 256;

/** The indexes of the user messages that have text, oldest first. */
function userIndexes(prompt: Prompt): number[] {
  return prompt.flatMap((message, index) =>
    message.role === "user" && textOfUser(prompt, index).trim() !== ""
      ? [index]
      : [],
  );
}

function textOfUser(prompt: Prompt, index: number): string {
  const message = prompt[index];

  return message?.role === "user"
    ? message.content
        .flatMap((part) => (part.type === "text" ? [part.text] : []))
        .join("\n")
    : "";
}

type UserContent = Extract<Prompt[number], { role: "user" }>["content"];

/** Replaces the user message's text parts with one part holding `text`. */
function withUserText(prompt: Prompt, index: number, text: string): Prompt {
  return prompt.map((message, at) => {
    if (at !== index || message.role !== "user") {
      return message;
    }

    const content: UserContent = [];
    let placed = false;

    for (const part of message.content) {
      if (part.type !== "text") {
        content.push(part);
      } else if (!placed) {
        placed = true;
        content.push({ ...part, text });
      }
    }

    return { ...message, content };
  });
}

/**
 * A language model middleware that runs the ai-guardrails policy around a model
 * call. Every user message is checked before the model runs. For the newest one
 * a `block` returns the refusal without calling the model and a `redact`
 * rewrites the prompt. An earlier one is rewritten the same way, and one that
 * is blocked reaches the model as `[withheld]`, so a chat goes on after a
 * refused message. The verdict on an earlier message is remembered, so the
 * steps of a run check it once. The answer is checked afterwards, and a
 * streamed text block is held until its `text-end`, then emitted redacted or
 * replaced by the refusal. Each check logs one decision.
 *
 * A check that cannot run blocks the stage unless `failOpen` is set.
 */
export function guardrailsMiddleware(
  guardrails: Pick<AiGuardrails, "check">,
  options: GuardrailsMiddlewareOptions,
): LanguageModelMiddleware {
  const refusal = options.refusal ?? DEFAULT_REFUSAL;

  const run = async (
    stage: GuardrailStage,
    text: string,
    toolDepth: number,
  ): Promise<GuardrailVerdict> => {
    const checked = await guardrails.check({
      agent: options.agent,
      stage,
      text,
      toolDepth,
      ...(options.organizationId
        ? { organizationId: options.organizationId }
        : {}),
      ...(options.chatId ? { chatId: options.chatId } : {}),
    });

    return checked.ok
      ? checked.data
      : unavailableVerdict(text, options.failOpen);
  };

  const earlier = new Map<string, string>();

  /** What an earlier user message reads as for the model. */
  const earlierText = async (text: string): Promise<string> => {
    const known = earlier.get(text);

    if (known !== undefined) {
      return known;
    }

    // An earlier message is judged on its text alone: the depth of the tool
    // loop belongs to the newest one.
    const verdict = await run("input", text, 0);
    const shown = verdict.decision === "block" ? WITHHELD : verdict.text;

    if (verdict.reasons.some((reason) => reason.code === "unavailable")) {
      return shown;
    }

    if (earlier.size >= REMEMBERED) {
      const oldest = earlier.keys().next();

      if (oldest.done !== true) {
        earlier.delete(oldest.value);
      }
    }

    earlier.set(text, shown);

    return shown;
  };

  const toolDepthOf = (params: Params): number =>
    params.prompt.filter((message) => message.role === "tool").length;

  /** The prompt to send, or `undefined` when the input is blocked. */
  const checkInput = async (params: Params): Promise<Params | undefined> => {
    const indexes = userIndexes(params.prompt);
    const newest = indexes.pop();

    if (newest === undefined) {
      return params;
    }

    const [shown, verdict] = await Promise.all([
      Promise.all(
        indexes.map((index) => earlierText(textOfUser(params.prompt, index))),
      ),
      run("input", textOfUser(params.prompt, newest), toolDepthOf(params)),
    ]);

    if (verdict.decision === "block") {
      return undefined;
    }

    let { prompt } = params;

    for (const [at, index] of indexes.entries()) {
      const text = shown[at];

      if (text !== undefined && text !== textOfUser(prompt, index)) {
        prompt = withUserText(prompt, index, text);
      }
    }

    if (verdict.decision === "redact") {
      prompt = withUserText(prompt, newest, verdict.text);
    }

    return prompt === params.prompt ? params : { ...params, prompt };
  };

  /** The text to show for a model answer. */
  const checkOutput = async (params: Params, text: string): Promise<string> => {
    if (text.trim() === "") {
      return text;
    }

    const verdict = await run("output", text, toolDepthOf(params));

    return verdict.decision === "block" ? refusal : verdict.text;
  };

  const refused = (): GenerateResult => ({
    content: [{ type: "text", text: refusal }],
    finishReason: STOP,
    usage: ZERO_USAGE,
    warnings: [],
  });

  return {
    wrapGenerate: async ({ model, params }) => {
      const allowed = await checkInput(params);

      if (allowed === undefined) {
        return refused();
      }

      const result = await model.doGenerate(allowed);

      const content = await Promise.all(
        result.content.map(async (part) => {
          if (part.type !== "text") {
            return part;
          }

          return { ...part, text: await checkOutput(allowed, part.text) };
        }),
      );

      return { ...result, content };
    },

    wrapStream: async ({ model, params }) => {
      const allowed = await checkInput(params);

      if (allowed === undefined) {
        const stream = new ReadableStream<StreamPart>({
          start(controller) {
            controller.enqueue({ type: "stream-start", warnings: [] });
            controller.enqueue({ type: "text-start", id: "refusal" });
            controller.enqueue({
              type: "text-delta",
              id: "refusal",
              delta: refusal,
            });
            controller.enqueue({ type: "text-end", id: "refusal" });
            controller.enqueue({
              type: "finish",
              finishReason: STOP,
              usage: ZERO_USAGE,
            });
            controller.close();
          },
        });

        return { stream };
      }

      const result = await model.doStream(allowed);
      const held = new Map<string, { start: StreamPart; text: string }>();

      const stream = result.stream.pipeThrough(
        new TransformStream<StreamPart, StreamPart>({
          async transform(part, controller) {
            if (part.type === "text-start") {
              held.set(part.id, { start: part, text: "" });

              return;
            }

            if (part.type === "text-delta") {
              const block = held.get(part.id);

              if (block) {
                block.text += part.delta;

                return;
              }
            }

            if (part.type === "text-end") {
              const block = held.get(part.id);

              if (block) {
                held.delete(part.id);

                const text = await checkOutput(allowed, block.text);

                controller.enqueue(block.start);

                if (text !== "") {
                  controller.enqueue({
                    type: "text-delta",
                    id: part.id,
                    delta: text,
                  });
                }

                controller.enqueue(part);

                return;
              }
            }

            controller.enqueue(part);
          },
        }),
      );

      return { ...result, stream };
    },
  };
}

/** What `guardTools` takes: the options of `guardText`. */
export type GuardToolsOptions = GuardTextOptions;

const isIterable = (value: unknown): value is AsyncIterable<unknown> =>
  typeof value === "object" && value !== null && Symbol.asyncIterator in value;

const jsonOf = (value: unknown): string =>
  typeof value === "string" ? value : JSON.stringify(value);

/** The redacted text as the value it replaces: a string stays one. */
function valueOf(original: unknown, redacted: string): unknown {
  if (typeof original === "string") {
    return redacted;
  }

  try {
    return JSON.parse(redacted);
  } catch {
    return redacted;
  }
}

/** How many tool results the run had before the step that made this call. */
function resultsBefore(context: unknown): number {
  const messages: unknown =
    typeof context === "object" && context !== null && "messages" in context
      ? context.messages
      : undefined;

  if (!Array.isArray(messages)) {
    return 0;
  }

  const list: readonly unknown[] = messages;
  let count = 0;

  for (const message of list) {
    if (
      typeof message === "object" &&
      message !== null &&
      "role" in message &&
      message.role === "tool" &&
      "content" in message &&
      Array.isArray(message.content)
    ) {
      count += message.content.length;
    }
  }

  return count;
}

/**
 * Wraps each tool's `execute` so the ai-guardrails policy runs on what the
 * model sends and on what the tool returns. The input is checked as JSON at the
 * `tool_input` stage. Its `toolDepth` is one more than the tool results in the
 * messages the SDK passes to the call, so it counts the run the call belongs
 * to, the calls of one step share a depth, and tools that several runs share
 * keep separate counts. A `block` skips the tool and returns the refusal as its
 * output, a `redact` runs it on the rewritten input. The output is checked at
 * the `tool_output` stage the same way, with the injection heuristics, so
 * injected instructions in a web page or a document the tool fetched never
 * reach the model as they came. A stage without its own policy uses the
 * `output` policy for `tool_input` and the `input` policy for `tool_output`. A
 * tool without `execute` is left alone.
 *
 * A check that cannot run blocks the stage unless `failOpen` is set.
 */
export function guardTools<TOOLS extends ToolSet>(
  tools: TOOLS,
  guardrails: Pick<AiGuardrails, "check">,
  options: GuardToolsOptions,
): TOOLS {
  const refusal = options.refusal ?? DEFAULT_REFUSAL;

  const run = async (
    stage: GuardrailStage,
    text: string,
    toolDepth: number,
  ): Promise<GuardrailVerdict> => {
    const checked = await guardrails.check({
      agent: options.agent,
      stage,
      text,
      toolDepth,
      ...(options.organizationId
        ? { organizationId: options.organizationId }
        : {}),
      ...(options.chatId ? { chatId: options.chatId } : {}),
    });

    return checked.ok
      ? checked.data
      : unavailableVerdict(text, options.failOpen);
  };

  const guardOutput = async (value: unknown, toolDepth: number) => {
    const text = jsonOf(value);

    if (text === "") {
      return value;
    }

    const verdict = await run("tool_output", text, toolDepth);

    if (verdict.decision === "block") {
      return refusal;
    }

    return verdict.decision === "redact" ? valueOf(value, verdict.text) : value;
  };

  const entries = Object.entries(tools).map(([name, tool]) => {
    const { execute } = tool;

    if (execute === undefined) {
      return [name, tool] as const;
    }

    const guarded = {
      ...tool,
      execute: async (input: unknown, context: unknown) => {
        const toolDepth = resultsBefore(context) + 1;
        const checked = await run("tool_input", jsonOf(input), toolDepth);

        if (checked.decision === "block") {
          return refusal;
        }

        const next =
          checked.decision === "redact" ? valueOf(input, checked.text) : input;

        // SAFETY: `execute` is the tool's own function; the SDK calls the
        // wrapper with the arguments it would pass to it.
        const result: unknown = await (
          execute as (input: unknown, context: unknown) => unknown
        )(next, context);

        if (!isIterable(result)) {
          return guardOutput(result, toolDepth);
        }

        return (async function* guardedStream() {
          for await (const chunk of result) {
            yield await guardOutput(chunk, toolDepth);
          }
        })();
      },
    };

    return [name, guarded] as const;
  });

  // SAFETY: each entry keeps its tool's name and shape; only `execute` is
  // wrapped, and its input and output types are the tool's own.
  return Object.fromEntries(entries) as TOOLS;
}
