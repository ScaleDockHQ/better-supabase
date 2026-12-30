import type { LanguageModelMiddleware } from "ai";

import { simulateReadableStream } from "ai";

import type { AiCache } from "../../blocks/ai-cache/ai-cache.ts";
import type { DbError } from "../../core/errors.ts";

import { cacheKey } from "../../blocks/ai-cache/ai-cache.ts";
import { isRecord } from "../../core/block-helpers.ts";

type WrapGenerate = NonNullable<LanguageModelMiddleware["wrapGenerate"]>;

type WrapStream = NonNullable<LanguageModelMiddleware["wrapStream"]>;

type GenerateResult = Awaited<ReturnType<WrapGenerate>>;

type StreamResult = Awaited<ReturnType<WrapStream>>;

type StreamPart =
  StreamResult["stream"] extends ReadableStream<infer P> ? P : never;

/** The call `cacheMiddleware` derives a key from. */
export type CacheCall = Parameters<WrapGenerate>[0];

/**
 * Whose entries the middleware reads and writes: one tenant's, or, only when
 * `shared: true` says so, one cache for every tenant.
 */
export type CacheScope =
  | {
      /**
       * Keeps tenants' entries apart and lets `clear` and tenant deletion find
       * them.
       */
      readonly organizationId: string;
      readonly shared?: never;
    }
  | {
      /**
       * One cache across every tenant. Use it only for calls whose input holds
       * no tenant data, such as a public document.
       */
      readonly shared: true;
      readonly organizationId?: never;
    };

export type CacheMiddlewareOptions = CacheScope & {
  /** The AI cache block with a service transport. */
  readonly cache: Pick<AiCache, "get" | "upsert">;
  /** Seconds an entry lives, capped by the module's `maxTtl`. */
  readonly ttl: number;
  /**
   * What the key covers. Defaults to the provider, the model id and the call
   * options without the abort signal, the headers and the gateway options that
   * name the caller (`user`, `tags`, `quotaEntityId`, `sessionId`,
   * `sessionAffinity`, `caching`). The gateway options that choose the model,
   * the provider or the region stay in the key.
   */
  readonly key?: (call: CacheCall) => unknown;
  /**
   * Whether a call uses the cache. Defaults to `deterministicCall`, which skips
   * a call with a temperature above 0 and no seed.
   */
  readonly when?: (call: CacheCall) => boolean;
  /** Pacing for replayed streams, in milliseconds; no delay by default. */
  readonly replay?: {
    readonly initialDelayInMs?: number | null;
    readonly chunkDelayInMs?: number | null;
  };
  /** Called when the cache can't be read or written; the call still runs. */
  readonly onError?: (error: DbError) => void;
};

/**
 * The default `when` of `cacheMiddleware`: `false` for a call that samples, one
 * with a temperature above 0 and no seed, since its answer is meant to vary.
 */
export function deterministicCall(call: CacheCall): boolean {
  const { temperature, seed } = call.params;

  return temperature === undefined || temperature <= 0 || seed !== undefined;
}

const BYTES = "$bytes";
const DATE = "$date";
const URL_TAG = "$url";

function encode(value: unknown): unknown {
  if (value instanceof Date) {
    return { [DATE]: value.toISOString() };
  }

  if (value instanceof Uint8Array) {
    let binary = "";

    for (const byte of value) {
      binary += String.fromCodePoint(byte);
    }

    return { [BYTES]: btoa(binary) };
  }

  if (value instanceof URL) {
    return { [URL_TAG]: value.href };
  }

  if (Array.isArray(value)) {
    return value.map(encode);
  }

  if (isRecord(value)) {
    const out: Record<string, unknown> = {};

    for (const [key, item] of Object.entries(value)) {
      if (item !== undefined && typeof item !== "function") {
        out[key] = encode(item);
      }
    }

    return out;
  }

  return value;
}

function decode(value: unknown): unknown {
  if (Array.isArray(value)) {
    return value.map(decode);
  }

  if (!isRecord(value)) {
    return value;
  }

  const keys = Object.keys(value);

  if (keys.length === 1 && typeof value[DATE] === "string") {
    return new Date(value[DATE]);
  }

  if (keys.length === 1 && typeof value[URL_TAG] === "string") {
    return new URL(value[URL_TAG]);
  }

  if (keys.length === 1 && typeof value[BYTES] === "string") {
    return Uint8Array.from(
      atob(value[BYTES]),
      (char) => char.codePointAt(0) ?? 0,
    );
  }

  const out: Record<string, unknown> = {};

  for (const [key, item] of Object.entries(value)) {
    out[key] = decode(item);
  }

  return out;
}

/**
 * The gateway options that name who asked or how the prompt is cached, not what
 * may answer. Every other option stays in the key, one the gateway adds later
 * too: `models`, `only`, `order` and `inferenceRegion` choose the model, the
 * provider and the region, and an answer is shared only under the same choice.
 */
const ATTRIBUTION_OPTIONS: ReadonlySet<string> = new Set([
  "caching",
  "quotaEntityId",
  "sessionAffinity",
  "sessionId",
  "tags",
  "user",
]);

const defaultKey = (call: CacheCall): unknown => {
  const { abortSignal: _signal, headers: _headers, ...params } = call.params;
  const gateway = params.providerOptions?.["gateway"];

  if (params.providerOptions === undefined || gateway === undefined) {
    return { provider: call.model.provider, model: call.model.modelId, params };
  }

  const { gateway: _gateway, ...providerOptions } = params.providerOptions;

  const routing = Object.fromEntries(
    Object.entries(gateway).filter(([name]) => !ATTRIBUTION_OPTIONS.has(name)),
  );

  return {
    provider: call.model.provider,
    model: call.model.modelId,
    params: {
      ...params,
      // Without a routing option the key is the one of a call with no gateway
      // options at all.
      providerOptions:
        Object.keys(routing).length === 0
          ? providerOptions
          : { ...providerOptions, gateway: routing },
    },
  };
};

/** The usage of an answer no model was called for. */
const NO_USAGE: GenerateResult["usage"] = {
  inputTokens: { total: 0, noCache: 0, cacheRead: 0, cacheWrite: 0 },
  outputTokens: { total: 0, text: 0, reasoning: 0 },
};

type Metadata = GenerateResult["providerMetadata"];

/**
 * The provider metadata of a replayed answer: the gateway's part names the
 * first call's generation and cost, which a replay did not cause.
 */
function withoutGateway(metadata: Metadata): Metadata {
  if (metadata?.["gateway"] === undefined) {
    return metadata;
  }

  const { gateway: _gateway, ...rest } = metadata;

  return rest;
}

/**
 * A cached answer as a replay: no tokens, no cost and no generation id, so a
 * hit is not metered or billed as a model call.
 */
function replayed<T extends { usage?: unknown; providerMetadata?: Metadata }>(
  value: T,
): T {
  return {
    ...value,
    ...("usage" in value ? { usage: NO_USAGE } : {}),
    ...("providerMetadata" in value
      ? { providerMetadata: withoutGateway(value.providerMetadata) }
      : {}),
  };
}

/**
 * A `wrapLanguageModel` middleware that answers repeated calls from the AI
 * cache block. A cached generation is returned with its content, and a cached
 * stream is replayed through `simulateReadableStream`. A replay reports no
 * tokens and no gateway cost or generation id, so a hit is not metered as a
 * model call. Calls that end in an error are never cached, and a cache that
 * fails to answer only costs the lookup. It throws a `TypeError` when the
 * options name neither a tenant nor `shared`.
 */
export function cacheMiddleware(
  options: CacheMiddlewareOptions,
): LanguageModelMiddleware {
  // Plain JavaScript callers can pass neither, which the types rule out.
  const scope: { readonly organizationId?: string; readonly shared?: boolean } =
    options;

  if (scope.organizationId === undefined && !scope.shared) {
    throw new TypeError(
      "cacheMiddleware needs organizationId, or shared: true for one cache across tenants.",
    );
  }

  const when = options.when ?? deterministicCall;

  const keyOf = async (
    call: CacheCall,
    type: "generate" | "stream",
  ): Promise<string> =>
    cacheKey({
      type,
      tenant: options.organizationId ?? null,
      parts: (options.key ?? defaultKey)(call),
    });

  const read = async (key: string): Promise<unknown> => {
    const entry = await options.cache.get(key);

    if (!entry.ok) {
      options.onError?.(entry.error);

      return undefined;
    }

    return entry.data?.value;
  };

  const write = async (
    key: string,
    value: unknown,
    call: CacheCall,
    kind: "generate" | "stream",
  ): Promise<void> => {
    const saved = await options.cache.upsert({
      key,
      value: encode(value),
      options: {
        ttl: options.ttl,
        kind,
        model: `${call.model.provider}/${call.model.modelId}`,
        ...(options.organizationId === undefined
          ? {}
          : { organizationId: options.organizationId }),
      },
    });

    if (!saved.ok) {
      options.onError?.(saved.error);
    }
  };

  return {
    specificationVersion: "v4",
    wrapGenerate: async (call) => {
      if (!when(call)) {
        return call.doGenerate();
      }

      const key = await keyOf(call, "generate");
      const cached = await read(key);

      if (isRecord(cached)) {
        // SAFETY: the entry was written below from a GenerateResult of this key.
        return replayed(decode(cached) as GenerateResult);
      }

      const result = await call.doGenerate();

      if (result.finishReason.unified !== "error") {
        const { request: _request, ...rest } = result;

        const response =
          rest.response === undefined
            ? undefined
            : { ...rest.response, body: undefined, headers: undefined };

        await write(key, { ...rest, response }, call, "generate");
      }

      return result;
    },
    wrapStream: async (call) => {
      if (!when(call)) {
        return call.doStream();
      }

      const key = await keyOf(call, "stream");
      const cached = await read(key);

      if (isRecord(cached) && Array.isArray(cached["parts"])) {
        // SAFETY: the parts were written below from this key's stream.
        const parts = decode(cached["parts"]) as StreamPart[];

        return {
          stream: simulateReadableStream({
            chunks: parts.map((part) =>
              part.type === "finish" ? replayed(part) : part,
            ),
            initialDelayInMs: options.replay?.initialDelayInMs ?? null,
            chunkDelayInMs: options.replay?.chunkDelayInMs ?? null,
          }),
        };
      }

      const result = await call.doStream();
      const parts: StreamPart[] = [];
      let failed = false;

      const stream = result.stream.pipeThrough(
        new TransformStream<StreamPart, StreamPart>({
          transform(part, controller) {
            if (
              part.type === "error" ||
              (part.type === "finish" && part.finishReason.unified === "error")
            ) {
              failed = true;
            }

            if (part.type !== "raw") {
              parts.push(part);
            }

            controller.enqueue(part);
          },
          async flush() {
            if (!failed) {
              await write(key, { parts }, call, "stream");
            }
          },
        }),
      );

      return { ...result, stream };
    },
  };
}
