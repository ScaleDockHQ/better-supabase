import type { NextConfig } from "next";

import { withEve } from "eve/next";

const config: NextConfig = {
  // `next build` needs the TypeScript 6 compiler API; the Turbo `typecheck`
  // task runs TypeScript 7 instead.
  typescript: { ignoreBuildErrors: true },
  // `pnpm dev:portless` serves the example at https://eve.localhost.
  allowedDevOrigins: ["127.0.0.1", "*.localhost"],
  experimental: {
    authInterrupts: true,
    globalNotFound: true,
    requestInsights: true,
    // Type-checks page and layout props and return values.
    strictRouteTypes: true,
    typedEnv: true,
    // Retries navigation, prefetch and Server Action requests after the browser reconnects.
    useOffline: true,
    // Keeps a long `next dev` session small: collect unreachable work after a
    // day and drop the compiled graph from memory after every cache snapshot.
    turbopackGc: { rootTtlMs: 24 * 60 * 60 * 1000 },
    turbopackMemoryEviction: "full",
    // A new git worktree starts from the main checkout's Turbopack cache.
    turbopackSeedCacheFromWorktree: true,
  },
};

// Starts the agent in agent/ with `next dev` and mounts its routes at
// /eve/v1/*, so the browser calls it on the app's own origin.
export default withEve(config);
