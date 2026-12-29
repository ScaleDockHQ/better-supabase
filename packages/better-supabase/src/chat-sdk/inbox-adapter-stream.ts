import type { RawMessage } from "chat";

import type { Inbox } from "../blocks/inbox/contract.ts";
import type { InboxMessage } from "../blocks/inbox/types.ts";
import type {
  InboxAdapter,
  InboxAdapterOptions,
  InboxThread,
} from "./inbox-adapter-types.ts";

import { randomToken } from "../core/block-helpers.ts";
import { writeToStore } from "../streams/tee.ts";
import { PREFIX, textOnly } from "./inbox-adapter-helpers.ts";
import { emptyMessage } from "./inbox-adapter-parts.ts";

export interface StreamReplyOptions {
  readonly inbox: Inbox;
  /** The name the typing indicator shows. */
  readonly userName: string;
  readonly options: Pick<
    InboxAdapterOptions,
    "streams" | "aiGeneratedStreams" | "reasoning"
  >;
  /** The parts of a thread id, remembered for later messages. */
  readonly remember: (threadId: string) => InboxThread;
  readonly rawOf: (
    message: InboxMessage,
    threadId: string,
  ) => RawMessage<InboxMessage>;
  readonly post: (
    threadId: string,
    body: string,
    format: "text" | "markdown",
    metadata?: Readonly<Record<string, unknown>>,
  ) => Promise<RawMessage<InboxMessage>>;
}

/**
 * The inbox adapter's `stream`: shows the bot as typing while the source
 * writes, then posts one message with the text.
 */
export function streamReply({
  inbox,
  userName,
  options,
  remember,
  rawOf,
  post,
}: StreamReplyOptions): NonNullable<InboxAdapter["stream"]> {
  return async (threadId, source, streamOptions) => {
    const { conversationId, inboxId } = remember(threadId);
    let text = "";
    let reasoning = "";

    const chunks = textOnly(
      (async function* withoutReasoning() {
        for await (const chunk of source) {
          if (typeof chunk !== "string" && chunk.type === "reasoning") {
            reasoning += chunk.text;
          } else {
            yield chunk;
          }
        }
      })(),
    );

    const store = options.streams;

    const streamId = store
      ? `${PREFIX}${conversationId}:${randomToken(9)}`
      : undefined;

    let failure: { readonly error: unknown } | undefined;

    const readable = new ReadableStream<string>({
      async start(controller) {
        try {
          for await (const chunk of chunks) {
            if (streamOptions?.signal?.aborted) {
              break;
            }

            text += chunk;
            controller.enqueue(chunk);
          }
        } catch (error) {
          // Kept for after the typing indicator and the partial post; the
          // stream store turns a source's error into a result and drops it.
          failure = { error };
        }

        controller.close();
      },
    });

    await inbox.conversations.typing({
      conversationId,
      typing: true,
      actor: userName,
    });

    try {
      if (store && streamId) {
        await writeToStore(store, streamId, readable);
      } else {
        const reader = readable.getReader();

        while (!(await reader.read()).done) {
          // Every chunk is read so the producer can finish.
        }
      }
    } finally {
      await inbox.conversations.typing({
        conversationId,
        typing: false,
        actor: userName,
      });
    }

    if (text.trim().length === 0) {
      if (failure !== undefined) {
        throw failure.error;
      }

      // Nothing to post: answer with a message that was never stored, so the
      // Chat SDK does not fall back to posting the stream again.
      return rawOf(emptyMessage(conversationId, inboxId), threadId);
    }

    const metadata = {
      ...(streamId === undefined ? {} : { stream_id: streamId }),
      ...(options.aiGeneratedStreams === false ? {} : { ai_generated: true }),
      ...(options.reasoning === "metadata" && reasoning.length > 0
        ? { reasoning }
        : {}),
    };

    if (failure !== undefined) {
      // The contact read this text while it streamed, so the conversation
      // keeps it. The caller still gets the error that cut the stream short.
      await post(threadId, text, "markdown", {
        ...metadata,
        stream_interrupted: true,
      }).catch(() => undefined);

      throw failure.error;
    }

    return post(threadId, text, "markdown", metadata);
  };
}
