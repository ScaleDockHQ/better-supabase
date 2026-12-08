import {
  flattenPolicy,
  supabaseProfile,
  validatePolicy,
} from "@supabase/pg-delta";
import { describe, expect, it } from "vitest";

import {
  assumedSchemas,
  assumedUnmodeledKinds,
  EMPTY_SCOPE,
  normalizeScope,
  scopedProfile,
  scopeKeyPart,
} from "../../src/cli/plan-scope.ts";

const SCOPE = normalizeScope({ schemas: ["stripe"], queues: ["stripe_*"] });

describe("the plan scope", () => {
  it("keeps the base profile when nothing is assumed", () => {
    expect(scopedProfile(supabaseProfile, EMPTY_SCOPE)).toBe(supabaseProfile);
    expect(scopedProfile(supabaseProfile, normalizeScope(undefined))).toBe(
      supabaseProfile,
    );
  });

  it("extends the Supabase policy with rules pg-delta accepts", () => {
    const profile = scopedProfile(supabaseProfile, SCOPE);
    const { policy } = profile;

    expect(policy).toBeDefined();
    expect(() => {
      validatePolicy(policy ?? { id: "missing" });
    }).not.toThrow();
    expect(profile.handlers).toBe(supabaseProfile.handlers);
    expect(profile.id).not.toBe(supabaseProfile.id);

    const flat = flattenPolicy(policy ?? { id: "missing" });

    // The scope's rules run before the Supabase ones (first match wins).
    expect(flat.filter[0]).toStrictEqual({
      match: { schema: ["stripe"] },
      action: "exclude",
    });
    expect(flat.assumedSchemas).toContain("stripe");
    expect(flat.assumedSchemas).toContain("auth");
    expect(flat.defaultOwner).toBe("postgres");
  });

  it("excludes only queue intents when only queues are assumed", () => {
    const profile = scopedProfile(
      supabaseProfile,
      normalizeScope({ queues: ["jobs"] }),
    );

    const flat = flattenPolicy(profile.policy ?? { id: "missing" });

    expect(flat.filter[0]?.match).toStrictEqual({
      all: [
        { kind: "extensionIntent" },
        { idField: { field: "ext", glob: "pgmq" } },
        { idField: { field: "intentKind", glob: "queue" } },
        { idField: { field: "key", glob: ["jobs"] } },
      ],
    });
    expect(flat.assumedSchemas).not.toContain("jobs");
  });

  it("orders and dedupes the names, so the same scope keys the same", () => {
    const a = normalizeScope({ schemas: ["b", "a", "a"], queues: ["q"] });
    const b = normalizeScope({ schemas: ["a", "b"], queues: ["q", "q"] });

    expect(a).toStrictEqual({ schemas: ["a", "b"], queues: ["q"] });
    expect(scopeKeyPart(a)).toStrictEqual(scopeKeyPart(b));
    expect(scopeKeyPart(a)).not.toStrictEqual(
      scopeKeyPart(normalizeScope({ schemas: ["a"], queues: ["q"] })),
    );
  });

  it("names the unmodeled kinds that lie wholly in assumed schemas", () => {
    const schemas = assumedSchemas({ schemas: ["stripe", "Sync Engine"] });

    const kinds = assumedUnmodeledKinds(
      new Map([
        ["operator", ["stripe.===(pg_catalog.int4, pg_catalog.int4)"]],
        ["text search configuration", ['"Sync Engine".search', "stripe.cfg"]],
        ["statistics object", ["stripe.st", "public.st"]],
        ["cast", ["stripe.amount AS pg_catalog.text"]],
        ["language", []],
      ]),
      schemas,
    );

    expect([...kinds].toSorted()).toEqual([
      "operator",
      "text search configuration",
    ]);
  });
});
