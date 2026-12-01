import { NextRequest } from "next/server.js";
import { afterEach, describe, expect, it, vi } from "vitest";

import { EventHub } from "../../src/core/events.ts";
import { proxyRuntime, serveStatsRoute } from "../../src/next/proxy-runtime.ts";
import { createProxy } from "../../src/next/proxy/index.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const SERVED_ROUTE = Symbol.for("better-supabase.next.stats-route");

afterEach(() => {
  // SAFETY: the test clears the slot serveStatsRoute writes.
  delete (globalThis as { [SERVED_ROUTE]?: string })[SERVED_ROUTE];
  vi.unstubAllEnvs();
});

describe("proxyRuntime().statsRoute", () => {
  it("defaults to /api/bsb-stats", () => {
    const runtime = proxyRuntime({ events: new EventHub() }, {});

    expect(runtime.statsRoute()).toBe("/api/bsb-stats");
  });

  it("links to the route createNext serves when the proxy names none", () => {
    const runtime = proxyRuntime({ events: new EventHub() }, {});

    // createNext may load after the proxy's first request.
    serveStatsRoute("/bsb-stats");

    expect(runtime.statsRoute()).toBe("/bsb-stats");
  });

  it("keeps the proxy's own route and warns once in development when they differ", () => {
    vi.stubEnv("NODE_ENV", "development");
    const events = new EventHub();
    const warn = vi.spyOn(events.logger, "warn");

    const runtime = proxyRuntime(
      { events },
      { debug: { route: "/api/stats" } },
    );

    serveStatsRoute("/bsb-stats");

    expect(runtime.statsRoute()).toBe("/api/stats");
    expect(runtime.statsRoute()).toBe("/api/stats");
    expect(warn).toHaveBeenCalledOnce();
    expect(warn.mock.calls[0]?.[0]).toContain("/bsb-stats");
  });

  it("stays quiet when the proxy and createNext agree", () => {
    vi.stubEnv("NODE_ENV", "development");
    const events = new EventHub();
    const warn = vi.spyOn(events.logger, "warn");

    const runtime = proxyRuntime(
      { events },
      { debug: { route: "/bsb-stats" } },
    );

    serveStatsRoute("/bsb-stats");
    runtime.statsRoute();

    expect(warn).not.toHaveBeenCalled();
  });
});

describe("createProxy() stats link", () => {
  it("points x-bsb-stats at the route createNext serves", async () => {
    const proxy = createProxy({
      env,
      prefetchJwks: false,
      debug: { enabled: true },
    });

    serveStatsRoute("/bsb-stats");

    const response = await proxy(new NextRequest("https://app.test/"));
    const id = response.headers.get("x-bsb-request-id");

    expect(id).toBeTruthy();
    expect(response.headers.get("x-bsb-stats")).toBe(`/bsb-stats?id=${id}`);
  });
});
