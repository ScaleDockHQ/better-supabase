import type { ModelMessage, SystemModelMessage, ToolSet } from "ai";

/**
 * How long a provider keeps a marked prompt part. Anthropic offers five minutes
 * and one hour (`cacheControl.ttl`).
 */
export type PromptCacheTtl = "5m" | "1h";

/** Which prompt parts get an explicit cache marker. */
export interface PromptCacheMarkers {
  /**
   * Marks the last tool of `toolOrder`, which ends the tools every call shares.
   * Default `true` when `toolOrder` names a tool.
   */
  readonly tools?: boolean;
  /** Marks the first system message, the static one. Default `true`. */
  readonly system?: boolean;
  /** Default `1h`. */
  readonly ttl?: PromptCacheTtl;
}

/**
 * Prompt caching for the calls of one conversation. A provider caches the start
 * of a prompt in the order tools, system, messages, and a call reads the cache
 * only when that start is the same, byte for byte, as an earlier call's.
 */
export interface PromptCacheOptions {
  /**
   * The AI Gateway's automatic caching (`providerOptions.gateway.caching`),
   * which marks the messages for the provider. Default `auto`; `false` leaves
   * it out.
   */
  readonly caching?: "auto" | false;
  /**
   * The gateway session (`providerOptions.gateway.sessionId`). Calls with the
   * same id go to the provider that served the last one, so its cache stays
   * warm. Defaults to `chat:<chat id>` where the caller knows the chat.
   */
  readonly sessionId?: string;
  /**
   * The tools every call of the conversation shares, in the order they are sent
   * (`toolOrder` of the AI SDK). Tools left out follow in alphabetical order,
   * so a tool added during the conversation never moves an earlier one.
   */
  readonly toolOrder?: readonly string[];
  /**
   * Explicit markers on the last tool of `toolOrder` and on the first system
   * message. Default `true`; `false` leaves the prompt unmarked.
   */
  readonly markers?: boolean | PromptCacheMarkers;
}

/** `true` turns the defaults on, `false` or `undefined` turns caching off. */
export type PromptCache = boolean | PromptCacheOptions;

/** A prompt cache option with its defaults filled in. */
export interface ResolvedPromptCache {
  readonly caching: "auto" | undefined;
  readonly sessionId: string | undefined;
  readonly toolOrder: readonly string[] | undefined;
  /** The marker's lifetime, or `undefined` when that part is not marked. */
  readonly tools: PromptCacheTtl | undefined;
  readonly system: PromptCacheTtl | undefined;
}

/** The gateway session of a chat. */
export function chatSessionId(chatId: string): string {
  return `chat:${chatId}`;
}

/**
 * `cache` with its defaults, or `undefined` when caching is off. `chatId` gives
 * the session when the option names none.
 */
export function resolvePromptCache(
  cache: PromptCache | undefined,
  context: { readonly chatId?: string | undefined } = {},
): ResolvedPromptCache | undefined {
  if (cache === undefined || cache === false) {
    return undefined;
  }

  const options: PromptCacheOptions = cache === true ? {} : cache;

  const markers: PromptCacheMarkers | undefined =
    options.markers === false
      ? undefined
      : options.markers === true || options.markers === undefined
        ? {}
        : options.markers;

  const ttl = markers?.ttl ?? "1h";

  const sessionId =
    options.sessionId ??
    (context.chatId === undefined ? undefined : chatSessionId(context.chatId));

  const toolOrder =
    options.toolOrder === undefined || options.toolOrder.length === 0
      ? undefined
      : [...options.toolOrder];

  return {
    caching: options.caching === false ? undefined : "auto",
    sessionId,
    toolOrder,
    tools:
      markers === undefined || markers.tools === false || !toolOrder
        ? undefined
        : ttl,
    system: markers === undefined || markers.system === false ? undefined : ttl,
  };
}

/** The gateway options a prompt cache adds: `caching` and `sessionId`. */
export function promptCacheGatewayOptions(cache: ResolvedPromptCache): {
  readonly caching?: "auto";
  readonly sessionId?: string;
} {
  return {
    ...(cache.caching === undefined ? {} : { caching: cache.caching }),
    ...(cache.sessionId === undefined ? {} : { sessionId: cache.sessionId }),
  };
}

/**
 * The provider options that mark the end of a cached prompt part. Providers
 * other than Anthropic ignore the entry.
 */
export function cacheMarker(ttl: PromptCacheTtl = "1h"): {
  readonly anthropic: {
    readonly cacheControl: {
      readonly type: "ephemeral";
      readonly ttl: PromptCacheTtl;
    };
  };
} {
  return { anthropic: { cacheControl: { type: "ephemeral", ttl } } };
}

/**
 * `tools` with a cache marker on the last tool of `toolOrder` that exists. A
 * tool that carries its own `providerOptions` keeps them.
 */
export function markTools<TOOLS extends ToolSet>(
  tools: TOOLS,
  cache: ResolvedPromptCache | undefined,
): TOOLS {
  if (cache?.tools === undefined || cache.toolOrder === undefined) {
    return tools;
  }

  const name = cache.toolOrder.findLast((tool) => tools[tool] !== undefined);
  const last = name === undefined ? undefined : tools[name];

  if (name === undefined || last === undefined) {
    return tools;
  }

  return {
    ...tools,
    [name]: {
      ...last,
      providerOptions: { ...cacheMarker(cache.tools), ...last.providerOptions },
    },
  };
}

/** Instructions as the AI SDK takes them. */
export type InstructionsInput =
  | string
  | SystemModelMessage
  | readonly SystemModelMessage[];

/**
 * Instructions as system messages, with a cache marker on the first one. Put
 * what is the same for every call first and what changes per tenant or user in
 * a later message: a change in a message writes everything after it to the
 * cache again. An empty text is left out, and a message that carries its own
 * `providerOptions` keeps them.
 */
export function systemMessages(
  instructions: InstructionsInput | undefined,
  cache?: ResolvedPromptCache,
): SystemModelMessage[] {
  const list: readonly SystemModelMessage[] =
    instructions === undefined
      ? []
      : typeof instructions === "string"
        ? [{ role: "system", content: instructions }]
        : "role" in instructions
          ? [instructions]
          : instructions;

  const messages = list.filter((message) => message.content !== "");
  const [first, ...rest] = messages;

  if (first === undefined || cache?.system === undefined) {
    return messages;
  }

  return [
    {
      ...first,
      providerOptions: {
        ...cacheMarker(cache.system),
        ...first.providerOptions,
      },
    },
    ...rest,
  ];
}

/** A SHA-256 digest of `text` in hex (Web Crypto, so it runs everywhere). */
export async function digestOf(text: string): Promise<string> {
  const bytes = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(text),
  );

  return [...new Uint8Array(bytes)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

/** The metadata key a context message keeps its digest under. */
export const CONTEXT_DIGEST_KEY = "contextDigest";

export interface ContextMessageOptions {
  /** The conversation so far. */
  readonly messages: readonly ModelMessage[];
  /**
   * What the model should know about this turn, such as the date, the open page
   * or saved facts. An empty text adds nothing.
   */
  readonly context: string;
  /**
   * The digest of the last context the conversation carries, from
   * `ContextMessage.digest` of the turn that added it.
   */
  readonly lastDigest?: string | undefined;
  /** The tag the text is wrapped in. Default `turn-context`. */
  readonly tag?: string;
}

export interface ContextMessage {
  /** `messages`, with the context message at the end when it changed. */
  readonly messages: ModelMessage[];
  /** The digest of the context the conversation carries now. */
  readonly digest: string | undefined;
  /** Whether a message was appended. */
  readonly appended: boolean;
}

/**
 * Appends `context` to the conversation as a user message, only when it differs
 * from the context the conversation already carries. Context that changes per
 * turn belongs here and not in the system prompt: a new message at the end
 * keeps every earlier byte, and so the cache, as it was. Store `digest` with
 * the turn and pass it as `lastDigest` next time.
 */
export async function appendContextMessage(
  options: ContextMessageOptions,
): Promise<ContextMessage> {
  const messages = [...options.messages];
  const context = options.context.trim();

  if (context === "") {
    return { messages, digest: options.lastDigest, appended: false };
  }

  const digest = await digestOf(context);

  if (digest === options.lastDigest) {
    return { messages, digest, appended: false };
  }

  const tag = options.tag ?? "turn-context";

  messages.push({ role: "user", content: `<${tag}>\n${context}\n</${tag}>` });

  return { messages, digest, appended: true };
}
