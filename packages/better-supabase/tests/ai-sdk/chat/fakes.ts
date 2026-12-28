import type { UIMessage } from "ai";
import type { Mock } from "vitest";

import { streamText } from "ai";
import { convertArrayToReadableStream, MockLanguageModelV4 } from "ai/test";
import { Temporal } from "temporal-polyfill";
import { vi } from "vitest";

import type {
  AssistantContext,
  AssistantOptions,
  Assistant,
} from "../../../src/ai-sdk/chat/index.ts";
import type {
  AiChat,
  AiChatRecord,
  AiDisplacedRun,
  AiMessage,
  AiStoredMessage,
} from "../../../src/blocks/ai-chat/index.ts";
import type { DbError } from "../../../src/core/errors.ts";
import type { StreamStore } from "../../../src/streams/index.ts";

import { createAssistant } from "../../../src/ai-sdk/chat/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import { redisStreamStore } from "../../../src/streams/redis/index.ts";
import { fakeRedis } from "../../streams/fakes.ts";

const NOW = Temporal.Instant.from("2030-01-01T00:00:00Z");
const result = <T>(value: T) => AsyncResult.from(async () => ok(value));
const failure = (error: DbError) => AsyncResult.from(async () => err(error));

export function record(
  id: string,
  over: Partial<AiChatRecord> = {},
): AiChatRecord {
  return {
    id,
    organizationId: "org",
    ownerId: "user",
    projectId: undefined,
    agentId: undefined,
    title: "",
    model: undefined,
    visibility: "private",
    pinned: false,
    archivedAt: undefined,
    temporary: false,
    expiresAt: undefined,
    leafId: undefined,
    activeStreamId: undefined,
    activeRunId: undefined,
    lastMessageAt: NOW,
    createdAt: NOW,
    updatedAt: NOW,
    ...over,
  };
}

interface FakeRun {
  readonly id: string;
  readonly chatId: string;
  readonly assistantMessageId: string | undefined;
}

interface FakeOptions {
  /** The ids of the runs, in claim order. Defaults to `run1`. */
  readonly runIds?: readonly string[];
  readonly models?: readonly string[];
  readonly claimed?: boolean;
  /** The run a claim takes the chat over from. */
  readonly displaced?: AiDisplacedRun;
  readonly getError?: DbError;
  /** Fails one block call with this error. */
  readonly failAt?: {
    readonly call:
      | "allowed"
      | "appendUser"
      | "path"
      | "claim"
      | "release"
      | "record"
      | "setSummary";
    readonly error: DbError;
  };
}

export interface FakeChats {
  readonly chats: AiChat;
  readonly raw: Map<string, AiChatRecord>;
  readonly tree: AiStoredMessage[];
  readonly seed: (
    message: AiMessage,
    parentId: string | undefined,
    extra?: Partial<AiStoredMessage>,
  ) => void;
  readonly released: unknown[];
  readonly saved: unknown[];
  readonly appended: unknown[];
  readonly moderated: unknown[];
  readonly stops: string[];
  readonly updates: unknown[];
  readonly runs: ReadonlyMap<string, FakeRun>;
  /** The writes in the order they were made: `claim`, `appendUser`, `release`. */
  readonly order: string[];
  /** What each `runs.claim` was called with. */
  readonly claims: unknown[];
  /** What each `chats.setSummary` was called with. */
  readonly summaries: unknown[];
}

export function fakeChats(options: FakeOptions = {}): FakeChats {
  const chats = new Map<string, AiChatRecord>();
  const tree: AiStoredMessage[] = [];

  const store = (
    message: AiMessage,
    parentId: string | undefined,
    extra: Partial<AiStoredMessage> = {},
  ) => {
    const at = tree.findIndex((entry) => entry.id === message.id);

    if (at !== -1) {
      tree.splice(at, 1);
    }

    tree.push({
      ...message,
      parentId,
      authorId: undefined,
      format: "canonical",
      native: undefined,
      model: undefined,
      status: "complete",
      createdAt: NOW,
      siblingCount: 1,
      siblingIndex: 0,
      ...extra,
    });
  };

  const released: unknown[] = [];
  const saved: unknown[] = [];
  const appended: unknown[] = [];
  const moderated: unknown[] = [];
  const stops: string[] = [];
  const updates: unknown[] = [];
  const runs = new Map<string, FakeRun>();
  const order: string[] = [];
  const claims: unknown[] = [];
  const summaries: unknown[] = [];

  const api = {
    chats: {
      get: (id: string) => {
        if (options.getError) {
          return failure(options.getError);
        }

        const chat = chats.get(id);

        return chat ? result(chat) : failure(dbError("not_found", "no chat"));
      },
      create: ({
        organizationId,
        input,
      }: {
        organizationId: string | null;
        input: {
          id: string;
          model?: string;
          agentId?: string;
          temporary?: boolean;
        };
      }) => {
        const chat = record(input.id, {
          organizationId: organizationId ?? undefined,
          model: input.model,
          agentId: input.agentId,
          temporary: input.temporary ?? false,
        });

        chats.set(chat.id, chat);

        return result(chat);
      },
      setSummary: (input: {
        chatId: string;
        summary: string;
        throughMessageId: string;
      }) => {
        summaries.push(input);

        if (options.failAt?.call === "setSummary") {
          return failure(options.failAt.error);
        }

        const chat = chats.get(input.chatId);

        if (chat) {
          chats.set(input.chatId, {
            ...chat,
            summary: {
              text: input.summary,
              throughMessageId: input.throughMessageId,
            },
          });
        }

        return result(true);
      },
    },
    models: {
      allowed: () =>
        options.failAt?.call === "allowed"
          ? failure(options.failAt.error)
          : result((options.models ?? []).map((id) => ({ id }))),
    },
    moderation: {
      record: ({ event }: { event: unknown }) => {
        moderated.push(event);

        return options.failAt?.call === "record"
          ? failure(options.failAt.error)
          : result(event);
      },
    },
    messages: {
      appendUser: ({
        chatId,
        message,
        ...opts
      }: { chatId: string; message: AiMessage } & {
        trigger?: string;
        messageId?: string;
        native?: unknown;
      }) => {
        order.push("appendUser");

        if (options.failAt?.call === "appendUser") {
          return failure(options.failAt.error);
        }

        appended.push(opts);

        if (opts.trigger === "regenerate-message") {
          return result({
            messageId: tree.find((m) => m.role === "user")?.id ?? "",
            parentId: undefined,
            created: false,
          });
        }

        const chat = chats.get(chatId);
        store(message, chat?.leafId);

        if (chat) {
          chats.set(chatId, { ...chat, leafId: message.id });
        }

        return result({
          messageId: message.id,
          parentId: chat?.leafId,
          created: true,
        });
      },
      path: ({ leafId }: { leafId?: string } = {}) => {
        if (options.failAt?.call === "path") {
          return failure(options.failAt.error);
        }

        const byId = new Map(tree.map((entry) => [entry.id, entry]));
        const branch: AiStoredMessage[] = [];

        for (
          let node = leafId === undefined ? tree.at(-1) : byId.get(leafId);
          node;
          node =
            node.parentId === undefined ? undefined : byId.get(node.parentId)
        ) {
          branch.unshift(node);
        }

        return result(branch);
      },
      saveAssistant: ({
        chatId,
        message,
        options: opts,
      }: {
        chatId: string;
        message: AiMessage;
        options: { parentId: string; native?: unknown; format?: string };
      }) => {
        saved.push({ chatId, message, opts });
        store(message, opts.parentId, {
          format: opts.format ?? "canonical",
          native: opts.native,
        });

        const owner = chats.get(chatId);

        if (owner) {
          chats.set(chatId, { ...owner, leafId: message.id });
        }

        return result({
          messageId: message.id,
          parentId: opts.parentId,
          created: true,
        });
      },
    },
    runs: {
      get: (runId: string) => {
        const run = runs.get(runId);

        return run ? result(run) : failure(dbError("not_found", "no run"));
      },
      update: (input: unknown) => {
        updates.push(input);

        return result({});
      },
      claim: (input: {
        chatId: string;
        streamId: string;
        messageId?: string;
      }) => {
        const { chatId, streamId, messageId } = input;

        order.push("claim");
        claims.push(input);

        if (options.failAt?.call === "claim") {
          return failure(options.failAt.error);
        }

        if (options.claimed === false) {
          return result({
            claimed: false,
            streamId: "other",
            runId: undefined,
          });
        }

        const chat = chats.get(chatId);

        if (chat) {
          chats.set(chatId, {
            ...chat,
            activeStreamId: streamId,
            activeRunId: "run1",
          });
        }

        const runId = options.runIds?.[runs.size] ?? "run1";
        runs.set(runId, { id: runId, chatId, assistantMessageId: messageId });

        return result({
          claimed: true,
          streamId,
          runId,
          ...(options.displaced === undefined
            ? {}
            : { displaced: options.displaced }),
        });
      },
      release: ({
        chatId,
        streamId,
        ...opts
      }: {
        chatId: string;
        streamId: string;
      }) => {
        order.push("release");
        released.push({ chatId, streamId, opts });

        return options.failAt?.call === "release"
          ? failure(options.failAt.error)
          : result(true);
      },
      stop: (chatId: string) => {
        stops.push(chatId);

        return chatId === "missing"
          ? failure(dbError("forbidden", "not yours"))
          : result(undefined);
      },
    },
  };

  return {
    // The fake implements the calls the assistant makes.
    chats: api as unknown as AiChat,
    raw: chats,
    tree,
    seed: store,
    released,
    saved,
    appended,
    moderated,
    stops,
    updates,
    runs,
    order,
    claims,
    summaries,
  };
}

export function mockModel(text = "Hello there"): MockLanguageModelV4 {
  return new MockLanguageModelV4({
    doStream: async () => ({
      stream: convertArrayToReadableStream([
        { type: "stream-start", warnings: [] },
        { type: "text-start", id: "t" },
        { type: "text-delta", id: "t", delta: text },
        { type: "text-end", id: "t" },
        {
          type: "finish",
          finishReason: { unified: "stop", raw: "stop" },
          usage: {
            inputTokens: { total: 7, noCache: 7, cacheRead: 0, cacheWrite: 0 },
            outputTokens: { total: 3, text: 3, reasoning: 0 },
          },
          providerMetadata: { gateway: { generationId: "gen_1" } },
        },
      ]),
    }),
  });
}

/** What the gateway reports for one step of `loopModel`. */
export interface GatewayStep {
  readonly generationId: string;
  readonly cost?: string;
  readonly marketCost?: string;
}

/**
 * A model that calls the `lookup` tool once per step and answers with text in
 * the last one, each step with its own gateway generation.
 */
export function loopModel(steps: readonly GatewayStep[]): MockLanguageModelV4 {
  let call = 0;

  return new MockLanguageModelV4({
    doStream: async () => {
      const index = call;
      call += 1;

      const last = index >= steps.length - 1;

      return {
        stream: convertArrayToReadableStream([
          { type: "stream-start", warnings: [] },
          ...(last
            ? [
                { type: "text-start", id: "t" } as const,
                { type: "text-delta", id: "t", delta: "Done" } as const,
                { type: "text-end", id: "t" } as const,
              ]
            : [
                {
                  type: "tool-call",
                  toolCallId: `call${index}`,
                  toolName: "lookup",
                  input: "{}",
                } as const,
              ]),
          {
            type: "finish",
            finishReason: last
              ? { unified: "stop", raw: "stop" }
              : { unified: "tool-calls", raw: "tool_calls" },
            usage: {
              inputTokens: {
                total: 10,
                noCache: 4,
                cacheRead: 5,
                cacheWrite: 1,
              },
              outputTokens: { total: 4, text: 3, reasoning: 1 },
            },
            providerMetadata: { gateway: { ...steps[index] } },
          },
        ]),
      };
    },
  });
}

export const userMessage = (id = "u1", text = "Hi"): UIMessage => ({
  id,
  role: "user",
  parts: [{ type: "text", text }],
});

export const post = (body: unknown): Request =>
  new Request("https://app.test/api/chat", {
    method: "POST",
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

export interface AssistantSetup {
  readonly assistant: Assistant;
  readonly context: AssistantContext;
  readonly fake: FakeChats;
  readonly pending: Promise<unknown>[];
  readonly streams: StreamStore;
  readonly run: Mock<AssistantOptions["run"]>;
}

export function setup(
  over: Partial<AssistantOptions> = {},
  fake: FakeChats = fakeChats(),
): AssistantSetup {
  const { client } = fakeRedis();
  const streams = redisStreamStore({ client });
  const pending: Promise<unknown>[] = [];

  const context: AssistantContext = {
    chats: fake.chats,
    userId: "user",
    organizationId: "org",
    waitUntil: (promise) => pending.push(promise),
  };

  let ids = 0;

  const run = vi.fn<AssistantOptions["run"]>((args) =>
    streamText({
      model: mockModel(),
      messages: args.messages,
      abortSignal: args.abortSignal,
      providerOptions: args.providerOptions,
    }),
  );

  const assistant = createAssistant({
    streams,
    run,
    defaultModel: "openai/gpt-5",
    generateId: () => `id${(ids += 1)}`,
    ...over,
  });

  return { assistant, context, fake, pending, streams, run };
}
