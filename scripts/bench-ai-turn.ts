import { readFileSync, writeFileSync } from "node:fs";
import path from "node:path";

import type {
  TurnTimingEvent,
  TurnTimingPhase,
} from "../packages/better-supabase/src/ai-sdk/turn-timing.ts";
import type { AiChat } from "../packages/better-supabase/src/blocks/ai-chat/contract.ts";
import type { BlockTransport } from "../packages/better-supabase/src/core/block-transport.ts";
import type { McpTimingEvent } from "../packages/better-supabase/src/mcp/mcp-types.ts";
import type { StreamStore } from "../packages/better-supabase/src/streams/store.ts";

import { createAssistant } from "../packages/better-supabase/src/ai-sdk/chat/assistant.ts";
import { createAiChat } from "../packages/better-supabase/src/blocks/ai-chat/ai-chat.ts";
import { createSupabase } from "../packages/better-supabase/src/core/define.ts";
import {
  AsyncResult,
  ok,
} from "../packages/better-supabase/src/core/result.ts";
import {
  createMcp,
  defineTool,
  MCP_PROTOCOL_VERSION,
} from "../packages/better-supabase/src/mcp/index.ts";
import { createTestSigner } from "../packages/better-supabase/src/testing/jwt.ts";
import { schema } from "../packages/better-supabase/tests/fixtures/generated-camel.ts";

const ROOT = path.resolve(import.meta.dirname, "..");
const BASELINE_PATH = path.join(ROOT, "tests/bundle/ai-turn-baseline.json");

const ITERATIONS = 25;
const MARGIN = 1.5;
const NOISE_FLOOR_MS = 2;

const CHAT_ID = "11111111-1111-4111-8111-111111111111";
const ORG_ID = "22222222-2222-4222-8222-222222222222";
const USER_ID = "33333333-3333-4333-8333-333333333333";
const USER_MSG_ID = "44444444-4444-4444-8444-444444444444";
const ASSISTANT_MSG_ID = "55555555-5555-4555-8555-555555555555";
const STREAM_ID = "66666666-6666-4666-8666-666666666666";
const RUN_ID = "77777777-7777-4777-8777-777777777777";
const NOW_ISO = "2026-12-30T00:00:00.000Z";

interface PhaseStats {
  readonly p50Ms: number;
  readonly p95Ms: number;
}

interface AiTurnBaseline {
  readonly node: string;
  readonly platform: string;
  readonly recordedAt: string;
  readonly mode: "in-process" | "local-stack";
  readonly iterations: number;
  readonly aiTurn: {
    readonly roundTripsPerTurn: number;
    readonly totalP50Ms: number;
    readonly totalP95Ms: number;
    readonly phases: Readonly<Record<TurnTimingPhase, PhaseStats>>;
  };
  readonly mcp: {
    readonly initialize: {
      readonly p50Ms: number;
      readonly responseBytes: number;
    };
    readonly toolsList: {
      readonly p50Ms: number;
      readonly responseBytes: number;
    };
    readonly toolsCall: {
      readonly p50Ms: number;
      readonly responseBytes: number;
    };
  };
}

interface CountedChats {
  readonly chats: AiChat;
  readonly reset: () => number;
}

interface McpMethodBucket {
  readonly durations: number[];
  bytes: number;
}

interface McpMethodBuckets {
  readonly initialize: McpMethodBucket;
  readonly "tools/list": McpMethodBucket;
  readonly "tools/call": McpMethodBucket;
}

type RpcBody =
  | {
      readonly jsonrpc: "2.0";
      readonly id: number;
      readonly method: "initialize";
      readonly params: { readonly protocolVersion: string };
    }
  | {
      readonly jsonrpc: "2.0";
      readonly id: number;
      readonly method: "tools/list";
      readonly params: Readonly<Record<string, never>>;
    }
  | {
      readonly jsonrpc: "2.0";
      readonly id: number;
      readonly method: "tools/call";
      readonly params: {
        readonly name: string;
        readonly arguments: Readonly<Record<string, never>>;
      };
    };

function roundMs(value: number): number {
  return Math.max(0, Math.round(value * 100) / 100);
}

function percentile(samples: readonly number[], p: number): number {
  if (samples.length === 0) {
    return 0;
  }

  const sorted = [...samples].toSorted((a, b) => a - b);

  const index = Math.min(
    sorted.length - 1,
    Math.max(0, Math.ceil((p / 100) * sorted.length) - 1),
  );

  return roundMs(sorted[index] ?? 0);
}

function createMemoryStreamStore(): StreamStore {
  return {
    apiVersion: 1,
    name: "bench-memory",
    open: () => AsyncResult.from(() => Promise.resolve(ok(true))),
    append: (_id, fromIdx, chunks) =>
      AsyncResult.from(() =>
        Promise.resolve(
          ok({ next: fromIdx + chunks.length, cancelled: false }),
        ),
      ),
    read: () =>
      new ReadableStream<string>({
        start(controller) {
          controller.close();
        },
      }),
    status: () =>
      AsyncResult.from(() =>
        Promise.resolve(ok({ next: 0, closed: true, cancelled: false })),
      ),
    isCancelled: () => AsyncResult.from(() => Promise.resolve(ok(false))),
    close: () => AsyncResult.from(() => Promise.resolve(ok(true))),
    cancel: () => AsyncResult.from(() => Promise.resolve(ok(true))),
    purge: () => AsyncResult.from(() => Promise.resolve(ok(0))),
  };
}

function createCountedChats(): CountedChats {
  let roundTrips = 0;

  const chatRow = {
    id: CHAT_ID,
    tenant_id: ORG_ID,
    owner_id: USER_ID,
    project_id: null,
    agent_id: null,
    title: "",
    model: "openai/gpt-5-mini",
    visibility: "private",
    pinned: false,
    archived_at: null,
    is_temporary: false,
    expires_at: null,
    current_leaf_id: null,
    active_stream_id: null,
    active_run_id: null,
    last_message_at: NOW_ISO,
    created_at: NOW_ISO,
    updated_at: NOW_ISO,
  };

  const transport: BlockTransport = {
    call(_schema, fn) {
      roundTrips += 1;

      switch (fn) {
        case "get_ai_chat":
        case "create_ai_chat": {
          return Promise.resolve(chatRow);
        }

        case "allowed_ai_models": {
          return Promise.resolve([
            {
              id: "openai/gpt-5-mini",
              provider: "openai",
              label: "GPT-5 Mini",
              enabled: true,
              capabilities: [],
            },
          ]);
        }

        case "append_ai_user_message": {
          return Promise.resolve({
            message_id: USER_MSG_ID,
            parent_id: null,
            created: true,
          });
        }

        case "ai_message_path": {
          return Promise.resolve([]);
        }

        case "claim_ai_chat_stream": {
          return Promise.resolve({
            claimed: true,
            stream_id: STREAM_ID,
            run_id: RUN_ID,
            displaced: null,
          });
        }

        case "upsert_ai_assistant_message": {
          return Promise.resolve({
            message_id: ASSISTANT_MSG_ID,
            parent_id: USER_MSG_ID,
            created: true,
          });
        }

        case "release_ai_chat_stream": {
          return Promise.resolve(true);
        }

        default: {
          return Promise.reject(new Error(`Unexpected benchmark RPC: ${fn}`));
        }
      }
    },
  };

  const chats = createAiChat({ transport, service: transport });

  return {
    chats,
    reset: () => {
      const value = roundTrips;

      roundTrips = 0;

      return value;
    },
  };
}

async function measureAiTurns(): Promise<AiTurnBaseline["aiTurn"]> {
  const phaseSamples: Record<TurnTimingPhase, number[]> = {
    prepare: [],
    claim: [],
    save: [],
    release: [],
  };

  const totals: number[] = [];
  let roundTripsPerTurn = 0;

  const { chats, reset } = createCountedChats();
  const streams = createMemoryStreamStore();
  const pending: Promise<unknown>[] = [];

  const assistant = createAssistant({
    streams,
    defaultModel: "openai/gpt-5-mini",
    generateId: () => STREAM_ID,
    onTurnTiming: (event: TurnTimingEvent) => {
      phaseSamples[event.phase].push(event.durationMs);
    },
    run: () => ({
      stream: new ReadableStream({
        start(controller) {
          controller.enqueue({ type: "start" });
          controller.enqueue({ type: "text-start", id: "t1" });
          controller.enqueue({ type: "text-delta", id: "t1", text: "ok" });
          controller.enqueue({ type: "text-end", id: "t1" });
          controller.enqueue({
            type: "finish",
            finishReason: "stop",
            rawFinishReason: "stop",
            totalUsage: {
              inputTokens: 8,
              outputTokens: 1,
              totalTokens: 9,
              inputTokenDetails: {
                noCacheTokens: 8,
                cacheReadTokens: 0,
                cacheWriteTokens: 0,
              },
              outputTokenDetails: { textTokens: 1, reasoningTokens: 0 },
            },
          });
          controller.close();
        },
      }),
    }),
  });

  const makeRequest = (): Request =>
    new Request("https://app.test/api/chat", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        id: CHAT_ID,
        message: {
          id: "u1",
          role: "user",
          parts: [{ type: "text", text: "Ping" }],
        },
      }),
    });

  // Warm one turn before collecting samples.
  const warmup = await assistant.respond(makeRequest(), {
    chats,
    organizationId: ORG_ID,
    userId: USER_ID,
    waitUntil: (promise) => {
      pending.push(promise);
    },
  });

  const warmupBody = await warmup.text();

  if (warmup.status !== 200) {
    throw new Error(
      `Warmup assistant turn failed with ${String(warmup.status)}: ${warmupBody}`,
    );
  }

  await Promise.all(pending.splice(0));
  reset();
  phaseSamples.prepare.length = 0;
  phaseSamples.claim.length = 0;
  phaseSamples.save.length = 0;
  phaseSamples.release.length = 0;

  for (let index = 0; index < ITERATIONS; index += 1) {
    const startedAt = performance.now();

    const response = await assistant.respond(makeRequest(), {
      chats,
      organizationId: ORG_ID,
      userId: USER_ID,
      waitUntil: (promise) => {
        pending.push(promise);
      },
    });

    const body = await response.text();

    if (response.status !== 200) {
      throw new Error(
        `Benchmark assistant turn failed with ${String(response.status)}: ${body}`,
      );
    }

    await Promise.all(pending.splice(0));
    totals.push(roundMs(performance.now() - startedAt));
    roundTripsPerTurn = reset();
  }

  return {
    roundTripsPerTurn,
    totalP50Ms: percentile(totals, 50),
    totalP95Ms: percentile(totals, 95),
    phases: {
      prepare: {
        p50Ms: percentile(phaseSamples.prepare, 50),
        p95Ms: percentile(phaseSamples.prepare, 95),
      },
      claim: {
        p50Ms: percentile(phaseSamples.claim, 50),
        p95Ms: percentile(phaseSamples.claim, 95),
      },
      save: {
        p50Ms: percentile(phaseSamples.save, 50),
        p95Ms: percentile(phaseSamples.save, 95),
      },
      release: {
        p50Ms: percentile(phaseSamples.release, 50),
        p95Ms: percentile(phaseSamples.release, 95),
      },
    },
  };
}

async function measureMcp(): Promise<AiTurnBaseline["mcp"]> {
  const projectUrl = "https://abcdefghijklmnopqrst.supabase.co";
  const signer = await createTestSigner();

  const token = await signer.sign({ sub: CHAT_ID, role: "authenticated" });

  const byMethod: McpMethodBuckets = {
    initialize: { durations: [], bytes: 0 },
    "tools/list": { durations: [], bytes: 0 },
    "tools/call": { durations: [], bytes: 0 },
  };

  const mcp = createMcp(createSupabase(schema), {
    env: {
      url: projectUrl,
      publishableKey: "sb_publishable_test",
      jwksUrl: new URL(`${projectUrl}/auth/v1/.well-known/jwks.json`),
    },
    auth: { jwks: signer.jwks },
    name: "bench-mcp",
    version: "1.0.0",
    onTiming: (event: McpTimingEvent) => {
      if (
        event.method === "initialize" ||
        event.method === "tools/list" ||
        event.method === "tools/call"
      ) {
        const bucket = byMethod[event.method];

        bucket.durations.push(event.durationMs);
        bucket.bytes = event.responseBytes ?? bucket.bytes;
      }
    },
    tools: [
      defineTool({
        name: "ping_item",
        description: "Returns a compact item payload.",
        permission: null,
        run: () => ({ id: "1", status: "ok" }),
      }),
    ],
  });

  const send = (body: RpcBody): Promise<Response> =>
    mcp.endpoint(
      new Request("https://tools.test/mcp", {
        method: "POST",
        headers: {
          authorization: `Bearer ${token}`,
          "content-type": "application/json",
          "mcp-protocol-version": "2025-06-18",
        },
        body: JSON.stringify(body),
      }),
    );

  // Warm JWKS verification and tool registry once.
  await send({
    jsonrpc: "2.0",
    id: 0,
    method: "initialize",
    params: { protocolVersion: MCP_PROTOCOL_VERSION },
  });
  byMethod.initialize.durations.length = 0;

  for (let index = 1; index <= ITERATIONS; index += 1) {
    await send({
      jsonrpc: "2.0",
      id: index * 10 + 1,
      method: "initialize",
      params: { protocolVersion: MCP_PROTOCOL_VERSION },
    });
    await send({
      jsonrpc: "2.0",
      id: index * 10 + 2,
      method: "tools/list",
      params: {},
    });
    await send({
      jsonrpc: "2.0",
      id: index * 10 + 3,
      method: "tools/call",
      params: { name: "ping_item", arguments: {} },
    });
  }

  return {
    initialize: {
      p50Ms: percentile(byMethod.initialize.durations, 50),
      responseBytes: byMethod.initialize.bytes,
    },
    toolsList: {
      p50Ms: percentile(byMethod["tools/list"].durations, 50),
      responseBytes: byMethod["tools/list"].bytes,
    },
    toolsCall: {
      p50Ms: percentile(byMethod["tools/call"].durations, 50),
      responseBytes: byMethod["tools/call"].bytes,
    },
  };
}

const current: AiTurnBaseline = {
  node: process.version,
  platform: `${process.platform}-${process.arch}`,
  recordedAt: new Date().toISOString(),
  mode: "in-process",
  iterations: ITERATIONS,
  aiTurn: await measureAiTurns(),
  mcp: await measureMcp(),
};

if (process.argv.includes("--write")) {
  writeFileSync(BASELINE_PATH, `${JSON.stringify(current, null, 2)}\n`);
  process.stdout.write(`Wrote ${path.relative(ROOT, BASELINE_PATH)}\n`);
} else if (process.argv.includes("--check")) {
  // SAFETY: this script writes tests/bundle/ai-turn-baseline.json in this shape.
  const recorded = JSON.parse(
    readFileSync(BASELINE_PATH, "utf-8"),
  ) as AiTurnBaseline;

  const failures: string[] = [];

  if (current.aiTurn.roundTripsPerTurn > recorded.aiTurn.roundTripsPerTurn) {
    failures.push(
      `aiTurn.roundTripsPerTurn grew from ${String(recorded.aiTurn.roundTripsPerTurn)} to ${String(current.aiTurn.roundTripsPerTurn)}`,
    );
  }

  const sameMachine =
    recorded.platform === current.platform &&
    recorded.node.split(".")[0] === current.node.split(".")[0];

  if (sameMachine) {
    const turnCeiling = recorded.aiTurn.totalP50Ms * MARGIN + NOISE_FLOOR_MS;

    if (current.aiTurn.totalP50Ms > turnCeiling) {
      failures.push(
        `aiTurn.totalP50Ms ${String(current.aiTurn.totalP50Ms)} ms exceeded ${String(roundMs(turnCeiling))} ms`,
      );
    }

    const mcpCeiling = recorded.mcp.toolsCall.p50Ms * MARGIN + NOISE_FLOOR_MS;

    if (current.mcp.toolsCall.p50Ms > mcpCeiling) {
      failures.push(
        `mcp.toolsCall.p50Ms ${String(current.mcp.toolsCall.p50Ms)} ms exceeded ${String(roundMs(mcpCeiling))} ms`,
      );
    }
  }

  if (failures.length > 0) {
    process.stderr.write(`${failures.join("\n")}\n`);
    process.exitCode = 1;
  } else {
    process.stdout.write("bench:ai-turn within baseline\n");
  }
}

process.stdout.write(`${JSON.stringify(current, null, 2)}\n`);
