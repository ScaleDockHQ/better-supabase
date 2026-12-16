import type { ToolSet } from "ai";

import { isStepCount, jsonSchema, streamText, tool } from "ai";
import { convertArrayToReadableStream, MockLanguageModelV4 } from "ai/test";

import type { AssistantOptions } from "../../../src/ai-sdk/chat/index.ts";
import type { ProtocolCaller } from "../../../src/ai-sdk/protocols/index.ts";
import type { AuthSession } from "../../../src/auth/view.ts";
import type { FakeChats } from "../chat/fakes.ts";

import { fakeChats, setup } from "../chat/fakes.ts";

export const THREAD = "0190f3a0-0000-7000-8000-000000000001";

export const RUN_IDS: readonly string[] = [
  "0190f3a0-0000-7000-8000-0000000000a1",
  "0190f3a0-0000-7000-8000-0000000000a2",
  "0190f3a0-0000-7000-8000-0000000000a3",
];

/** A signed-in user; `claims` adds what makes an agent or OAuth client. */
export const userSession = (
  claims: Record<string, unknown> = {},
  extra: Record<string, unknown> = {},
): AuthSession =>
  // SAFETY: a test session with the fields the handlers read.
  ({
    kind: "user",
    user: { id: "user" },
    claims: { sub: "user", ...claims },
    ...extra,
  }) as unknown as AuthSession;

export const keySession: AuthSession = {
  kind: "apiKey",
  keyId: "key1",
  name: "CI",
  organizationId: "org",
  userId: "user",
  scopes: [],
};

type Part =
  Awaited<
    ReturnType<MockLanguageModelV4["doStream"]>
  >["stream"] extends ReadableStream<infer P>
    ? P
    : never;

export const textParts = (...deltas: readonly string[]): Part[] => [
  { type: "text-start", id: "t" },
  ...deltas.map((delta): Part => ({ type: "text-delta", id: "t", delta })),
  { type: "text-end", id: "t" },
];

export const callParts = (
  toolCallId: string,
  toolName: string,
  input: unknown,
): Part[] => [
  { type: "tool-call", toolCallId, toolName, input: JSON.stringify(input) },
];

const finish = (
  unified: "stop" | "tool-calls" | "length" | "content-filter",
): Part => ({
  type: "finish",
  finishReason: { unified, raw: unified },
  usage: {
    inputTokens: { total: 7, noCache: 5, cacheRead: 2, cacheWrite: 0 },
    outputTokens: { total: 3, text: 2, reasoning: 1 },
  },
});

/** A model that answers each step with the next list of parts. */
export function scripted(
  steps: readonly (readonly Part[])[],
  reason?: "length" | "content-filter",
): MockLanguageModelV4 {
  let step = 0;

  return new MockLanguageModelV4({
    doStream: async () => {
      const parts = steps[step] ?? [];
      step += 1;

      const calls = parts.some(({ type }) => type === "tool-call");

      return {
        stream: convertArrayToReadableStream<Part>([
          { type: "stream-start", warnings: [] },
          ...parts,
          finish(reason ?? (calls ? "tool-calls" : "stop")),
        ]),
      };
    },
  });
}

export const weather: ToolSet = {
  weather: tool({
    inputSchema: jsonSchema<{ city: string }>({ type: "object" }),
    execute: async ({ city }) => ({ city, degrees: 21 }),
  }),
};

export const transfer: ToolSet = {
  transfer: tool({
    inputSchema: jsonSchema<{ amount: number }>({ type: "object" }),
    execute: async ({ amount }) => ({ paid: amount }),
  }),
};

/** `run` of an app: the caller's tools first, then the app's own. */
export const runWith =
  (
    model: MockLanguageModelV4,
    tools: ToolSet = {},
    approve: readonly string[] = [],
  ): AssistantOptions["run"] =>
  (args) =>
    streamText({
      model,
      messages: args.messages,
      abortSignal: args.abortSignal,
      tools: { ...args.clientTools, ...tools },
      stopWhen: isStepCount(5),
      toolApproval: Object.fromEntries(
        approve.map((name) => [name, "user-approval" as const]),
      ),
      ...args.caller?.settings,
    });

export interface ProtocolSetup {
  readonly fake: FakeChats;
  readonly made: ReturnType<typeof setup>;
  readonly caller: (session: AuthSession) => ProtocolCaller;
}

export function protocolSetup(
  run: AssistantOptions["run"],
  fake: FakeChats = fakeChats({ runIds: RUN_IDS }),
): ProtocolSetup {
  const made = setup({ run }, fake);

  return {
    fake,
    made,
    caller: (session) => ({ session, context: made.context }),
  };
}

export const postJson = (
  body: unknown,
  init: { readonly signal?: AbortSignal; readonly type?: string } = {},
): Request =>
  new Request("https://app.test/api/agent", {
    method: "POST",
    headers: { "content-type": init.type ?? "application/json" },
    body: typeof body === "string" ? body : JSON.stringify(body),
    ...(init.signal === undefined ? {} : { signal: init.signal }),
  });

/** The `data:` payloads of an SSE body. */
export async function framesOf(response: Response): Promise<string[]> {
  const text = await response.text();

  return text
    .split("\n\n")
    .filter((frame) => frame !== "")
    .map((frame) => frame.slice(frame.indexOf("data: ") + 6));
}

export async function eventsOf(
  response: Response,
): Promise<Record<string, unknown>[]> {
  const frames = await framesOf(response);

  return frames
    .filter((frame) => frame !== "[DONE]")
    .map((frame): Record<string, unknown> => JSON.parse(frame));
}
