import type { FeatureGroup } from "@supabase/mcp-server-supabase";

import { describe, expect, expectTypeOf, it, vi } from "vitest";

import type { SupabaseMcpFeature } from "../../src/core/supabase-mcp.ts";

import {
  getSupabaseMcp,
  getSupabaseMcpPlatform,
} from "../../src/core/supabase-mcp.ts";

vi.mock(import("@supabase/mcp-server-supabase"), () => ({}));

vi.mock(import("@supabase/mcp-server-supabase/platform/api"), () => ({}));

describe("loadSupabaseMcp", () => {
  it("explains how to install the package when it is missing", async () => {
    await expect(getSupabaseMcp()).rejects.toThrow(
      "pnpm add @supabase/mcp-server-supabase",
    );
    await expect(getSupabaseMcpPlatform()).rejects.toThrow(
      "pnpm add @supabase/mcp-server-supabase",
    );
  });
});

describe("SupabaseMcpFeature", () => {
  it("lists the feature groups of the installed server", () => {
    expectTypeOf<SupabaseMcpFeature>().toEqualTypeOf<FeatureGroup>();
  });
});
