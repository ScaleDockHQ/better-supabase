import { describe, expect, it } from "vitest";

import {
  gpcFromRequest,
  gpcWellKnownResponse,
} from "../../../src/blocks/consents/index.ts";

describe("gpcFromRequest", () => {
  it("reads Sec-GPC: 1 from Headers, a Request and a header object", () => {
    expect(gpcFromRequest(new Headers({ "Sec-GPC": "1" }))).toBe(true);
    expect(
      gpcFromRequest(
        new Request("https://example.test", { headers: { "sec-gpc": "1" } }),
      ),
    ).toBe(true);
    expect(gpcFromRequest({ "sec-gpc": ["0", "1"] })).toBe(true);
    expect(
      gpcFromRequest(
        new Headers([
          ["sec-gpc", "2"],
          ["sec-gpc", "1"],
        ]),
      ),
    ).toBe(true);
  });

  it("ignores any value other than exactly 1", () => {
    expect(gpcFromRequest(new Headers())).toBe(false);
    expect(gpcFromRequest({ "Sec-GPC": "true" })).toBe(false);
    expect(gpcFromRequest({ "Sec-GPC": "0" })).toBe(false);
    expect(gpcFromRequest({ "Sec-GPC": "11" })).toBe(false);
    expect(gpcFromRequest({ "sec-gpc": undefined })).toBe(false);
  });
});

describe("gpcWellKnownResponse", () => {
  it("serves the support resource as application/json", async () => {
    const response = gpcWellKnownResponse({
      lastUpdate: Temporal.PlainDate.from("2026-12-10"),
    });

    expect(response.headers.get("content-type")).toBe("application/json");
    expect(response.headers.get("cache-control")).toBe("public, max-age=86400");
    expect(await response.json()).toEqual({
      gpc: true,
      lastUpdate: "2026-12-10",
    });
  });

  it("states a date-time and a refusal when asked", async () => {
    const response = gpcWellKnownResponse({
      gpc: false,
      lastUpdate: Temporal.Instant.from("2026-12-10T08:00:00Z"),
      maxAge: 60,
    });

    expect(await response.json()).toEqual({
      gpc: false,
      lastUpdate: "2026-12-10T08:00:00Z",
    });
  });
});
