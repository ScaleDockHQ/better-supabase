import { describe, expect, it } from "vitest";

import type { ResolvedProviderKey } from "../../src/blocks/ai-keys/index.ts";

import { gatewayOptions } from "../../src/ai-sdk/gateway-options.ts";
import { toGatewayInferenceRegion } from "../../src/ai-sdk/gateway-provider-options.ts";

const key = (over: Partial<ResolvedProviderKey> = {}): ResolvedProviderKey => ({
  provider: "anthropic",
  name: "default",
  token: "sk-1",
  headers: {},
  settings: {},
  ...over,
});

describe("gatewayOptions", () => {
  it("tags the tenant, the chat and the feature", () => {
    expect(
      gatewayOptions({
        context: {
          userId: "u",
          organizationId: "o",
          chatId: "c",
          feature: "chat",
        },
        // @ts-expect-error a non-string tag is dropped at runtime
        options: { order: ["anthropic"], tags: ["team:x", 1] },
      }),
    ).toEqual({
      gateway: {
        order: ["anthropic"],
        user: "u",
        tags: ["org:o", "chat:c", "feature:chat", "team:x"],
      },
    });
    expect(gatewayOptions()).toEqual({ gateway: {} });
    expect(gatewayOptions({})).toEqual({ gateway: {} });
  });

  it("takes the user only from the caller and appends the app's tags", () => {
    expect(
      gatewayOptions({
        context: { userId: "u", organizationId: "o", tags: ["agent:a1"] },
        options: { user: "model-said", tags: ["team:x"] },
      }),
    ).toEqual({
      gateway: { user: "u", tags: ["org:o", "agent:a1", "team:x"] },
    });
    expect(gatewayOptions({ options: { user: "model-said" } })).toEqual({
      gateway: {},
    });
  });

  it("groups the tenant's keys by provider with their settings", () => {
    expect(
      gatewayOptions({
        keys: [
          key(),
          key({
            name: "backup",
            token: "sk-2",
            settings: { region: "eu", skip: undefined },
          }),
          key({
            provider: "bedrock",
            token: "AKIA",
            settings: { credentialField: "accessKeyId", region: "us-east-1" },
          }),
        ],
      }),
    ).toEqual({
      gateway: {
        byok: {
          anthropic: [{ apiKey: "sk-1" }, { region: "eu", apiKey: "sk-2" }],
          bedrock: [{ region: "us-east-1", accessKeyId: "AKIA" }],
        },
      },
    });
    expect(gatewayOptions({ keys: [] })).toEqual({ gateway: {} });
  });

  it("adds the keys to the attribution and the app's options", () => {
    expect(
      gatewayOptions({
        context: { organizationId: "o1", userId: "u1" },
        options: { order: ["anthropic"] },
        keys: [key()],
      }),
    ).toEqual({
      gateway: {
        order: ["anthropic"],
        byok: { anthropic: [{ apiKey: "sk-1" }] },
        user: "u1",
        tags: ["org:o1"],
      },
    });
  });

  it("turns caching on with a session from the chat id", () => {
    expect(
      gatewayOptions({ context: { chatId: "c1" }, promptCache: true }).gateway,
    ).toEqual({ caching: "auto", sessionId: "chat:c1", tags: ["chat:c1"] });
    expect(
      gatewayOptions({
        context: { chatId: "c1" },
        promptCache: { sessionId: "thread:7", caching: false },
      }).gateway,
    ).toEqual({ sessionId: "thread:7", tags: ["chat:c1"] });
    expect(
      gatewayOptions({ context: { chatId: "c1" }, promptCache: false }).gateway,
    ).toEqual({ tags: ["chat:c1"] });
  });

  it("lets the app's options name another session", () => {
    expect(
      gatewayOptions({
        context: { chatId: "c1" },
        options: { sessionId: "mine" },
        promptCache: true,
      }).gateway,
    ).toMatchObject({ caching: "auto", sessionId: "mine" });
  });
});

describe("gatewayOptions with a policy", () => {
  it("keeps the tenant tags and applies the policy", () => {
    const options = gatewayOptions({
      context: { userId: "u1", organizationId: "o1" },
      policy: { zeroDataRetention: true },
    });

    expect(options.ok && options.data.gateway).toMatchObject({
      user: "u1",
      tags: expect.arrayContaining(["org:o1"]),
      zeroDataRetention: true,
    });
  });

  it("marks a downgraded call and keeps the policy on it", () => {
    const options = gatewayOptions({
      context: { organizationId: "o1" },
      policy: { allowedProviders: ["openai"] },
      options: { models: ["openai/gpt-5"] },
      downgrade: {
        from: "openai/gpt-5",
        to: "openai/gpt-5-mini",
        atBps: 8000,
        usedBps: 8100,
        fallbacks: [],
      },
    });

    expect(options.data?.gateway).toEqual({
      tags: ["org:o1", "downgraded-from:openai/gpt-5"],
      only: ["openai"],
    });
  });

  it("fails a call whose providers the policy refuses", () => {
    const options = gatewayOptions({
      context: { userId: "u1", organizationId: "o1" },
      policy: { allowedProviders: ["anthropic"] },
      options: { only: ["google"] },
    });

    expect(options.ok).toBe(false);
  });
});

describe("gatewayOptions speed, region and standalone sessionId", () => {
  it("maps shorthand and structured inference regions", () => {
    expect(toGatewayInferenceRegion("eu")).toEqual({
      scope: "zone",
      geoRegion: "eu",
    });
    expect(toGatewayInferenceRegion("us")).toEqual({
      scope: "zone",
      geoRegion: "us",
    });
    expect(toGatewayInferenceRegion("global")).toEqual({ scope: "global" });
    expect(
      toGatewayInferenceRegion({ scope: "zone", geoRegion: "jp" }),
    ).toEqual({ scope: "zone", geoRegion: "jp" });
  });

  it("sets speed: fast, omits normal, and forwards allowFallbackFromFast", () => {
    expect(
      gatewayOptions({
        speed: "fast",
        allowFallbackFromFast: true,
        inferenceRegion: "eu",
      }).gateway,
    ).toEqual({
      speed: "fast",
      allowFallbackFromFast: true,
      inferenceRegion: { scope: "zone", geoRegion: "eu" },
    });

    expect(
      gatewayOptions({
        speed: "normal",
        options: { speed: "fast" },
        inferenceRegion: "global",
      }).gateway,
    ).toEqual({ inferenceRegion: { scope: "global" } });
  });

  it("sets sessionId independently of promptCache and caching: auto", () => {
    expect(
      gatewayOptions({
        context: { organizationId: "o1", feature: "chat" },
        sessionId: "conv:123",
      }).gateway,
    ).toEqual({ sessionId: "conv:123", tags: ["org:o1", "feature:chat"] });

    expect(
      gatewayOptions({
        context: { chatId: "c1" },
        promptCache: { caching: false },
        sessionId: "explicit:1",
      }).gateway,
    ).toEqual({ sessionId: "explicit:1", tags: ["chat:c1"] });
  });
});
