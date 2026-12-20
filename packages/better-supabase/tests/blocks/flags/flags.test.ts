import { describe, expect, it, vi } from "vitest";

import type {
  FlagContext,
  FlagDefinition,
} from "../../../src/blocks/flags/index.ts";

import {
  chooseSplitVariant,
  createFlagClient,
  createFlagsProvider,
  evaluateFlag,
  expandSegments,
  flagBucket,
  flagContext,
  flagDefinitionsOf,
  rolloutBpsAt,
} from "../../../src/blocks/flags/index.ts";

describe("rollout helpers", () => {
  const schedule = {
    startAt: "2026-10-20T00:00:00Z",
    steps: [
      { bps: 100, durationSeconds: 60 },
      { bps: 1000, durationSeconds: 60 },
    ],
  };

  const start = Date.parse(schedule.startAt);

  it("walks a schedule's steps, then holds the last share", () => {
    expect(rolloutBpsAt(schedule, start - 1)).toBe(0);
    expect(rolloutBpsAt(schedule, start)).toBe(100);
    expect(rolloutBpsAt(schedule, start + 60_000)).toBe(1000);
    expect(rolloutBpsAt(schedule, start + 120_000)).toBe(1000);
    expect(rolloutBpsAt({ ...schedule, finalBps: 5000 }, start + 120_000)).toBe(
      5000,
    );
    expect(rolloutBpsAt({ startAt: "never", steps: [] }, start)).toBe(0);
  });

  it("picks a split by cumulative weight, leaving the rest to the default", () => {
    const splits = [
      { variant: "a", weightBps: 2500 },
      { variant: "b", weightBps: 2500 },
    ];

    expect(chooseSplitVariant(0, splits)).toBe("a");
    expect(chooseSplitVariant(2499, splits)).toBe("a");
    expect(chooseSplitVariant(2500, splits)).toBe("b");
    expect(chooseSplitVariant(5000, splits)).toBeUndefined();
  });

  it("expands a rule's segments, dropping unknown names", () => {
    expect(
      expandSegments(
        { segments: ["beta", "gone"] },
        { beta: { plans: ["pro"] } },
      ),
    ).toEqual([{ plans: ["pro"] }]);
    expect(expandSegments({})).toEqual([]);
  });
});

const USER = "8c5a3d3e-0000-4000-8000-000000000001";

const flag = (patch: Partial<FlagDefinition> = {}): FlagDefinition => ({
  key: "new_editor",
  type: "boolean",
  variants: { on: true, off: false },
  defaultVariant: "off",
  enabled: true,
  rules: [],
  rolloutBps: 0,
  rolloutVariants: [],
  overrides: [],
  ...patch,
});

/** The integration test checks the same vectors against flag_bucket() in SQL. */
const BUCKET_VECTORS: readonly (readonly [string, string, number])[] = [
  ["new_editor", USER, 1154],
  ["new_editor", "org-1", 697],
  ["checkout_v2", "user-42", 8741],
];

describe("flagBucket", () => {
  it.each(BUCKET_VECTORS)(
    "buckets %s for %s into %i",
    async (key, target, bucket) => {
      expect(await flagBucket(key, target)).toBe(bucket);
    },
  );
});

describe("evaluateFlag", () => {
  it("returns the default variant for a disabled flag", async () => {
    const result = await evaluateFlag(
      flag({
        enabled: false,
        overrides: [{ organizationId: undefined, userId: USER, variant: "on" }],
      }),
      { targetingKey: USER },
    );

    expect(result).toEqual({
      value: false,
      variant: "off",
      reason: "DISABLED",
      found: true,
    });
  });

  it("prefers a user override to a tenant override and to rules", async () => {
    const definition = flag({
      variants: { on: true, off: false, beta: true },
      overrides: [
        { organizationId: "org-1", userId: undefined, variant: "on" },
        { organizationId: undefined, userId: USER, variant: "beta" },
      ],
      rules: [{ variant: "off", tenants: ["org-1"] }],
    });

    expect(
      await evaluateFlag(definition, { targetingKey: USER, tenant: "org-1" }),
    ).toEqual({
      value: true,
      variant: "beta",
      reason: "TARGETING_MATCH",
      found: true,
    });
    expect(
      await evaluateFlag(definition, {
        targetingKey: "other",
        tenant: "org-1",
      }),
    ).toMatchObject({ variant: "on", reason: "TARGETING_MATCH" });
  });

  it("matches the first rule whose lists all contain the caller", async () => {
    const definition = flag({
      rules: [
        { variant: "on", plans: ["pro", "enterprise"], roles: ["admin"] },
        { variant: "off", users: [USER] },
      ],
    });

    expect(
      await evaluateFlag(definition, {
        targetingKey: USER,
        tenant: "org-1",
        plans: ["pro"],
        role: "admin",
      }),
    ).toMatchObject({ variant: "on", reason: "TARGETING_MATCH" });
    expect(
      await evaluateFlag(definition, {
        targetingKey: USER,
        plans: ["pro"],
        role: "member",
      }),
    ).toMatchObject({ variant: "off", reason: "TARGETING_MATCH" });
    expect(
      await evaluateFlag(definition, {
        targetingKey: "x",
        plans: ["pro"],
        role: "member",
        roles: ["member", "admin"],
      }),
    ).toMatchObject({ variant: "on", reason: "TARGETING_MATCH" });
    expect(await evaluateFlag(definition, { targetingKey: "x" })).toMatchObject(
      { variant: "off", reason: "DEFAULT" },
    );
  });

  it("rolls out by bucket, by user first and then by tenant", async () => {
    // new_editor buckets USER at 1154 and org-1 at 697.
    const at = (rolloutBps: number) =>
      flag({
        rolloutBps,
        rolloutVariants: [{ variant: "on", weightBps: 10_000 }],
      });

    expect(await evaluateFlag(at(1155), { targetingKey: USER })).toMatchObject({
      variant: "on",
      reason: "SPLIT",
    });
    expect(await evaluateFlag(at(1154), { targetingKey: USER })).toMatchObject({
      variant: "off",
      reason: "DEFAULT",
    });
    expect(await evaluateFlag(at(700), { tenant: "org-1" })).toMatchObject({
      reason: "SPLIT",
    });
    expect(await evaluateFlag(at(10_000))).toMatchObject({
      variant: "off",
      reason: "ERROR",
      errorCode: "TARGETING_KEY_MISSING",
    });
    expect(await evaluateFlag(at(0))).toMatchObject({ reason: "DEFAULT" });
  });

  it("answers INVALID_CONTEXT for a malformed context", async () => {
    // SAFETY: an untyped caller can pass a non-string targeting key.
    const bad = { targetingKey: 42 } as unknown as FlagContext;

    expect(await evaluateFlag(flag(), bad)).toMatchObject({
      variant: "off",
      reason: "ERROR",
      errorCode: "INVALID_CONTEXT",
    });
    expect(await evaluateFlag(flag(), { targetingKey: "" })).toMatchObject({
      errorCode: "INVALID_CONTEXT",
    });
    expect(await evaluateFlag(flag({ enabled: false }), bad)).toMatchObject({
      reason: "DISABLED",
    });
  });

  it("splits the rollout by weight on a second bucket", async () => {
    const split = flag({
      type: "string",
      variants: { a: "a", b: "b", control: "control" },
      defaultVariant: "control",
      rolloutBps: 10_000,
      rolloutVariants: [
        { variant: "a", weightBps: 5000 },
        { variant: "b", weightBps: 5000 },
      ],
    });

    const bucket = await flagBucket("new_editor/split", USER);

    expect(await evaluateFlag(split, { targetingKey: USER })).toMatchObject({
      variant: bucket < 5000 ? "a" : "b",
      reason: "SPLIT",
    });
  });

  it("reads a scheduled rollout at options.now", async () => {
    const scheduled = flag({
      rolloutVariants: [{ variant: "on", weightBps: 10_000 }],
      rolloutSchedule: {
        startAt: "2026-10-20T00:00:00Z",
        steps: [{ bps: 500, durationSeconds: 3600 }],
        finalBps: 10_000,
      },
    });

    const start = Date.parse("2026-10-20T00:00:00Z");
    const user = { targetingKey: USER };

    expect(
      await evaluateFlag(scheduled, user, { now: start - 1 }),
    ).toMatchObject({ reason: "DEFAULT" });
    // USER's bucket is 1154: out at 5 percent, in at 100.
    expect(
      await evaluateFlag(scheduled, user, { now: start + 60_000 }),
    ).toMatchObject({ reason: "DEFAULT" });
    expect(
      await evaluateFlag(scheduled, user, { now: start + 3_600_000 }),
    ).toMatchObject({ variant: "on", reason: "SPLIT" });
  });

  it("matches a rule's segments, any of them", async () => {
    const segmented = flag({
      rules: [{ variant: "on", segments: ["beta", "missing"] }],
      segments: { beta: { tenants: ["org-1"] } },
    });

    expect(await evaluateFlag(segmented, { tenant: "org-1" })).toMatchObject({
      variant: "on",
      reason: "TARGETING_MATCH",
    });
    expect(await evaluateFlag(segmented, { tenant: "org-2" })).toMatchObject({
      variant: "off",
      reason: "DEFAULT",
    });
  });

  it("serves the default variant for an archived flag", async () => {
    expect(
      await evaluateFlag(flag({ archived: true, rules: [{ variant: "on" }] })),
    ).toMatchObject({ variant: "off", reason: "DISABLED" });
  });

  it("matches custom contexts in overrides after the user and tenant", async () => {
    const definition = flag({
      variants: { on: true, off: false, beta: true },
      overrides: [
        { organizationId: "org-1", userId: undefined, variant: "on" },
        {
          organizationId: undefined,
          userId: undefined,
          context: "brand",
          contextKey: "acme",
          variant: "beta",
        },
        {
          organizationId: undefined,
          userId: undefined,
          context: "region",
          contextKey: "eu",
          variant: "off",
        },
      ],
    });

    expect(
      await evaluateFlag(definition, {
        tenant: "org-1",
        contexts: { brand: "acme" },
      }),
    ).toMatchObject({ variant: "on" });
    expect(
      await evaluateFlag(definition, {
        tenant: "org-2",
        contexts: { brand: "acme", region: "eu" },
      }),
    ).toMatchObject({ variant: "beta", reason: "TARGETING_MATCH" });
    expect(
      await evaluateFlag(definition, { contexts: { region: "eu" } }),
    ).toMatchObject({ variant: "off", reason: "TARGETING_MATCH" });
    expect(
      await evaluateFlag(definition, { contexts: { brand: "other" } }),
    ).toMatchObject({ reason: "DEFAULT" });
  });

  it("matches rule contexts only when every named context matches", async () => {
    const definition = flag({
      rules: [{ variant: "on", contexts: { brand: ["acme", "globex"] } }],
    });

    expect(
      await evaluateFlag(definition, { contexts: { brand: "globex" } }),
    ).toMatchObject({ variant: "on", reason: "TARGETING_MATCH" });
    expect(
      await evaluateFlag(definition, { contexts: { region: "eu" } }),
    ).toMatchObject({ reason: "DEFAULT" });
    expect(await evaluateFlag(definition)).toMatchObject({ reason: "DEFAULT" });
  });

  it("answers ERROR with the default for a variant that does not exist", async () => {
    expect(await evaluateFlag(flag({ rules: [{ variant: "gone" }] }))).toEqual({
      value: false,
      variant: "off",
      reason: "ERROR",
      found: true,
      errorCode: "GENERAL",
      errorMessage:
        'A rule of flag "new_editor" names the unknown variant "gone"',
    });
    expect(
      await evaluateFlag(
        flag({
          overrides: [
            { organizationId: "org-1", userId: undefined, variant: "gone" },
          ],
        }),
        { tenant: "org-1" },
      ),
    ).toMatchObject({ reason: "ERROR", errorCode: "GENERAL" });
  });

  it("tells a missing default variant from a null value", async () => {
    expect(await evaluateFlag(flag({ defaultVariant: "gone" }))).toEqual({
      value: null,
      variant: "gone",
      reason: "ERROR",
      found: false,
      errorCode: "GENERAL",
      errorMessage: 'Flag "new_editor" has no default variant "gone"',
    });
    expect(
      await evaluateFlag(
        flag({
          type: "object",
          variants: { none: null },
          defaultVariant: "none",
        }),
      ),
    ).toEqual({ value: null, variant: "none", reason: "DEFAULT", found: true });
  });
});

describe("flagDefinitionsOf", () => {
  it("parses flag_definitions() rows", () => {
    expect(
      flagDefinitionsOf([
        {
          key: "plan_banner",
          type: "string",
          variants: { a: "blue", b: "green" },
          default_variant: "a",
          enabled: true,
          archived: true,
          rules: [
            { variant: "b", plans: ["pro"], tenants: "bad" },
            { variant: "a", contexts: { brand: ["acme", 3], region: "eu" } },
            { nope: 1 },
          ],
          rollout_bps: 1250,
          rollout_variants: [{ variant: "b", weightBps: "5000" }, { nope: 1 }],
          rollout_schedule: {
            startAt: "2026-10-20T00:00:00Z",
            steps: [{ bps: 1000, durationSeconds: 3600 }],
          },
          segments: { beta: { tenants: ["org-2"] } },
          created_at: "2026-10-01T10:00:00+00:00",
          overrides: [
            { organization_id: "org-1", user_id: null, variant: "b" },
            {
              organization_id: null,
              user_id: null,
              context: "brand",
              context_key: "acme",
              variant: "a",
            },
          ],
          updated_at: "2026-10-17T10:00:00+00:00",
        },
        { key: "odd", type: "weird", variants: null, enabled: false },
      ]),
    ).toEqual([
      {
        key: "plan_banner",
        type: "string",
        variants: { a: "blue", b: "green" },
        defaultVariant: "a",
        enabled: true,
        archived: true,
        rules: [
          { variant: "b", plans: ["pro"] },
          { variant: "a", contexts: { brand: ["acme", "3"], region: [] } },
        ],
        rolloutBps: 1250,
        rolloutVariants: [{ variant: "b", weightBps: 5000 }],
        rolloutSchedule: {
          startAt: "2026-10-20T00:00:00Z",
          steps: [{ bps: 1000, durationSeconds: 3600 }],
        },
        segments: { beta: { tenants: ["org-2"] } },
        createdAt: "2026-10-01T10:00:00+00:00",
        overrides: [
          { organizationId: "org-1", userId: undefined, variant: "b" },
          {
            organizationId: undefined,
            userId: undefined,
            context: "brand",
            contextKey: "acme",
            variant: "a",
          },
        ],
        updatedAt: "2026-10-17T10:00:00+00:00",
      },
      {
        key: "odd",
        type: "boolean",
        invalidType: "weird",
        variants: {},
        defaultVariant: "",
        enabled: false,
        rules: [],
        rolloutBps: 0,
        rolloutVariants: [],
        overrides: [],
      },
    ]);
  });
});

describe("createFlagsProvider", () => {
  it("needs a transport or definitions", () => {
    expect(() => createFlagsProvider({})).toThrow(TypeError);
  });

  it("reports each evaluation to onEvaluate, which can't change it", async () => {
    const seen: unknown[] = [];

    const provider = createFlagsProvider({
      definitions: [flag()],
      onEvaluate(key, value, details) {
        seen.push([key, value, details.reason]);
        throw new Error("reporting failed");
      },
    });

    expect(
      await provider.resolveBooleanEvaluation("new_editor", true, {}),
    ).toMatchObject({ value: false, reason: "DEFAULT" });

    await provider.resolveBooleanEvaluation("gone", true, {});

    expect(seen).toEqual([
      ["new_editor", false, "DEFAULT"],
      ["gone", true, "ERROR"],
    ]);
  });

  it("resolves each type and reports missing flags and type mismatches", async () => {
    const provider = createFlagsProvider({
      definitions: [
        flag(),
        flag({
          key: "banner",
          type: "string",
          variants: { a: "blue" },
          defaultVariant: "a",
        }),
        flag({
          key: "limit",
          type: "number",
          variants: { a: 5 },
          defaultVariant: "a",
        }),
        flag({
          key: "layout",
          type: "object",
          variants: { a: { cols: 2 } },
          defaultVariant: "a",
        }),
      ],
    });

    await provider.initialize();

    expect(provider.metadata.name).toBe("better-supabase");
    expect(
      await provider.resolveBooleanEvaluation("new_editor", true, {}),
    ).toEqual({ value: false, variant: "off", reason: "DEFAULT" });
    expect(
      await provider.resolveStringEvaluation("banner", "x", {}),
    ).toMatchObject({ value: "blue" });
    expect(
      await provider.resolveNumberEvaluation("limit", 0, {}),
    ).toMatchObject({ value: 5 });
    expect(
      await provider.resolveObjectEvaluation("layout", {}, {}),
    ).toMatchObject({ value: { cols: 2 } });
    expect(
      await provider.resolveBooleanEvaluation("missing", true, {}),
    ).toMatchObject({
      value: true,
      reason: "ERROR",
      errorCode: "FLAG_NOT_FOUND",
    });
    expect(
      await provider.resolveNumberEvaluation("banner", 1, {}),
    ).toMatchObject({ value: 1, reason: "ERROR", errorCode: "TYPE_MISMATCH" });
    expect(
      await provider.resolveObjectEvaluation("limit", {}, {}),
    ).toMatchObject({ errorCode: "TYPE_MISMATCH" });
  });

  it("passes evaluation errors through with the caller's default", async () => {
    const definitions = [
      flag({
        rolloutBps: 10_000,
        rolloutVariants: [{ variant: "on", weightBps: 10_000 }],
      }),
      flag({ key: "broken", rules: [{ variant: "gone" }] }),
    ];

    const provider = createFlagsProvider({ definitions });

    expect(
      await provider.resolveBooleanEvaluation("new_editor", true, {}),
    ).toMatchObject({
      value: true,
      reason: "ERROR",
      errorCode: "TARGETING_KEY_MISSING",
    });
    expect(
      await provider.resolveBooleanEvaluation("broken", true, {}),
    ).toMatchObject({ value: true, reason: "ERROR", errorCode: "GENERAL" });

    // An ErrorCode enum without the newer codes reports them as GENERAL.
    const older = createFlagsProvider({
      definitions,
      errorCodes: {
        FLAG_NOT_FOUND: "FLAG_NOT_FOUND",
        TYPE_MISMATCH: "TYPE_MISMATCH",
        PROVIDER_NOT_READY: "PROVIDER_NOT_READY",
        GENERAL: "GENERAL",
      },
    });

    expect(
      await older.resolveBooleanEvaluation("new_editor", true, {}),
    ).toMatchObject({ errorCode: "GENERAL" });
  });

  it("reports a flag of an unknown type as PARSE_ERROR", async () => {
    const definitions = flagDefinitionsOf([
      {
        key: "odd",
        type: "weird",
        variants: { on: true },
        default_variant: "on",
      },
    ]);

    expect(
      await createFlagsProvider({ definitions }).resolveBooleanEvaluation(
        "odd",
        false,
        {},
      ),
    ).toEqual({
      value: false,
      reason: "ERROR",
      errorCode: "PARSE_ERROR",
      errorMessage: 'Flag "odd" has the unknown type "weird"',
    });
    expect(
      await createFlagsProvider({
        definitions,
        errorCodes: {
          FLAG_NOT_FOUND: "not-found",
          TYPE_MISMATCH: "type",
          PROVIDER_NOT_READY: "not-ready",
          GENERAL: "general",
        },
      }).resolveBooleanEvaluation("odd", false, {}),
    ).toMatchObject({ errorCode: "general" });
  });

  it("caches definitions for ttl, reloads after refresh() and after a failure", async () => {
    let clock = 0;

    const call = vi
      .fn()
      .mockResolvedValueOnce([
        {
          key: "new_editor",
          variants: { on: true, off: false },
          default_variant: "on",
        },
      ])
      .mockRejectedValueOnce(new Error("connection reset"))
      .mockResolvedValue([]);

    const provider = createFlagsProvider({
      transport: { call },
      schema: "flags",
      ttl: 1000,
      now: () => clock,
    });

    expect(
      await provider.resolveBooleanEvaluation("new_editor", false, {}),
    ).toMatchObject({ value: true });

    clock = 999;
    await provider.resolveBooleanEvaluation("new_editor", false, {});

    expect(call).toHaveBeenCalledExactlyOnceWith(
      "flags",
      "flag_definitions",
      {},
    );

    provider.refresh();

    expect(
      await provider.resolveBooleanEvaluation("new_editor", false, {}),
    ).toEqual({
      value: false,
      reason: "ERROR",
      errorCode: "GENERAL",
      errorMessage: "connection reset",
    });
    expect(
      await provider.resolveBooleanEvaluation("new_editor", false, {}),
    ).toMatchObject({ errorCode: "FLAG_NOT_FOUND" });
    expect(call).toHaveBeenCalledTimes(3);
  });

  it("serves stale definitions past ttl while one reload runs behind", async () => {
    let clock = 0;
    let release: (rows: unknown[]) => void = () => undefined;

    const row = (variant: string) => ({
      key: "f",
      variants: { on: true, off: false },
      default_variant: variant,
    });

    const call = vi
      .fn()
      .mockResolvedValueOnce([row("on")])
      .mockImplementationOnce(
        () =>
          new Promise((done) => {
            release = done;
          }),
      );

    const provider = createFlagsProvider({
      transport: { call },
      schema: "flags",
      ttl: 1000,
      staleTtl: 5000,
      now: () => clock,
    });

    const read = async () =>
      (await provider.resolveBooleanEvaluation("f", false, {})).value;

    expect(await read()).toBe(true);

    clock = 1500;

    expect(await read()).toBe(true);
    expect(await read()).toBe(true);
    expect(call).toHaveBeenCalledTimes(2);

    release([row("off")]);
    await new Promise((done) => {
      setTimeout(done, 0);
    });

    expect(await read()).toBe(false);

    clock = 20_000;
    call.mockResolvedValueOnce([row("on")]);

    expect(await read()).toBe(true);
  });

  it("uses the error codes it is given", async () => {
    const provider = createFlagsProvider({
      definitions: [],
      errorCodes: {
        FLAG_NOT_FOUND: "not-found",
        TYPE_MISMATCH: "type",
        PROVIDER_NOT_READY: "not-ready",
        GENERAL: "general",
      },
    });

    expect(await provider.resolveStringEvaluation("x", "", {})).toMatchObject({
      errorCode: "not-found",
    });
  });
});

describe("createFlagClient", () => {
  it("returns evaluation details from a provider or from options", async () => {
    const definitions = [flag({ rules: [{ variant: "on", users: [USER] }] })];

    for (const client of [
      createFlagClient({ definitions }),
      createFlagClient(createFlagsProvider({ definitions })),
    ]) {
      expect(
        await client.getBooleanDetails("new_editor", false, {
          targetingKey: USER,
        }),
      ).toEqual({
        flagKey: "new_editor",
        flagMetadata: {},
        value: true,
        variant: "on",
        reason: "TARGETING_MATCH",
      });
      expect(await client.getBooleanDetails("new_editor", true)).toMatchObject({
        value: false,
      });
      expect(await client.getStringDetails("new_editor", "x")).toMatchObject({
        errorCode: "TYPE_MISMATCH",
      });
      expect(await client.getNumberDetails("new_editor", 1)).toMatchObject({
        value: 1,
      });
      expect(
        await client.getObjectDetails("new_editor", { a: 1 }),
      ).toMatchObject({ value: { a: 1 } });
    }
  });
});

describe("flagContext", () => {
  it("reads the user, tenant, plan features and role from the claims", () => {
    expect(
      flagContext({
        jwtClaims: {
          sub: USER,
          tenant_id: "org-1",
          features: { "org-1": ["pro"], "org-2": ["free"] },
          memberships: { "org-1": "admin" },
        },
      }),
    ).toEqual({
      targetingKey: USER,
      tenant: "org-1",
      plans: ["pro"],
      role: "admin",
    });
  });

  it("takes the tenant from app_metadata or the source, and custom claim names", () => {
    expect(
      flagContext(
        {
          jwtClaims: {
            sub: USER,
            app_metadata: { org: "org-2" },
            plan: { "org-2": ["free"] },
            roles: { "org-2": "member" },
          },
        },
        {
          tenantClaim: "org",
          featuresClaim: "plan",
          membershipsClaim: "roles",
        },
      ),
    ).toEqual({
      targetingKey: USER,
      tenant: "org-2",
      plans: ["free"],
      role: "member",
    });
    expect(flagContext({ jwtClaims: null, tenant: "org-3" })).toEqual({
      tenant: "org-3",
    });
    expect(flagContext({})).toEqual({});
  });

  it("reads roles from a provider's memberships entries", () => {
    const jwtClaims = {
      sub: USER,
      tenant_id: "org-1",
      memberships: [
        {
          scope: "team",
          id: "org-1",
          within: { org: "org-9" },
          roles: ["lead"],
        },
        { scope: "org", id: "org-1", roles: ["admin", "billing"] },
      ],
    };

    expect(flagContext({ jwtClaims })).toEqual({
      targetingKey: USER,
      tenant: "org-1",
      role: "admin",
      roles: ["admin", "billing"],
    });
    expect(flagContext({ jwtClaims }, { membershipScope: "team" })).toEqual({
      targetingKey: USER,
      tenant: "org-1",
      role: "lead",
    });
    expect(
      flagContext(
        { jwtClaims },
        {
          roles: (claims, tenant) => (claims["sub"] ? `${tenant}:viewer` : []),
        },
      ),
    ).toMatchObject({ role: "org-1:viewer" });
    expect(
      flagContext({
        jwtClaims: { tenant_id: "org-2", memberships: jwtClaims.memberships },
      }),
    ).toEqual({ tenant: "org-2" });
  });

  it("reads custom contexts from claims and lets the source override them", () => {
    const jwtClaims = {
      sub: USER,
      brand_id: "acme",
      app_metadata: { region: "eu" },
    };

    const options = { contextClaims: { brand: "brand_id", region: "region" } };

    expect(flagContext({ jwtClaims }, options)).toEqual({
      targetingKey: USER,
      contexts: { brand: "acme", region: "eu" },
    });
    expect(
      flagContext(
        { jwtClaims, contexts: { brand: "globex", region: null } },
        options,
      ),
    ).toEqual({ targetingKey: USER, contexts: { brand: "globex" } });
    expect(
      flagContext(
        { jwtClaims, contexts: { brand: null } },
        { contextClaims: { brand: "brand_id" } },
      ),
    ).toEqual({ targetingKey: USER });
  });
});

describe("flag overrides under sql.tenantColumn", () => {
  it("reads the tenant of an override from tenant_id too", () => {
    const [flag] = flagDefinitionsOf([
      {
        key: "k",
        type: "string",
        variants: { a: "x" },
        default_variant: "a",
        enabled: true,
        overrides: [{ tenant_id: "org-1", user_id: null, variant: "a" }],
      },
    ]);

    expect(flag?.overrides[0]?.organizationId).toBe("org-1");
  });
});
