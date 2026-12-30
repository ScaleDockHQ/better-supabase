import type { JSONValue } from "ai";

import type { ResolvedProviderKey } from "../blocks/ai-keys/ai-keys.ts";
import type { Result } from "../core/result.ts";
import type { GatewayModelDowngrade } from "./gateway-budget.ts";
import type { GatewayPolicy } from "./gateway-policy.ts";
import type {
  GatewayInferenceRegion,
  GatewayProviderOptions,
  GatewayRegion,
  GatewaySpeed,
} from "./gateway-provider-options.ts";
import type { PromptCache } from "./prompt-cache.ts";

import { ok } from "../core/result.ts";
import { applyGatewayPolicy } from "./gateway-policy.ts";
import { toGatewayInferenceRegion } from "./gateway-provider-options.ts";
import {
  promptCacheGatewayOptions,
  resolvePromptCache,
} from "./prompt-cache.ts";

/** Who a generation is for, as the AI Gateway reports spend. */
export interface GatewayContext {
  readonly userId?: string;
  readonly organizationId?: string;
  readonly chatId?: string;
  /** What the generation is for, such as `chat` or `summary`. */
  readonly feature?: string;
  /** The app's own tags, after the tenant, chat and feature tags. */
  readonly tags?: readonly string[];
}

/**
 * The AI Gateway's own options (`providerOptions.gateway`), typed like the
 * SDK's `GatewayProviderOptions` (`gateway-provider-options.ts`).
 */
export type GatewayOptions = GatewayProviderOptions;

/**
 * `providerOptions` with the gateway's entry. A type alias, because the AI
 * SDK's `providerOptions` needs the implicit index signature an interface does
 * not have.
 */
export type GatewayProviderOptionsEntry = { readonly gateway: GatewayOptions };

/** The setting of a tenant key that names its credential field. */
export const BYOK_FIELD = "credentialField";

export interface GatewayOptionsInput {
  /**
   * Who the spend is attributed to: `user` is `userId`, and `tags` name the
   * tenant, the chat and the feature, then the context's own `tags`.
   */
  readonly context?: GatewayContext;
  /**
   * The gateway's own options, such as `order` or `zeroDataRetention`. Its
   * `tags` are appended. A `user` in it is dropped, so a request body or a
   * model can't change whom the spend is attributed to.
   */
  readonly options?: GatewayOptions;
  /**
   * The tenant's own provider keys, from `keys.resolve` of the AI keys block
   * (service role), sent as `byok` for this request only. Without keys the
   * gateway uses the app's credentials.
   */
  readonly keys?: readonly ResolvedProviderKey[];
  /**
   * Prompt caching: `caching: "auto"` and a `sessionId`, which defaults to
   * `chat:<context.chatId>`.
   */
  readonly promptCache?: PromptCache;
  /**
   * Gateway session id for provider affinity, independent of `promptCache` and
   * `caching: "auto"`. Overrides any `sessionId` derived from `promptCache`.
   */
  readonly sessionId?: string;
  /**
   * Pins inference to a region. Accepts `"eu"`, `"us"`, `"au"`, `"jp"`,
   * `"global"` or a structured `GatewayInferenceRegion`.
   */
  readonly inferenceRegion?: GatewayRegion | GatewayInferenceRegion;
  /** Inference speed tier. `"fast"` sends `speed: "fast"`; `"normal"` omits it. */
  readonly speed?: GatewaySpeed;
  /** Whether the gateway may fall back from `speed: "fast"` to standard speed. */
  readonly allowFallbackFromFast?: boolean;
  /**
   * The `downgrade` of `budget.check`. The call is tagged
   * `downgraded-from:<model>` and loses its fallbacks to other models, because
   * the gateway would answer from the expensive model again.
   */
  readonly downgrade?: GatewayModelDowngrade;
  /**
   * The organization's policy, from `gatewayPolicyReader`. It is applied last
   * and always wins. With it the builder returns a `Result`, because a request
   * that names none of the allowed providers is an error.
   */
  readonly policy?: GatewayPolicy;
}

const DOWNGRADED_FROM = "downgraded-from:";

function jsonOf(value: unknown): JSONValue {
  // SAFETY: a JSON round trip leaves only JSON values.
  return JSON.parse(JSON.stringify(value ?? null)) as JSONValue;
}

/**
 * The gateway's `byok` option for resolved keys: each key becomes `{ apiKey:
 * token, ...settings }` under its provider, in order. A provider whose
 * credential field isn't `apiKey` names it in `settings.credentialField`.
 */
function byokOf(keys: readonly ResolvedProviderKey[]): GatewayOptions {
  const byok: Record<string, Record<string, JSONValue>[]> = {};

  for (const key of keys) {
    const { [BYOK_FIELD]: field, ...settings } = key.settings;

    const name =
      typeof field === "string" && field.length > 0 ? field : "apiKey";

    const entry: Record<string, JSONValue> = {};

    for (const [option, value] of Object.entries(settings)) {
      if (value !== undefined) {
        entry[option] = jsonOf(value);
      }
    }

    entry[name] = key.token;
    (byok[key.provider] ??= []).push(entry);
  }

  return Object.keys(byok).length === 0 ? {} : { byok };
}

function tagsOf(
  context: GatewayContext,
  extra: GatewayOptions,
  downgrade: GatewayModelDowngrade | undefined,
): string[] {
  const tags: string[] = [];

  if (context.organizationId !== undefined) {
    tags.push(`org:${context.organizationId}`);
  }

  if (context.chatId !== undefined) {
    tags.push(`chat:${context.chatId}`);
  }

  if (context.feature !== undefined) {
    tags.push(`feature:${context.feature}`);
  }

  tags.push(...(context.tags ?? []));

  if (Array.isArray(extra.tags)) {
    for (const tag of extra.tags) {
      if (typeof tag === "string") {
        tags.push(tag);
      }
    }
  }

  if (downgrade !== undefined) {
    tags.push(`${DOWNGRADED_FROM}${downgrade.from}`);
  }

  return tags;
}

function build(input: GatewayOptionsInput): GatewayOptions {
  const context = input.context ?? {};
  const extra = input.options ?? {};
  const { downgrade } = input;
  const cache = resolvePromptCache(input.promptCache, context);
  const tags = tagsOf(context, extra, downgrade);

  const dropped = new Set(["user", "tags"]);

  if (downgrade !== undefined) {
    dropped.add("models");
  }

  if (input.speed === "normal") {
    dropped.add("speed");
  }

  const sessionId =
    input.sessionId !== undefined && input.sessionId.length > 0
      ? input.sessionId
      : undefined;

  return {
    ...(cache === undefined ? {} : promptCacheGatewayOptions(cache)),
    ...Object.fromEntries(
      Object.entries(extra).filter(([key]) => !dropped.has(key)),
    ),
    ...(input.inferenceRegion === undefined
      ? {}
      : { inferenceRegion: toGatewayInferenceRegion(input.inferenceRegion) }),
    ...(sessionId === undefined ? {} : { sessionId }),
    ...(input.speed === "fast" ? { speed: "fast" } : {}),
    ...(input.allowFallbackFromFast === undefined
      ? {}
      : { allowFallbackFromFast: input.allowFallbackFromFast }),
    ...(input.keys === undefined ? {} : byokOf(input.keys)),
    ...(downgrade === undefined || downgrade.fallbacks.length === 0
      ? {}
      : { models: [...downgrade.fallbacks] }),
    ...(context.userId === undefined ? {} : { user: context.userId }),
    ...(tags.length === 0 ? {} : { tags }),
  };
}

/**
 * `providerOptions` for a model call through the AI Gateway. One builder covers
 * attribution (`context`), the gateway's own options (`options`), a tenant's
 * keys (`keys`), prompt caching (`promptCache`), a budget downgrade
 * (`downgrade`) and the organization's policy (`policy`).
 *
 * It returns the options as they are, or a `Result` when a `policy` is passed,
 * because only a policy can refuse a request.
 */
export function gatewayOptions(
  input: GatewayOptionsInput & { readonly policy: GatewayPolicy },
): Result<GatewayProviderOptionsEntry>;
export function gatewayOptions(
  input?: GatewayOptionsInput & { readonly policy?: undefined },
): GatewayProviderOptionsEntry;
export function gatewayOptions(
  input: GatewayOptionsInput = {},
): GatewayProviderOptionsEntry | Result<GatewayProviderOptionsEntry> {
  const gateway = build(input);

  if (input.policy === undefined) {
    return { gateway };
  }

  const applied = applyGatewayPolicy(input.policy, gateway);

  return applied.ok ? ok({ gateway: applied.data }) : applied;
}
