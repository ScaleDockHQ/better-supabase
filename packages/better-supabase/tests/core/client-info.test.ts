import { describe, expect, it } from "vitest";

import { VERSION } from "../../src/cli/version.ts";
import { CLIENT_INFO_VIA, withClientInfo } from "../../src/core/client-info.ts";

describe("withClientInfo", () => {
  it("adds the library and its version as via", () => {
    expect(CLIENT_INFO_VIA).toBe(`better-supabase/${VERSION}`);
    expect(withClientInfo(undefined)).toEqual({ via: CLIENT_INFO_VIA });
  });

  it("keeps the caller's entries", () => {
    expect(withClientInfo({ clientInfo: { app: "shop" } })).toEqual({
      app: "shop",
      via: CLIENT_INFO_VIA,
    });
  });

  it("leaves a via the caller set alone, which supabase-js would reject twice", () => {
    expect(withClientInfo({ clientInfo: { Via: "mine/1" } })).toEqual({
      Via: "mine/1",
    });
    expect(
      withClientInfo({
        headers: { "X-Client-Info": "supabase-js/2.120.0; via=other/2" },
      }),
    ).toEqual({});
  });

  it("adds via when the header has none", () => {
    expect(
      withClientInfo({ headers: { "x-client-info": "supabase-ssr/0.12.7" } }),
    ).toEqual({ via: CLIENT_INFO_VIA });
  });
});
