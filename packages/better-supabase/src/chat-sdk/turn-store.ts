import type {
  TurnApprovalsInput,
  TurnClaim,
  TurnClaimInput,
  TurnDecision,
  TurnDecisionsInput,
  TurnExpireInput,
  TurnReleaseInput,
  TurnSaveInput,
  TurnStore,
} from "../ai-sdk/turn-store.ts";
import type { Inbox } from "../blocks/inbox/contract.ts";
import type { TurnStopState } from "./turn-stop.ts";

import { isRecord } from "../core/block-helpers.ts";
import { DbException } from "../core/errors.ts";
import {
  conversationOfThread,
  readTurnStop,
  TURN_STOP_TTL_MS,
  turnStopKey,
} from "./turn-stop.ts";

/** What a saved answer posts in the conversation. */
export interface InboxTurnMessage {
  /** The answer's id. A later save under the same id edits the first post. */
  readonly id: string;
  readonly body: string;
  /** Defaults to `markdown`. */
  readonly format?: "text" | "markdown";
  readonly metadata?: Readonly<Record<string, unknown>>;
}

/** The approval methods of a `TurnStore`, for a store that keeps them. */
export type InboxTurnApprovals = Pick<
  TurnStore,
  "requestApprovals" | "decisions" | "expireApprovals"
>;

export interface InboxTurnStoreOptions<MESSAGE = unknown> {
  /** `createInbox` on a service transport: the turn writes as the bot. */
  readonly inbox: Inbox;
  /** The bot's name on its messages (`metadata.author_name`). */
  readonly userName?: string;
  /**
   * What a saved answer posts, or `undefined` to post nothing yet. The default
   * reads an AI SDK message: it joins the text parts and posts nothing while
   * there is no text. A channel that cannot edit a sent message gets the first
   * post only, so return `undefined` there until the answer is final.
   */
  readonly message?: (
    message: MESSAGE,
    input: TurnSaveInput<MESSAGE>,
  ) => InboxTurnMessage | undefined;
  /**
   * Keeps the turn's tool approvals, such as the AI chat block's store. An
   * inbox has no approvals of its own: without this, a turn that asks for one
   * fails with an `InboxTurnApprovalsError`.
   */
  readonly approvals?: InboxTurnApprovals;
  /**
   * Where `inboxTurnStop` keeps a stop that arrived before the turn claimed the
   * conversation: the same state you give it. With it, the claim of the turn
   * the stop names answers `stopRequested`, and the turn ends without a pass.
   * Without it such a stop is lost.
   */
  readonly stops?: TurnStopState;
  /**
   * `false` keeps the first post of an answer: a later save under the same id
   * changes nothing. Use it on a channel that cannot edit a sent message, so a
   * turn that runs again never changes the text the contact received. Defaults
   * to `true`.
   */
  readonly edit?: boolean;
  /**
   * Called on every release with the turn's end state and usage, to meter it. A
   * workflow step may run twice, so key what it writes on the stream id.
   */
  readonly onRelease?: (input: TurnReleaseInput) => unknown;
}

/** Thrown when a turn asks for an approval and the store keeps none. */
export class InboxTurnApprovalsError extends Error {
  readonly code = "INBOX_TURN_APPROVALS_UNSUPPORTED";
  readonly threadId: string;

  constructor(threadId: string) {
    super(
      `The turn in ${threadId} asked for a tool approval, and inboxTurnStore keeps none: pass \`approvals\`, or give the agent no tool that needs one`,
    );
    this.name = "InboxTurnApprovalsError";
    this.threadId = threadId;
  }
}

function textOf(message: unknown): InboxTurnMessage | undefined {
  if (!isRecord(message) || typeof message["id"] !== "string") {
    throw new TypeError(
      "inboxTurnStore: the saved answer has no id; pass `message` to map it",
    );
  }

  const parts: unknown[] = Array.isArray(message["parts"])
    ? message["parts"]
    : [];

  const body = parts
    .map((part) =>
      isRecord(part) &&
      part["type"] === "text" &&
      typeof part["text"] === "string"
        ? part["text"]
        : "",
    )
    .join("")
    .trim();

  return body === "" ? undefined : { id: message["id"], body };
}

/**
 * A `TurnStore` on the inbox block, so a durable turn answers in a
 * conversation. The claim is the conversation's active stream
 * (`conversations.setActiveStream`): one turn holds a conversation at a time,
 * and staff and the contact see that the bot is writing. The answer is a bot
 * message whose `externalId` is `turn:<answer id>`, so a step that runs twice
 * posts once and a later pass edits that message. `threadId` is a conversation
 * id or an inbox thread id (`inbox:<inbox id>:<conversation id>`). An answer
 * that was stopped or failed carries `metadata.turn_status`. With `stops`, a
 * stop that `inboxTurnStop` recorded for the turn before its claim comes back
 * as `stopRequested`, and the release clears it.
 */
export function inboxTurnStore<MESSAGE = unknown>(
  options: InboxTurnStoreOptions<MESSAGE>,
): TurnStore<MESSAGE> {
  const { inbox, approvals, stops } = options;
  const toMessage = options.message ?? textOf;

  const activeStream = async (
    conversationId: string,
  ): Promise<string | null> => {
    const conversation = await inbox.conversations
      .getConversation(conversationId)
      .orThrow();

    return conversation.activeStreamId;
  };

  // Whether a stop waits for this turn: one recorded for its engine run, or
  // for the stream it claims.
  const stopped = async (input: TurnClaimInput): Promise<boolean> => {
    if (stops === undefined) {
      return false;
    }

    const request = await readTurnStop(stops, input.threadId);

    if (
      request === undefined ||
      !(
        (request.runId !== undefined &&
          request.runId === input.externalRunId) ||
        request.streamId === input.streamId
      )
    ) {
      return false;
    }

    // The request stays until the release, so a claim step that runs twice
    // answers the same. It names the stream from here on, which is what the
    // release knows.
    if (request.streamId !== input.streamId) {
      await stops.set(
        turnStopKey(input.threadId),
        { ...request, streamId: input.streamId },
        TURN_STOP_TTL_MS,
      );
    }

    return true;
  };

  const held = async (input: TurnClaimInput): Promise<TurnClaim> => ({
    claimed: true,
    streamId: input.streamId,
    ...((await stopped(input)) ? { stopRequested: true } : {}),
  });

  return {
    apiVersion: 1,
    claim: async (input): Promise<TurnClaim> => {
      const { threadId, streamId } = input;
      const conversationId = conversationOfThread(threadId);

      const claimed = await inbox.conversations.setActiveStream({
        conversationId,
        streamId,
      });

      if (claimed.ok) {
        return held(input);
      }

      if (claimed.error.hint !== "INBOX_STREAM_ACTIVE") {
        throw new DbException(claimed.error);
      }

      const holder = await activeStream(conversationId);

      // The holder released between the two calls: the thread is free again,
      // and the step's retry claims it.
      if (holder === null) {
        throw new DbException(claimed.error);
      }

      return holder === streamId
        ? held(input)
        : { claimed: false, streamId: holder };
    },
    save: async (input): Promise<void> => {
      const post = toMessage(input.message, input);

      if (post === undefined) {
        return;
      }

      const sent = await inbox.messages
        .send({
          conversationId: conversationOfThread(input.threadId),
          input: {
            body: post.body,
            format: post.format ?? "markdown",
            authorType: "bot",
            externalId: `turn:${post.id}`,
            metadata: {
              ...(options.userName === undefined
                ? {}
                : { author_name: options.userName }),
              ai_generated: true,
              ...(input.status === "complete"
                ? {}
                : { turn_status: input.status }),
              ...post.metadata,
            },
          },
        })
        .orThrow();

      if (options.edit !== false && sent.body !== post.body) {
        await inbox.messages
          .edit({ messageId: sent.id, body: post.body })
          .orThrow();
      }
    },
    requestApprovals: async (input: TurnApprovalsInput): Promise<void> => {
      if (approvals !== undefined) {
        await approvals.requestApprovals(input);

        return;
      }

      if (input.requests.length > 0) {
        throw new InboxTurnApprovalsError(input.threadId);
      }
    },
    decisions: async (input: TurnDecisionsInput): Promise<TurnDecision[]> =>
      approvals === undefined ? [] : approvals.decisions(input),
    expireApprovals: async (input: TurnExpireInput): Promise<TurnDecision[]> =>
      approvals === undefined ? [] : approvals.expireApprovals(input),
    release: async (input): Promise<void> => {
      const conversationId = conversationOfThread(input.threadId);

      // A release of a stream that no longer holds the conversation must not
      // free the turn that took it over.
      if ((await activeStream(conversationId)) === input.streamId) {
        await inbox.conversations
          .setActiveStream({ conversationId, streamId: null })
          .orThrow();
      }

      if (stops !== undefined) {
        const request = await readTurnStop(stops, input.threadId);

        if (request?.streamId === input.streamId) {
          await stops.delete(turnStopKey(input.threadId));
        }
      }

      await options.onRelease?.(input);
    },
  };
}
