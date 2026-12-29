import type { LanguageModelMiddleware } from "ai";

import type {
  AiChat,
  AiModerationAction,
  AiModerationStage,
} from "../../blocks/ai-chat/ai-chat.ts";

import { DbException } from "../../core/db-exception.ts";

/** What a moderation check says about a text. */
export interface ModerationVerdict {
  readonly action: AiModerationAction;
  readonly category: string;
  readonly score?: number;
}

export interface ModerationMiddlewareOptions {
  readonly chats: AiChat;
  readonly organizationId: string;
  readonly chatId?: string;
  readonly userId?: string;
  /** Checks the last user message (`input`) and the answer (`output`). */
  readonly check: (
    text: string,
    stage: Extract<AiModerationStage, "input" | "output">,
  ) => Promise<ModerationVerdict | undefined>;
}

/** Thrown by the moderation middleware when a check blocks the input or output. */
export class ModerationBlockedError extends Error {
  readonly category: string;
  readonly stage: AiModerationStage;
  constructor(stage: AiModerationStage, category: string) {
    super(`The ${stage} was blocked by moderation (${category})`);
    this.name = "ModerationBlockedError";
    this.stage = stage;
    this.category = category;
  }
}

type Prompt = Parameters<
  NonNullable<LanguageModelMiddleware["transformParams"]>
>[0]["params"]["prompt"];

function lastUserText(prompt: Prompt): string {
  for (let index = prompt.length - 1; index >= 0; index -= 1) {
    const message = prompt[index];

    if (message?.role !== "user") {
      continue;
    }

    return message.content
      .flatMap((part) => (part.type === "text" ? [part.text] : []))
      .join("\n");
  }

  return "";
}

/**
 * A language model middleware that checks the user's message before the model
 * runs and the answer after it, records every verdict but `allow` in the
 * ai-chat moderation log, and throws `ModerationBlockedError` on `block`. A
 * streamed answer has reached the client when its check runs, so a blocked
 * stream ends with an error part instead of the text vanishing.
 */
export function moderationMiddleware(
  options: ModerationMiddlewareOptions,
): LanguageModelMiddleware {
  const judge = async (
    text: string,
    stage: "input" | "output",
  ): Promise<ModerationVerdict | undefined> => {
    if (text.trim() === "") {
      return undefined;
    }

    const verdict = await options.check(text, stage);

    if (verdict === undefined || verdict.action === "allow") {
      return verdict;
    }

    const recorded = await options.chats.moderation.record({
      event: {
        organizationId: options.organizationId,
        stage,
        action: verdict.action,
        category: verdict.category,
        ...(options.chatId === undefined ? {} : { chatId: options.chatId }),
        ...(options.userId === undefined ? {} : { userId: options.userId }),
        ...(verdict.score === undefined ? {} : { score: verdict.score }),
      },
    });

    if (!recorded.ok) {
      throw new DbException(recorded.error);
    }

    return verdict;
  };

  return {
    transformParams: async ({ params }) => {
      const verdict = await judge(lastUserText(params.prompt), "input");

      if (verdict?.action === "block") {
        throw new ModerationBlockedError("input", verdict.category);
      }

      return params;
    },
    wrapGenerate: async ({ doGenerate }) => {
      const result = await doGenerate();

      const text = result.content
        .flatMap((part) => (part.type === "text" ? [part.text] : []))
        .join("");

      const verdict = await judge(text, "output");

      if (verdict?.action === "block") {
        throw new ModerationBlockedError("output", verdict.category);
      }

      return result;
    },
    wrapStream: async ({ doStream }) => {
      const result = await doStream();
      let text = "";

      type Part =
        typeof result.stream extends ReadableStream<infer P> ? P : never;

      const checked = result.stream.pipeThrough(
        new TransformStream<Part, Part>({
          transform(part, controller) {
            if (part.type === "text-delta") {
              text += part.delta;
            }

            controller.enqueue(part);
          },
          async flush(controller) {
            const verdict = await judge(text, "output");

            if (verdict?.action === "block") {
              controller.enqueue({
                type: "error",
                error: new ModerationBlockedError("output", verdict.category),
              });
            }
          },
        }),
      );

      return { ...result, stream: checked };
    },
  };
}
