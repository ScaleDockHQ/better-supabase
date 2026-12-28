import { describe, expect, it } from "vitest";

import {
  applyGatewayPolicy,
  gatewayPolicyReader,
  gatewayPolicySchema,
  governedGatewayOptions,
  mergeGatewayPolicies,
  parseGatewayPolicy,
} from "../../src/ai-sdk/index.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";

describe("parseGatewayPolicy", () => {
  it("reads nothing as the empty policy", () => {
    expect(parseGatewayPolicy(undefined)).toEqual(ok({}));
    expect(parseGatewayPolicy(null)).toEqual(ok({}));
  });

  it("accepts a full policy and upper-cases country codes", () => {
    const parsed = parseGatewayPolicy({
      zeroDataRetention: true,
      allowedProviders: ["anthropic", "bedrock"],
      region: "eu",
      promptCaching: true,
      headquarters: ["us", "de"],
    });

    expect(parsed.ok && parsed.data.headquarters).toEqual(["US", "DE"]);
  });

  it.each([
    { unknown: true },
    { zeroDataRetention: "yes" },
    { allowedProviders: [] },
    { allowedProviders: ["Not A Slug"] },
    { region: "mars" },
    { headquarters: ["US", "!DE"] },
  ])("rejects %j", (value) => {
    expect(parseGatewayPolicy(value).ok).toBe(false);
  });

  it("is a Standard Schema", () => {
    const result = gatewayPolicySchema["~standard"].validate({ region: "us" });

    expect(result).toEqual({ value: { region: "us" } });
  });
});

describe("applyGatewayPolicy", () => {
  it("forces the flags and region onto the options", () => {
    const applied = applyGatewayPolicy(
      {
        zeroDataRetention: true,
        disallowPromptTraining: true,
        promptCaching: true,
        region: "eu",
      },
      { tags: ["org:a"] },
    );

    expect(applied).toEqual(
      ok({
        tags: ["org:a"],
        zeroDataRetention: true,
        disallowPromptTraining: true,
        caching: "auto",
        inferenceRegion: { scope: "zone", geoRegion: "eu" },
      }),
    );
  });

  it("intersects the providers a call asked for", () => {
    const applied = applyGatewayPolicy(
      { allowedProviders: ["anthropic", "openai"] },
      { only: ["openai", "google"], order: ["google", "openai"] },
    );

    expect(applied).toEqual(ok({ only: ["openai"], order: ["openai"] }));
  });

  it("leaves the order out when the policy allows none of its providers", () => {
    const applied = applyGatewayPolicy(
      { allowedProviders: ["anthropic", "openai"] },
      { order: ["google", "groq"], tags: ["org:a"] },
    );

    expect(applied).toEqual(
      ok({ only: ["anthropic", "openai"], tags: ["org:a"] }),
    );
    expect(applied.ok && "order" in applied.data).toBe(false);
  });

  it("fails when no allowed provider is left", () => {
    const applied = applyGatewayPolicy(
      { allowedProviders: ["anthropic"] },
      { only: ["google"] },
    );

    expect(applied.ok).toBe(false);
  });

  it("never lets a call switch zero data retention off", () => {
    const applied = applyGatewayPolicy(
      { zeroDataRetention: true },
      { zeroDataRetention: false },
    );

    expect(applied.ok && applied.data.zeroDataRetention).toBe(true);
  });
});

describe("mergeGatewayPolicies", () => {
  it("is never looser than either side", () => {
    const merged = mergeGatewayPolicies(
      { zeroDataRetention: true, allowedProviders: ["anthropic", "openai"] },
      { allowedProviders: ["openai", "google"], promptCaching: true },
    );

    expect(merged).toEqual(
      ok({
        zeroDataRetention: true,
        allowedProviders: ["openai"],
        promptCaching: true,
      }),
    );
  });

  it("fails on an empty provider intersection", () => {
    expect(
      mergeGatewayPolicies(
        { allowedProviders: ["a"] },
        { allowedProviders: ["b"] },
      ).ok,
    ).toBe(false);
  });

  it("keeps a region both sides agree on", () => {
    expect(mergeGatewayPolicies({ region: "eu" }, { region: "eu" })).toEqual(
      ok({ region: "eu" }),
    );
  });

  it("fails when the organization pins another region than the app", () => {
    const merged = mergeGatewayPolicies({ region: "us" }, { region: "eu" });

    expect(merged.ok).toBe(false);
    expect(!merged.ok && merged.error).toMatchObject({
      kind: "invalid_input",
      message: expect.stringContaining("eu"),
    });
  });

  it("allows the headquarters both sides allow", () => {
    expect(
      mergeGatewayPolicies(
        { headquarters: ["US", "DE", "FR"] },
        { headquarters: ["DE", "NL", "FR"] },
      ),
    ).toEqual(ok({ headquarters: ["DE", "FR"] }));
  });

  it("excludes the headquarters either side excludes", () => {
    expect(
      mergeGatewayPolicies(
        { headquarters: ["!CN", "!RU"] },
        { headquarters: ["!RU", "!US"] },
      ),
    ).toEqual(ok({ headquarters: ["!CN", "!RU", "!US"] }));
  });

  it("takes the excluded countries out of the other side's allowed ones", () => {
    expect(
      mergeGatewayPolicies(
        { headquarters: ["!US"] },
        { headquarters: ["US", "DE"] },
      ),
    ).toEqual(ok({ headquarters: ["DE"] }));
    expect(
      mergeGatewayPolicies(
        { headquarters: ["US", "DE"] },
        { headquarters: ["!DE"] },
      ),
    ).toEqual(ok({ headquarters: ["US"] }));
  });

  it("fails when no headquarters is left", () => {
    expect(
      mergeGatewayPolicies({ headquarters: ["US"] }, { headquarters: ["DE"] })
        .ok,
    ).toBe(false);
    expect(
      mergeGatewayPolicies({ headquarters: ["US"] }, { headquarters: ["!US"] })
        .ok,
    ).toBe(false);
  });
});

describe("gatewayPolicyReader", () => {
  it("parses what the settings read returns", async () => {
    const read = gatewayPolicyReader(
      () => new AsyncResult(Promise.resolve(ok({ region: "jp" }))),
    );

    expect(await read("org")).toEqual(ok({ region: "jp" }));
  });

  it("fails on a stored value that is invalid", async () => {
    const read = gatewayPolicyReader(
      () => new AsyncResult(Promise.resolve(ok({ region: "mars" }))),
    );

    expect((await read("org")).ok).toBe(false);
  });
});

describe("governedGatewayOptions", () => {
  it("keeps the tenant tags and applies the policy", () => {
    const options = governedGatewayOptions(
      { userId: "u1", organizationId: "o1" },
      { zeroDataRetention: true },
    );

    expect(options.ok && options.data.gateway).toMatchObject({
      user: "u1",
      tags: expect.arrayContaining(["org:o1"]),
      zeroDataRetention: true,
    });
  });

  it("marks a downgraded call and keeps the policy on it", () => {
    const options = governedGatewayOptions(
      { organizationId: "o1" },
      { allowedProviders: ["openai"] },
      { models: ["openai/gpt-5"] },
      {
        downgrade: {
          from: "openai/gpt-5",
          to: "openai/gpt-5-mini",
          atBps: 8000,
          usedBps: 8100,
          fallbacks: [],
        },
      },
    );

    expect(options.data?.gateway).toEqual({
      tags: ["org:o1", "downgraded-from:openai/gpt-5"],
      only: ["openai"],
    });
  });
});

describe("gateway policy edges", () => {
  it.each([
    "eu",
    ["x"],
    { headquarters: [] },
    { headquarters: "US" },
    { headquarters: ["USA"] },
    { allowedProviders: "openai" },
  ])("rejects %j", (value) => {
    expect(parseGatewayPolicy(value).ok).toBe(false);
  });

  it("upper-cases an excluded headquarters list", () => {
    const parsed = parseGatewayPolicy({
      headquarters: ["!us", "!cn"],
      disallowPromptTraining: false,
    });

    expect(parsed).toEqual(
      ok({ headquarters: ["!US", "!CN"], disallowPromptTraining: false }),
    );
  });

  it("answers issues from the Standard Schema", () => {
    expect(
      gatewayPolicySchema["~standard"].validate({ region: "mars" }),
    ).toEqual({ issues: [{ message: expect.stringContaining("region") }] });
  });

  it("takes one side's providers, region and headquarters when the other has none", () => {
    expect(
      mergeGatewayPolicies(
        { region: "eu" },
        { allowedProviders: ["openai"], headquarters: ["DE"] },
      ),
    ).toEqual(
      ok({ allowedProviders: ["openai"], region: "eu", headquarters: ["DE"] }),
    );
    expect(
      mergeGatewayPolicies({ headquarters: ["!CN"] }, { region: "us" }),
    ).toEqual(ok({ region: "us", headquarters: ["!CN"] }));
    expect(mergeGatewayPolicies({}, {})).toEqual(ok({}));
  });

  it("replaces the request's headquarters and fills only from the policy", () => {
    expect(
      applyGatewayPolicy(
        { headquarters: ["DE"], allowedProviders: ["openai"] },
        { headquarters: ["US"] },
      ),
    ).toEqual(ok({ headquarters: ["DE"], only: ["openai"] }));
  });

  it("fails a governed call whose providers the policy refuses", () => {
    const options = governedGatewayOptions(
      { userId: "u1", organizationId: "o1" },
      { allowedProviders: ["anthropic"] },
      { only: ["google"] },
    );

    expect(options.ok).toBe(false);
  });
});
